#include "FanSession.h"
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

static int channel(const char *path,pid_t parent) {
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    if (parent<=1 || strlcpy(addr.sun_path,path,sizeof(addr.sun_path))>=sizeof(addr.sun_path)) return -1;
    addr.sun_len=SUN_LEN(&addr);
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0) return -1;
    pid_t peer=0;
    socklen_t length=sizeof(peer);
    if (connect(fd,(struct sockaddr*)&addr,addr.sun_len)!=0 ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&peer,&length)!=0 || peer!=parent) {
        close(fd);return -1;
    }
    return fd;
}

static int run(int fd) {
    double last=clockSeconds();
    for (;;) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.12,true);
        if (stopping) return FanOK;
        double now=clockSeconds();
        if (now-last>4) return FanDisconnected;
        FanCommand latest={0}, next;
        for (;;) {
            ssize_t n=recv(fd,&next,sizeof(next),MSG_DONTWAIT);
            if (n<0 && errno==EINTR) continue;
            if (n<0 && errno==EAGAIN) break;
            if (n!=sizeof(next)) return FanDisconnected;
            if (next.rpm==0) return FanOK;
            if (next.sent<=latest.sent) return FanDisconnected;
            latest=next;
        }
        if (!latest.sent) continue;
        last=latest.sent/1e9;
        if (now-last>4 || last>clockSeconds()) return FanDisconnected;
        if (stopping) return FanOK;
        int result=fanStep(&session,sensors,latest.rpm,now);
        if (result!=FanOK) return result;
    }
}

int main(int argc,char **argv) {
    if (argc!=3 || geteuid()!=0) return 1;
    int fd=channel(argv[1],(pid_t)strtol(argv[2],NULL,10));
    if (fd<0) return 1;
    signal(SIGHUP,stop); signal(SIGTERM,stop); signal(SIGINT,stop);
    IONotificationPortRef notices=NULL;
    io_object_t notifier=0;
    powerPort=IORegisterForSystemPower(NULL,&notices,powerChanged,&notifier);
    sensors=monitorOpen();
    int result=FanUnsupported;
    if (powerPort && notices && sensors) {
        CFRunLoopAddSource(CFRunLoopGetCurrent(),IONotificationPortGetRunLoopSource(notices),kCFRunLoopDefaultMode);
        result=run(fd);
        if (!fanRestore(&session,sensors)) result=FanRestoreFailed;
    }
    close(fd);
    monitorClose(sensors);
    printf("%d\n",result);
    return 0;
}
