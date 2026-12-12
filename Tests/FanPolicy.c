// Fake SMC only. No IOKit calls or administrator privileges.
#define ROTOR_FAN_TOOL
#include "../Sources/FanSession.h"
#include <assert.h>
#include <stdio.h>
struct Monitor {
    Reading reading;
    int failMode, failTarget, releases, writes;
    bool failRestore, delayed;
    int pendingReads;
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
    if (m->pendingReads && --m->pendingReads==0) m->reading.control.mode[0]=1;
    *result=m->reading;
}
ModeResult rotorSetMode(Monitor *m,int i,bool manual) {
    if (manual && m->delayed) { m->pendingReads=3; return ModeUncertain; }
    if (manual && i==m->failMode) return ModeNotSent;
    if (!manual) {
        assert(m->reading.control.mode[i]==1);
        m->releases|=1<<i;
        if (m->failRestore) return ModeUncertain;
    }
    m->reading.control.mode[i]=manual;
    return ModeAccepted;
}
bool rotorSetTarget(Monitor *m,int i,int32_t rpm) {
    assert(m->reading.control.mode[i]==1);
    if (m->failTarget==i) return false;
    m->writes++;
    m->reading.control.target[i]=rpm;
    return true;
}
int main(void) {
    Monitor m=fixture();
    FanSession session={0};
    assert(fanStep(&session,&m,1199,0)==FanUnsupported);
    assert(fanStep(&session,&m,4801,0)==FanUnsupported);
    assert(!session.owned && !m.writes);
    m.reading.control.mode[1]=1;
    assert(fanStep(&session,&m,2000,0)==FanBusy && !session.owned);
    m=fixture();
    m.failMode=1;
    assert(fanStep(&session,&m,2000,0)==FanRejected && session.owned==1);
    assert(fanRestore(&session,&m) && m.releases==1);
    m=fixture(); m.failTarget=1;
    assert(fanStep(&session,&m,2000,0)==FanRejected);
    assert(fanRestore(&session,&m) && m.releases==3);
    m=fixture();
    assert(fanStep(&session,&m,2000,0)==FanOK);
    assert(fanStep(&session,&m,2000,1)==FanOK && m.writes==2);
    m.reading.fans[0]=2000; m.reading.fans[1]=1990;
    assert(fanStep(&session,&m,2200,2)==FanOK && m.writes==4);
    m.reading.hottest=95;
    assert(fanStep(&session,&m,2200,3)==FanThermal);
    assert(fanRestore(&session,&m) && m.releases==3);
    m=fixture(); m.reading.temperatures[1]=NAN;
    assert(fanStep(&session,&m,1800,4)==FanSensor && !session.owned);
    m=fixture();
    assert(fanStep(&session,&m,2000,5)==FanOK);
    m.reading.control.mode[1]=3;
    assert(fanStep(&session,&m,2000,6)==FanReclaimed);
    assert(fanRestore(&session,&m) && m.releases==1);
    m=fixture();
    for (int s=0;s<14;s++) assert(fanStep(&session,&m,2200+s*50,s)==FanOK);
    assert(fanStep(&session,&m,3000,14)==FanNotTracking);
    assert(fanRestore(&session,&m));
    m=fixture();
    assert(fanStep(&session,&m,2200,0)==FanOK);
    m.reading.control.target[1]=1000;
    assert(fanStep(&session,&m,2300,3)==FanRejected);
    m.failRestore=true;
    assert(!fanRestore(&session,&m) && session.owned==3);
    m.failRestore=false;
    assert(fanRestore(&session,&m) && !session.owned);
    m=fixture();m.delayed=true;
    assert(fanStep(&session,&m,2000,0)==FanRejected && session.pending==1);
    assert(fanRestore(&session,&m) && m.releases==1 && !session.pending && !session.owned);
    puts("通过  延迟生效的手动模式也会被回收");
    puts("通过  调速范围、外部接管、双扇回退、高温、探头异常、目标拒绝、堵转及自动模式核验");
}
