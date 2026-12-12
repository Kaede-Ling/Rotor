#pragma once
#include "FanSession.h"
#include <signal.h>
#include <spawn.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <libproc.h>
#include <string.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <errno.h>

// Both endpoints are in the temporary authorized copy. No paths, commands,
// or target speeds cross this socket. Zero disarms, 1..4 encode the two
// channels to release if the controller dies or stops renewing. A separate
// opening state covers a write that is not yet visible in the hardware.
static bool guardTimeout(int fd,int seconds) {
    struct timeval limit={.tv_sec=seconds};
    int one=1;
    return setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one)==0 &&
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&limit,sizeof limit)==0 &&
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&limit,sizeof limit)==0;
}

// Only the spawning controller, running the same verified helper copy,
// can be the subject of the watchdog. Never accept a PID from a message.
static pid_t guardWorker(int fd) {
    pid_t peer=0;
    socklen_t size=sizeof(peer);
    char ours[PROC_PIDPATHINFO_MAXSIZE],other[PROC_PIDPATHINFO_MAXSIZE];
    if (getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&peer,&size)!=0 ||
        peer<=1 || peer!=getppid() ||
        proc_pidpath(getpid(),ours,sizeof ours)<=0 ||
        proc_pidpath(peer,other,sizeof other)<=0 || strcmp(ours,other)) return -1;
    return peer;
}

static int guardRun(int fd,Monitor *m,pid_t worker) {
    if (!guardTimeout(fd,5) || rotorDiagnostic(m)!=0) return 1;
    int armed=-1;
    uint8_t message;
    for (;;) {
        ssize_t n=recv(fd,&message,1,0);
        if (n<0 && errno==EINTR) continue;
        // A live but suspended controller could resume between the last
        // hardware check and a mode write. Retire that controller before
        // rollback so it cannot submit a stale write after recovery.
        if (n<0 && (errno==EAGAIN || errno==EWOULDBLOCK) && armed>=0 &&
            worker>1 && getppid()==worker) {
            if (kill(worker,SIGKILL)!=0 && errno!=ESRCH) continue;
            for (int i=0;i<100 && getppid()==worker;i++) usleep(10000);
        }
        if (n!=1 || message>WatchOpening+1) break;
        armed=(int)message-1;
        if (send(fd,&message,1,0)!=1 || armed<0) break;
    }
    shutdown(fd,SHUT_RDWR);
    if (armed<0) return 0;
    // The worker may have died between issuing a write and reading it back.
    FanSession recovery={.pending=armed & 3,.handoff=true,.uncertain=armed==WatchOpening};
    return fanRestore(&recovery,m) ? 0:FanRestoreFailed;
}

static int guardFD=-1;
static pid_t guardPID=-1;

static bool guardUpdate(int mask) {
    uint8_t message=mask+1,echo=0;
    if (guardFD<0) return false;
    bool ok=send(guardFD,&message,1,0)==1 && recv(guardFD,&echo,1,0)==1 && echo==message;
    if (!ok || mask<0) {
        close(guardFD);
        guardFD=-1;
    }
    return ok;
}

static bool guardStart(const char *path) {
    int pair[2];
    if (socketpair(AF_UNIX,SOCK_STREAM,0,pair)!=0) return false;
    posix_spawn_file_actions_t files;
    posix_spawnattr_t attr;
    char *args[]={(char *)path,"--restore-on-disconnect",NULL};
    char *env[]={NULL};
    bool ok=false;
    if (guardTimeout(pair[0],1) && posix_spawn_file_actions_init(&files)==0) {
        if (posix_spawnattr_init(&attr)==0) {
            // Only the private socket survives exec. In particular the
            // standby must not keep the app's control connection alive.
            ok=posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT)==0 &&
               posix_spawn_file_actions_adddup2(&files,pair[1],STDIN_FILENO)==0 &&
               posix_spawn(&guardPID,path,&files,&attr,args,env)==0;
            posix_spawnattr_destroy(&attr);
        }
        posix_spawn_file_actions_destroy(&files);
    }
    close(pair[1]);
    if (ok) guardFD=pair[0];
    else close(pair[0]);
    return ok;
}

static bool guardFinish(bool released) {
    if (guardPID<=0) return true;
    if (released) guardUpdate(WatchDisarm);
    if (guardFD>=0) { close(guardFD); guardFD=-1; }
    // A stopped guard must not hold the app in "restoring" indefinitely.
    // Give the guard a chance to complete both recovery loops. If the
    // worker could not hand back control, keep the last recovery path
    // alive even when the worker stops waiting.
    int status=0;
    pid_t done=0;
    for (int poll=0;poll<130;poll++) {
        done=waitpid(guardPID,&status,WNOHANG);
        if (done>0 || (done<0 && errno!=EINTR)) break;
        if (done==0 && !released && poll==0) kill(guardPID,SIGCONT);
        if (done==0 && released && poll==125) kill(guardPID,SIGKILL);
        usleep(20000);
    }
    guardPID=-1;
    return done>0 && WIFEXITED(status) && WEXITSTATUS(status)==0;
}
