#include "FanGuard.h"
#include "FanClient.h"
#include <launch.h>
#include <poll.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <IOKit/IOMessage.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <errno.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static volatile sig_atomic_t stopping;
static io_connect_t powerPort;
static FanSession session;
static Monitor *sensors;

static void stop(int sig) { (void)sig; stopping=1; }
static void powerChanged(void *ctx,io_service_t svc,natural_t event,void *token) {
    (void)ctx; (void)svc;
    if (event==kIOMessageSystemWillSleep) {
        stopping=1;
        fanRestore(&session,sensors);
    }
    if (event==kIOMessageSystemWillSleep || event==kIOMessageCanSystemSleep)
        IOAllowPowerChange(powerPort,(long)token);
}
static double clockSeconds(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC)/1e9; }

// One launchd job owns one session. launchd keeps the listening socket
// between requests. Do not touch hardware until the app has been verified.
static int channel(void) {
    int *fds=NULL;
    size_t count=0;
    if (launch_activate_socket("Control",&fds,&count)!=0 || count!=1) return -1;
    int listener=fds[0];
    free(fds);
    struct pollfd item={.fd=listener,.events=POLLIN};
    int fd=poll(&item,1,1000)>0 ? accept(listener,NULL,NULL) : -1;
    close(listener);
    if (fd<0) return -1;
    int one=1;
    if (setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one)!=0 || !rotorConsoleUser(fd)) {
        close(fd); return -1;
    }
    CFStringRef rule=rotorClientRule("/Library/PrivilegedHelperTools/local.kaede.Rotor.Fan.cdhash");
    if (rule) {
        bool accepted=rotorCheckClient(fd,rule);
        CFRelease(rule);
        if (accepted) return fd;
    }
    uint8_t denied=RotorWrongBuild;
    send(fd,&denied,1,MSG_DONTWAIT);
    close(fd);
    return -1;
}

static int run(int fd) {
    double last=clockSeconds();
    FanCommand next;
    size_t received=0;
    for (;;) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.12,true);
        if (stopping) return FanOK;
        double now=clockSeconds();
        if (now-last>4) return FanDisconnected;
        FanCommand latest={0};
        for (;;) {
            ssize_t n=recv(fd,(char *)&next+received,sizeof(next)-received,MSG_DONTWAIT);
            if (n<0 && errno==EINTR) continue;
            if (n<0 && errno==EAGAIN) break;
            if (n<=0) return FanDisconnected;
            received+=(size_t)n;
            if (received<sizeof(next)) continue;
            received=0;
            if (next.rpm==0) return FanOK;
            if (next.sent<=latest.sent) return FanDisconnected;
            latest=next;
        }
        if (!latest.sent) continue;
        last=latest.sent/1e9;
        if (now-last>4 || last>clockSeconds()) return FanDisconnected;
        if (stopping) return FanOK;
        if (!rotorConsoleUser(fd)) return FanDisconnected;
        int result=fanStep(&session,sensors,&latest,now);
        if (result!=FanOK) return result;
    }
}

int main(int argc,char **argv) {
    if (geteuid()!=0) return 1;
    if (argc==2 && strcmp(argv[1],"--restore-on-disconnect")==0) {
        pid_t worker=guardWorker(STDIN_FILENO);
        if (worker<=1) return 1;
        Monitor *m=monitorOpen();
        int result=guardRun(STDIN_FILENO,m,worker);
        monitorClose(m);
        return result;
    }
    if (argc!=1 || getppid()!=1) return 1;
    int fd=channel();
    if (fd<0) return 0;
    signal(SIGHUP,stop); signal(SIGTERM,stop); signal(SIGINT,stop);
    IONotificationPortRef notices=NULL;
    io_object_t notifier=0;
    powerPort=IORegisterForSystemPower(NULL,&notices,powerChanged,&notifier);
    sensors=monitorOpen();
    int result=FanUnsupported;
    if (powerPort && notices && sensors) {
        CFRunLoopAddSource(CFRunLoopGetCurrent(),IONotificationPortGetRunLoopSource(notices),kCFRunLoopDefaultMode);
        if (rotorDiagnostic(sensors)==0 && guardStart(argv[0])) session.watch=guardUpdate;
        uint8_t ready=RotorReady;
        result=send(fd,&ready,1,MSG_DONTWAIT)==1 ? run(fd):FanDisconnected;
        if (!fanRestore(&session,sensors)) result=FanRestoreFailed;
        if (!guardFinish(!session.handoff) && result==FanOK) result=FanGuardFailed;
    }
    uint8_t status=(uint8_t)result;
    send(fd,&status,1,MSG_DONTWAIT);
    close(fd);
    monitorClose(sensors);
    return 0;
}
