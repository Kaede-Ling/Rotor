// Fake SMC only. No IOKit calls or administrator privileges.
#define ROTOR_FAN_TOOL
#include "../Sources/FanGuard.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
struct Monitor {
    Reading reading;
    int failMode, failTarget, releases, writes;
    bool failRestore, delayed, locked, heatOnAcquire, reclaimAfterFirst;
    bool reclaimAtRestore, reclaimAtTarget, rejectSecond, delayedAck;
    int pendingReads, reclaimDuringScan;
    int starts, ends, diagnosticReads;
    bool denyStart, noReply, failEnd, simulatedCrash;
};
static Monitor fixture(void) {
    return (Monitor){
        .reading={.fanCount=2,.control={.count=2,.minimum=1200,.maximum=4800,
                  .target={1200,1200}},.fans={1200,1200},
                  .hottest=66,.probes=2,.temperatures={66,53}},
        .failMode=-1,.failTarget=-1
    };
}
void monitorRead(Monitor *m,Reading *result) {
    *result=m->reading;
    // The snapshot still reports the old mode when control changes mid-scan.
    if (m->reclaimDuringScan && --m->reclaimDuringScan==0) m->reading.control.mode[0]=3;
}
int32_t rotorFanMode(Monitor *m,int i) {
    if (i==0 && m->pendingReads && --m->pendingReads==0) m->reading.control.mode[0]=1;
    return m->reading.control.mode[i];
}
int rotorDiagnostic(Monitor *m) {
    if (!m->reading.control.mac168) return -1;
    if (m->simulatedCrash && ++m->diagnosticReads==(m->delayed ? 3:2)) {
        m->reading.control.diagnostic=1;
        if (!m->delayed) m->reading.control.mode[0]=m->reading.control.mode[1]=1;
    }
    return m->reading.control.diagnostic;
}
ModeResult rotorSetDiagnostic(Monitor *m,bool enable,uint64_t sent) {
    (void)sent;
    assert(m->reading.control.mac168 && rotorDiagnostic(m)==!enable);
    if (enable) {
        m->starts++;
        if (m->denyStart) return ModeRefused;
    } else {
        m->ends++;
        if (m->failEnd) return ModeRefused;
    }
    m->reading.control.diagnostic=enable;
    return enable && m->noReply ? ModeUncertain:ModeAccepted;
}
ModeResult rotorSetMode(Monitor *m,int i,bool manual,bool handoff,uint64_t sent) {
    assert(manual ? sent>0:sent==0);
    if (m->reading.control.mac168) {
        if (rotorDiagnostic(m)!=handoff) return ModeHandoffLost;
        if (manual) assert(m->reading.control.mode[i]==0);
    }
    if (manual) assert(m->reading.control.mode[i]==0);
    if (manual && m->locked) return ModeAccepted; // Write acknowledged, mode unchanged.
    if (manual && m->delayedAck) { m->pendingReads=4; return ModeAccepted; }
    if (manual && m->rejectSecond && i==1) return rotorWriteReply(true,0x82);
    if (manual && m->delayed) { m->pendingReads=3; return ModeUncertain; }
    if (manual && i==m->failMode) return ModeNotSent;
    if (manual && m->heatOnAcquire) m->reading.hottest=95;
    if (!manual) {
        assert(m->reading.control.mode[i]==1);
        if (i==0 && m->reclaimAtRestore) {
            m->reclaimAtRestore=false;
            return ModeReleased; // Already manual again under another controller.
        }
        m->releases|=1<<i;
        if (m->failRestore) return ModeUncertain;
    }
    m->reading.control.mode[i]=manual;
    return ModeAccepted;
}
ModeResult rotorSetTarget(Monitor *m,int i,int32_t rpm,bool handoff,uint64_t sent) {
    assert(sent>0);
    if (m->reading.control.mac168) assert(rotorDiagnostic(m)==handoff);
    for (int j=0;j<m->reading.control.count;j++) assert(m->reading.control.mode[j]==1);
    if (m->reclaimAtTarget && !i) return ModeReleased;
    if (m->failTarget==i) return ModeNotSent;
    m->writes++;
    if (i==0 && m->reclaimAfterFirst) m->reading.control.mode[0]=3;
    m->reading.control.target[i]=rpm;
    return ModeAccepted;
}
static FanCommand commandFor(const Reading *r,int32_t rpm) {
    FanCommand request={.sent=clock_gettime_nsec_np(CLOCK_MONOTONIC),.rpm=rpm,.probeCount=r->probes};
    for (uint32_t i=0;i<r->probes;i++) request.keys[i]=r->keys[i];
    return request;
}
static int step(FanSession *s,Monitor *m,int32_t rpm,double now) {
    FanCommand request=commandFor(&m->reading,rpm);
    return fanStep(s,m,&request,now);
}
static Monitor m4Pro(void) {
    Monitor m=fixture();
    Reading *r=&m.reading;
    r->m4Pro=true;
    r->probes=0;
    r->hottest=NAN;
    for (int i=0;i<2;i++) {
        r->fans[i]=0;
        r->control.mode[i]=0;
        r->control.target[i]=0;
    }
    for (int i=0;i<130;i++) {
        bool seen=false;
        uint32_t key=i==0 ? 'Te05' : i==1 ? 'Tg1U' : 'Tp00'+i;
        double t=i==128 ? 0 : i==129 ? -4 : i==1 ? 77.9 : 58.4;
        rotorRecordTemperature(r,key,t,&seen);
    }
    return m;
}
static void checkM4Pro(void) {
    Monitor m=m4Pro();
    FanSession s={0};
    assert(m.reading.probes==128 && fabs(m.reading.hottest-77.9)<0.001);
    m.reading.control.mode[0]=m.reading.control.mode[1]=3;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes && !s.owned && !m.starts);
    m=fixture(); m.reading.control.mode[1]=3;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes && !s.owned && !m.starts);
    puts("通过  除 Mac16,8 外，任一风扇为模式 3 时都不发起手动切换");
    m=m4Pro();
    assert(step(&s,&m,2000,0)==FanOK && m.writes==2 && s.owned==3);
    m.reading.control.mode[0]=3;
    assert(step(&s,&m,2000,1)==FanReclaimed && m.writes==2);
    assert(fanRestore(&s,&m) && m.releases==2);
    puts("通过  M4 Pro 双扇零转速、130 个探头、模式 3 和系统重新接管");

    m=m4Pro(); m.reclaimAfterFirst=true;
    assert(step(&s,&m,2000,0)==FanReclaimed && m.writes==1);
    assert(fanRestore(&s,&m) && m.releases==2);
    puts("通过  第一枚风扇被系统收回后不再向第二枚写入转速");

    for (int scan=2;scan<=4;scan++) {
        m=m4Pro(); m.reclaimDuringScan=scan;
        assert(step(&s,&m,2000,0)==FanReclaimed);
        assert(m.writes==(scan==4 ? 1 : 0));
        assert(!(s.owned & 1));
        m.reading.control.mode[0]=1; // Another controller takes over before cleanup.
        assert(fanRestore(&s,&m) && m.releases==(scan==2 ? 0 : 2));
        assert(m.reading.control.mode[0]==1);
    }
    puts("通过  读取温度时发生接管，停止写入且不重置其他程序已接手的风扇");

    m=m4Pro(); m.reclaimAtTarget=true;
    assert(step(&s,&m,2000,0)==FanReclaimed && !m.writes && s.owned==2);
    assert(fanRestore(&s,&m) && m.releases==2 && m.reading.control.mode[0]==1);
    m=m4Pro(); m.reclaimAtRestore=true;
    assert(step(&s,&m,2000,0)==FanOK);
    assert(fanRestore(&s,&m) && m.releases==2 && m.reading.control.mode[0]==1);
    puts("通过  设置目标或归还前一刻发生接管，立即放弃该风扇的控制权");

    m=m4Pro();
    FanCommand request=commandFor(&m.reading,2000);
    bool firstSeen=false;
    m.reading.probes--;
    rotorRecordTemperature(&m.reading,request.keys[127],0,&firstSeen);
    assert(fanStep(&s,&m,&request,0)==FanSensor && !s.owned && !m.writes);
    rotorRecordTemperature(&m.reading,'TpZZ',68,&firstSeen);
    assert(m.reading.probes==request.probeCount);
    assert(fanStep(&s,&m,&request,0)==FanSensor && !s.owned && !m.writes);
    request.probeCount=257;
    assert(fanStep(&s,&m,&request,0)==FanSensor);
    request.probeCount=0;
    assert(fanStep(&s,&m,&request,0)==FanSensor);
    puts("通过  授权前后的探头清单按编号核对，不能用其他有效探头替代");

    assert(rotorWriteReply(false,0)==ModeUncertain && rotorWriteReply(true,0)==ModeAccepted);
    m=m4Pro(); m.rejectSecond=true;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes && s.owned==1 && !s.pending);
    m.reading.control.mode[1]=1;
    assert(fanRestore(&s,&m) && m.releases==1 && m.reading.control.mode[1]==1);
    puts("通过  固件明确拒绝时不回收随后由其他程序控制的风扇");

    m=m4Pro(); m.locked=true;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes && !s.pending);
    assert(fanRestore(&s,&m) && !m.releases && !s.verifyOnly);
    m=m4Pro(); m.delayedAck=true;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes && s.owned==1);
    assert(fanRestore(&s,&m) && m.releases==1 && m.reading.control.mode[0]==0);
    s=(FanSession){0};
    m=m4Pro(); m.locked=true;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes && !s.pending);
    m.reading.control.mode[0]=1;
    assert(!fanRestore(&s,&m) && !m.releases && m.reading.control.mode[0]==1);
    s=(FanSession){0};
    puts("通过  请求中延迟生效会恢复自动，请求结束后新出现的手动控制只告警不覆盖");
    m=m4Pro(); m.failMode=1;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes);
    assert(fanRestore(&s,&m) && m.releases==1);
    m=m4Pro(); m.delayed=true;
    assert(step(&s,&m,2000,0)==FanModeDenied && !m.writes);
    assert(fanRestore(&s,&m) && m.releases==1);
    m=m4Pro(); m.heatOnAcquire=true;
    assert(step(&s,&m,2000,0)==FanThermal && !m.writes);
    assert(fanRestore(&s,&m) && m.releases==1);
    puts("通过  固件拒绝、延迟生效、部分切换和切换中升温均不写入目标转速");

    m=m4Pro();
    assert(step(&s,&m,2000,0)==FanOK);
    m.reading.control.mode[0]=2;
    assert(step(&s,&m,2000,1)==FanReclaimed && s.owned==2);
    m.reading.control.mode[0]=1;
    assert(!fanRestore(&s,&m) && m.releases==2 && m.reading.control.mode[0]==1);
    s=(FanSession){0};
    m=m4Pro();
    assert(step(&s,&m,2000,0)==FanOK);
    m.reading.control.mode[1]=2;
    assert(!fanRestore(&s,&m) && m.releases==1 && !s.owned);
    s=(FanSession){0};
    puts("通过  观察到未知模式后不再写入该通道，自动调速需重新确认");

    m=m4Pro(); m.reading.keys[1]='Tp01';
    assert(step(&s,&m,2000,0)==FanSensor && !s.owned);
    m=m4Pro(); m.reading.keys[0]='Tp02';
    assert(step(&s,&m,2000,0)==FanSensor && !s.owned);
    m=m4Pro(); m.reading.probes=2;
    assert(step(&s,&m,2000,0)==FanSensor && !s.owned);
    m=m4Pro(); bool seen=false;
    rotorRecordTemperature(&m.reading,'Tp0D',NAN,&seen);
    assert(step(&s,&m,2000,0)==FanSensor && !s.owned);
    m=m4Pro();
    rotorRecordTemperature(&m.reading,'Tp0D',83,&seen);
    assert(seen && step(&s,&m,2000,0)==FanOK);
    m.reading=m4Pro().reading;
    m.reading.control.mode[0]=m.reading.control.mode[1]=1;
    rotorRecordTemperature(&m.reading,'Tp0D',-4,&seen);
    assert(step(&s,&m,2000,1)==FanSensor && fanRestore(&s,&m));
    m=fixture(); seen=false;
    rotorRecordTemperature(&m.reading,'Tp0D',0,&seen);
    assert(step(&s,&m,2000,0)==FanSensor);
    puts("通过  缺少任一温区、通信失败、有效探头掉线及其他机型异常读数均会阻止调速");
}
static Monitor mac168(void) {
    Monitor m=m4Pro();
    m.reading.control.mac168=true;
    m.reading.control.mode[0]=m.reading.control.mode[1]=3;
    m.reading.control.minimum=2317;
    m.reading.control.maximum=7826;
    return m;
}

static bool protectedSession(int mask) { return mask>=WatchDisarm && mask<=WatchOpening; }
static bool guardUnavailable(int mask) { (void)mask; return false; }

static void checkHandoff(const char *path) {
    Monitor m=mac168();
    FanSession s={0};
    assert(step(&s,&m,3333,0)==FanGuardFailed && !m.starts);
    s.watch=guardUnavailable;
    assert(step(&s,&m,3333,0)==FanGuardFailed && !m.starts);
    s.watch=protectedSession;
    m.reading.control.diagnostic=1;
    assert(step(&s,&m,3333,0)==FanBusy && !m.starts && !m.ends);
    m.reading.control.diagnostic=-1;
    assert(step(&s,&m,3333,0)==FanSensor && !m.starts);
    m.reading.control.diagnostic=0;
    m.reading.control.mode[1]=0;
    assert(step(&s,&m,3333,0)==FanBusy && !m.starts);
    puts("通过  Mac16,8 保护程序缺失、已有诊断会话、状态不可读或初始模式不一致时不切换");

    m=mac168();
    assert(step(&s,&m,3333,0)==FanOK && s.handoff && s.waiting && !s.owned);
    assert(step(&s,&m,3333,2)==FanOK && !m.writes);
    m.reading.control.mode[0]=0;
    assert(step(&s,&m,3333,3.6)==FanOK && !s.owned && !m.writes);
    m.reading.control.mode[1]=0;
    assert(step(&s,&m,3333,4.2)==FanOK && s.owned==3 && m.writes==2);
    assert(step(&s,&m,3500,5)==FanOK && m.writes==4 && m.starts==1);
    assert(fanRestore(&s,&m) && m.releases==3 && m.ends==1 && !rotorDiagnostic(&m));
    assert(fanRestore(&s,&m) && m.ends==1);
    puts("通过  Mac16,8 双扇分时从 3 转 0，仅全部确认手动后调速，归还时同时核验诊断状态");

    for (int reason=0;reason<5;reason++) {
        m=mac168(); s=(FanSession){.watch=protectedSession};
        assert(step(&s,&m,3333,0)==FanOK);
        if (reason==1) assert(step(&s,&m,3333,10)==FanModeDenied);
        if (reason==2) { m.reading.hottest=95; assert(step(&s,&m,3333,1)==FanThermal); }
        if (reason==3) { s.watch=guardUnavailable; assert(step(&s,&m,3333,1)==FanGuardFailed); }
        if (reason==4) { m.reading.temperatures[4]=NAN; assert(step(&s,&m,3333,1)==FanSensor); }
        assert(fanRestore(&s,&m) && !m.writes && !m.releases && m.ends==1);
    }
    puts("通过  等待期间取消、超时、高温、保护程序断开或测温失效均退出诊断状态");

    m=mac168(); s=(FanSession){.watch=protectedSession};
    m.denyStart=true;
    assert(step(&s,&m,3333,0)==FanModeDenied && fanRestore(&s,&m) && !m.ends);
    m=mac168(); m.noReply=true;
    assert(step(&s,&m,3333,0)==FanModeDenied && fanRestore(&s,&m) && m.ends==1);
    m=mac168(); m.rejectSecond=true;
    assert(step(&s,&m,3333,0)==FanOK);
    m.reading.control.mode[0]=m.reading.control.mode[1]=0;
    assert(step(&s,&m,3333,4)==FanModeDenied && !m.writes);
    assert(fanRestore(&s,&m) && m.releases==1 && m.ends==1);
    puts("通过  诊断请求被拒、回执丢失或第二枚风扇拒绝切换时不写目标并按实际状态恢复");

    m=mac168(); s=(FanSession){.watch=protectedSession};
    assert(step(&s,&m,3333,0)==FanOK);
    m.failEnd=true;
    assert(!fanRestore(&s,&m) && s.handoff && rotorDiagnostic(&m)==1);
    m.failEnd=false;
    assert(fanRestore(&s,&m) && !s.handoff);
    m=mac168(); s=(FanSession){.watch=protectedSession};
    assert(step(&s,&m,3333,0)==FanOK);
    m.reading.control.mode[0]=m.reading.control.mode[1]=0;
    assert(step(&s,&m,3333,4)==FanOK);
    m.reading.control.diagnostic=0;
    assert(step(&s,&m,3500,5)==FanReclaimed && !s.owned);
    m.reading.control.diagnostic=1;
    assert(!fanRestore(&s,&m) && !m.ends && !m.releases && m.writes==2);
    puts("通过  自动模式伴随诊断标记残留时告警，系统收回后不操作新会话");

    assert(guardStart(path) && guardUpdate(0) && guardUpdate(3));
    assert(guardFinish(false)); // Close without disarming, just like a worker crash.
    assert(guardStart(path) && guardUpdate(0) && guardFinish(true));
    puts("通过  独立保护进程在主调速进程断联时恢复两枚模拟风扇并交还控制，正常结束不重复操作");
    assert(guardStart(path) && guardUpdate(0));
    pid_t child=guardPID;
    int status;
    assert(kill(child,SIGSTOP)==0 && waitpid(child,&status,WUNTRACED)==child && WIFSTOPPED(status));
    assert(!guardUpdate(0) && !guardFinish(true));
    assert(waitpid(child,&status,WNOHANG)==-1 && errno==ECHILD);
    puts("通过  暂停独立保护进程后，调速程序限时结束并回收测试子进程");
    assert(guardStart(path) && guardUpdate(0) && guardUpdate(3));
    child=guardPID;
    assert(kill(child,SIGSTOP)==0 && waitpid(child,&status,WUNTRACED)==child && WIFSTOPPED(status));
    assert(guardFinish(false));
    puts("通过  未交还控制时唤醒已暂停的保护进程，让它完成双扇和诊断状态恢复");
    assert(rotorLeaseCurrent(1,4000000001ULL) && !rotorLeaseCurrent(1,4000000002ULL));
    assert(!rotorLeaseCurrent(2,1) && !rotorLeaseCurrent(0,0));
    m=mac168(); s=(FanSession){.watch=protectedSession};
    FanCommand expired=commandFor(&m.reading,3333);
    expired.sent-=4200000000ULL;
    assert(fanStep(&s,&m,&expired,0)==FanDisconnected && !m.starts);
    assert(step(&s,&m,3333,0)==FanOK);
    m.reading.control.mode[0]=m.reading.control.mode[1]=0;
    assert(fanStep(&s,&m,&expired,5)==FanDisconnected && !s.owned && !m.writes);
    assert(step(&s,&m,3333,5)==FanOK && m.writes==2);
    expired.rpm=4000;
    assert(fanStep(&s,&m,&expired,6)==FanDisconnected && m.writes==2 && fanRestore(&s,&m));
    puts("通过  过期指令不能开启诊断、切换手动或修改目标，仍可恢复自动");

    int pair[2];
    assert(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    uint8_t opening=WatchOpening+1;
    assert(send(pair[0],&opening,1,0)==1 && shutdown(pair[0],SHUT_WR)==0);
    m=mac168(); m.simulatedCrash=m.delayed=true;
    assert(guardRun(pair[1],&m,0)==0 && m.ends==1 && !m.reading.control.diagnostic && !m.releases);
    close(pair[0]); close(pair[1]);
    puts("通过  诊断写入后调速进程立即退出，保护进程仍会回收首次读取后才生效的标记");

    // Suspend disposable workers at both write boundaries. Only their
    // own guards can retire them. They cannot resume and write afterward.
    pid_t stalled[2];
    int report[2];
    assert(pipe(report)==0);
    for (int i=0;i<2;i++) {
        stalled[i]=fork();
        assert(stalled[i]>=0);
        if (!stalled[i]) {
            close(report[0]);
            assert(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
            pid_t watchdog=fork();
            assert(watchdog>=0);
            if (!watchdog) {
                close(pair[0]);
                Monitor test=mac168();
                test.simulatedCrash=true;
                test.delayed=!i;
                pid_t worker=guardWorker(pair[1]);
                assert(worker>1);
                int result=guardRun(pair[1],&test,worker);
                assert(!result && !test.reading.control.diagnostic && test.ends==1);
                assert(test.releases==(i ? 3:0));
                assert(rotorSystemMode(rotorFanMode(&test,0)) && rotorSystemMode(rotorFanMode(&test,1)));
                assert(write(report[1],"Y",1)==1);
                _exit(0);
            }
            close(pair[1]); guardFD=pair[0];
            assert(guardTimeout(guardFD,1) && guardUpdate(WatchOpening));
            if (i) assert(guardUpdate(0) && guardUpdate(3));
            raise(SIGSTOP);
            _exit(2);
        }
    }
    close(report[1]);
    for (int i=0;i<2;i++) {
        pid_t done=0;
        for (int poll=0;poll<180 && !done;poll++) {
            done=waitpid(stalled[i],&status,WNOHANG);
            if (!done) usleep(50000);
        }
        if (!done) { kill(stalled[i],SIGKILL); waitpid(stalled[i],&status,0); }
        assert(done==stalled[i] && WIFSIGNALED(status) && WTERMSIG(status)==SIGKILL);
    }
    char ok;
    for (int i=0;i<2;i++) assert(read(report[0],&ok,1)==1 && ok=='Y');
    close(report[0]);
    puts("通过  开启诊断或申请手动时调速进程被暂停，保护进程先终止本次调速进程再核验回收");

    m=mac168(); s=(FanSession){.watch=protectedSession};
    m.reading.control.mode[0]=m.reading.control.mode[1]=0;
    m.delayedAck=true;
    assert(step(&s,&m,3333,0)==FanModeDenied && !m.writes && s.owned==1);
    assert(fanRestore(&s,&m) && m.releases==1 && !m.starts && !m.ends);
    puts("通过  从模式 0 直接切换且固件延迟生效时恢复自动，无需诊断标记");
}

int main(int argc,char **argv) {
    if (argc==2 && !strcmp(argv[1],"--restore-on-disconnect")) {
        Monitor m=mac168();
        m.simulatedCrash=true;
        pid_t worker=guardWorker(STDIN_FILENO);
        assert(worker>1);
        int result=guardRun(STDIN_FILENO,&m,worker);
        if (result) return result;
        if (m.diagnosticReads==1) return m.ends || m.releases;
        return !(m.releases==3 && m.ends==1 && !m.reading.control.diagnostic);
    }
    checkHandoff(argv[0]);
    checkM4Pro();
    Monitor m=fixture();
    FanSession session={0};
    assert(step(&session,&m,1199,0)==FanUnsupported);
    assert(step(&session,&m,4801,0)==FanUnsupported);
    assert(!session.owned && !m.writes);
    m.reading.control.mode[1]=1;
    assert(step(&session,&m,2000,0)==FanBusy && !session.owned);
    m=fixture();
    m.failMode=1;
    assert(step(&session,&m,2000,0)==FanModeDenied && session.owned==1 && !m.writes);
    assert(fanRestore(&session,&m) && m.releases==1);
    m=fixture(); m.failTarget=1;
    assert(step(&session,&m,2000,0)==FanRejected);
    assert(fanRestore(&session,&m) && m.releases==3);
    m=fixture();
    assert(step(&session,&m,2000,0)==FanOK);
    assert(step(&session,&m,2000,1)==FanOK && m.writes==2);
    m.reading.fans[0]=2000; m.reading.fans[1]=1990;
    assert(step(&session,&m,2200,2)==FanOK && m.writes==4);
    m.reading.hottest=95;
    assert(step(&session,&m,2200,3)==FanThermal);
    assert(fanRestore(&session,&m) && m.releases==3);
    m=fixture(); m.reading.temperatures[1]=NAN;
    assert(step(&session,&m,1800,4)==FanSensor && !session.owned);
    m=fixture();
    assert(step(&session,&m,2000,5)==FanOK);
    m.reading.control.mode[1]=3;
    assert(step(&session,&m,2000,6)==FanReclaimed);
    assert(fanRestore(&session,&m) && m.releases==1);
    m=fixture();
    for (int s=0;s<14;s++) assert(step(&session,&m,2200+s*50,s)==FanOK);
    assert(step(&session,&m,3000,14)==FanNotTracking);
    assert(fanRestore(&session,&m));
    m=fixture();
    assert(step(&session,&m,2200,0)==FanOK);
    m.reading.control.target[1]=1000;
    assert(step(&session,&m,2300,3)==FanRejected);
    m.failRestore=true;
    assert(!fanRestore(&session,&m) && session.owned==3);
    m.failRestore=false;
    assert(fanRestore(&session,&m) && !session.owned);
    m=fixture();m.delayed=true;
    assert(step(&session,&m,2000,0)==FanModeDenied && session.pending==1);
    assert(fanRestore(&session,&m) && m.releases==1 && !session.pending && !session.owned);
    puts("通过  延迟生效的手动模式也会被回收");
    puts("通过  调速范围、外部接管、双扇回退、高温、探头异常、目标拒绝、堵转及自动模式核验");
    return 0;
}
