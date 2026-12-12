#pragma once
#include "Hardware.h"
#include <math.h>
#include <unistd.h>

// The helper holds an RPM request only while the live app renews it.
// Failure codes are returned after the hand-back attempt, never before it.
enum FanResult {
    FanOK=0, FanUnsupported=1, FanBusy=2, FanThermal=3, FanSensor=4,
    FanRejected=5, FanNotTracking=6, FanDisconnected=7, FanRestoreFailed=8,
    FanReclaimed=9
};
typedef struct {
    int owned, pending;
    int32_t target;
    double targetOK[4], speedOK[4];
} FanSession;

static int fanStep(FanSession *session, Monitor *m,int32_t rpm,double now) {
    Reading r;
    monitorRead(m,&r);
    FanReading *f=&r.control;
    if (f->count<=0 || f->count>4 || f->count!=r.fanCount ||
        rpm<f->minimum || rpm>f->maximum || rpm<=0) return FanUnsupported;
    if (!isfinite(r.hottest) || r.hottest<=0) return FanSensor;
    if (r.hottest>=95) return FanThermal;
    if (r.probes==0 || r.probes>256) return FanSensor;
    for (uint32_t i=0;i<r.probes;i++)
        if (!isfinite(r.temperatures[i]) || r.temperatures[i]<=0) return FanSensor;
    for (int i=0;i<f->count;i++) {
        if (!isfinite(r.fans[i]) || !isfinite(f->target[i]) || f->mode[i]<0) return FanSensor;
        if (!session->owned && f->mode[i]!=0) return FanBusy;
        if (session->owned && f->mode[i]!=1) return FanReclaimed;
    }
    // The target register may lag. Track time since a good reading for
    // each fan, even when a new RPM is submitted before spin-up completes.
    for (int i=0;i<f->count;i++) {
        if (!session->owned || fabs(f->target[i]-session->target)<=1) session->targetOK[i]=now;
        if (!session->owned || fabs(r.fans[i]-session->target)<=fmax(140,session->target*0.08))
            session->speedOK[i]=now;
        if (now-session->targetOK[i]>=3) return FanRejected;
        if (now-session->speedOK[i]>=14) return FanNotTracking;
    }
    if (session->target==rpm) return FanOK;
    for (int i=0;i<f->count;i++) {
        if (!(session->owned & (1<<i))) {
            ModeResult write=rotorSetMode(m,i,true);
            if (write==ModeNotSent) return FanRejected;
            session->pending|=1<<i;
            if (write==ModeUncertain) return FanRejected;
            // Never set the target before firmware reports manual mode.
            monitorRead(m,&r);
            if (r.control.mode[i]!=1) return FanRejected;
            session->pending &= ~(1<<i);
            session->owned |= 1<<i;
        }
        if (!rotorSetTarget(m,i,rpm)) return FanRejected;
    }
    session->target=rpm;
    return FanOK;
}

// Only release channels acquired by this session. Firmware mode 3 means
// the system already reclaimed the fan. Never force manual mode back on.
static bool fanRestore(FanSession *session,Monitor *m) {
    if (!(session->owned | session->pending)) return true;
    for (int attempt=0;attempt<6;attempt++) {
        Reading r;
        monitorRead(m,&r);
        for (int i=0;i<r.control.count;i++) {
            int bit=1<<i;
            if (!((session->owned | session->pending) & bit)) continue;
            int mode=r.control.mode[i];
            // A request with an uncertain reply may become effective after
            // the first read. Only write to a confirmed manual channel.
            if (mode==3 || (mode==0 && (!(session->pending & bit) || attempt==5))) {
                session->owned &= ~bit;
                session->pending &= ~bit;
            } else if (mode==1 && attempt<5) {
                session->pending &= ~bit;
                session->owned |= bit;
                rotorSetMode(m,i,false);
            }
        }
        if (!(session->owned | session->pending)) return true;
        if (attempt<5) usleep(200000);
    }
    return false;
}
