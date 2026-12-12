#pragma once
#include "Hardware.h"
#include <math.h>
#include <time.h>
#include <unistd.h>

// The helper holds an RPM request only while the live app renews it.
// Failure codes are returned after the hand-back attempt, never before it.
enum FanResult {
    FanOK=0, FanUnsupported=1, FanBusy=2, FanThermal=3, FanSensor=4,
    FanRejected=5, FanNotTracking=6, FanDisconnected=7, FanRestoreFailed=8,
    FanReclaimed=9, FanModeDenied=10, FanGuardFailed=11
};
enum { WatchDisarm=-1, WatchOpening=4 }; // 0..3 are the two-fan ownership masks.
typedef struct {
    int owned, pending, verifyOnly;
    bool unconfirmed;
    bool handoff, waiting, uncertain;
    double started;
    bool (*watch)(int mask);
    int32_t target;
    double targetOK[4], speedOK[4];
} FanSession;

// An observed end of the global handoff also invalidates both fan claims.
// A subsequent Ftst=1 could belong to another controller.
static int fanLost(FanSession *s) {
    if (s->handoff && s->watch) s->watch(WatchDisarm);
    s->handoff=s->waiting=false;
    s->owned=s->pending=s->verifyOnly=0;
    s->unconfirmed=true;
    return FanReclaimed;
}

// A real but unknown mode ends ownership. A failed read (-1) does not.
static void fanDisown(FanSession *session,int bit,bool unknown) {
    session->owned &= ~bit;
    session->pending &= ~bit;
    if (session->handoff && session->watch) session->watch(session->owned | session->pending);
    if (unknown) session->unconfirmed=true;
}

static int fanCheck(Monitor *m, const Reading *r, FanSession *session, const FanCommand *request) {
    const FanReading *f=&r->control;
    int32_t rpm=request->rpm;
    if (f->count<=0 || f->count>4) return FanUnsupported;
    if (f->mac168) {
        int live=rotorDiagnostic(m);
        if ((f->diagnostic>=0 && f->diagnostic!=session->handoff) ||
            (live>=0 && live!=session->handoff)) {
            if (session->handoff || session->owned) return fanLost(session);
            return FanBusy;
        }
        if (f->diagnostic<0 || live<0) return FanSensor;
    }
    // Mode snapshots precede the slow temperature scan. Recheck the entire
    // group and forget every reclaimed fan before any early return or write.
    int result=FanOK;
    for (int i=0;i<f->count;i++) {
        int bit=1<<i;
        int32_t current=rotorFanMode(m,i);
        if (((session->owned | session->pending) & bit) &&
            (rotorUnknownMode(f->mode[i]) || rotorUnknownMode(current))) {
            fanDisown(session,bit,true);
            result=FanReclaimed;
        } else if (session->owned & bit) {
            if (rotorSystemMode(f->mode[i]) || rotorSystemMode(current)) {
                fanDisown(session,bit,false);
                result=FanReclaimed;
            } else if (f->mode[i]!=1 || current!=1) result=FanSensor;
        } else if (!rotorSystemMode(f->mode[i]) || current!=f->mode[i]) {
            // While the system yields the two fans they may change at
            // different times, including during a temperature scan.
            if (!(session->waiting && f->mode[i]==3 && current==0)) result=FanBusy;
        } else if (current==3 && !f->mac168) result=FanModeDenied;
        else if (session->handoff && !session->waiting && current==3) result=FanReclaimed;
        if (!isfinite(r->fans[i]) || !isfinite(f->target[i]) || f->mode[i]<0 || current<0) result=FanSensor;
    }
    if (result!=FanOK) return result;
    if (f->count!=r->fanCount ||
        rpm<f->minimum || rpm>f->maximum || rpm<=0) return FanUnsupported;
    if (r->hottest>=95) return FanThermal;
    if (!rotorFanTemperaturesReady(r) || !request->probeCount || request->probeCount>256)
        return FanSensor;
    for (uint32_t i=0;i<request->probeCount;i++) {
        uint32_t j=0;
        while (j<r->probes && r->keys[j]!=request->keys[i]) j++;
        // The two independent SMC scans can straddle a normal bank switch.
        // Only the helper's own complete scan can certify coverage.
        if (j==r->probes && !rotorCoveredByOtherBank(r,request->keys[i])) return FanSensor;
    }
    return FanOK;
}

static int fanStep(FanSession *session, Monitor *m,const FanCommand *request,double now) {
    int32_t rpm=request->rpm;
    Reading r;
    monitorRead(m,&r);
    int check=fanCheck(m,&r,session,request);
    if (check!=FanOK) return check;
    if (!rotorLeaseCurrent(request->sent,clock_gettime_nsec_np(CLOCK_MONOTONIC))) return FanDisconnected;
    FanReading *f=&r.control;
    int count=f->count;
    if (session->owned && session->owned!=(1<<count)-1) return FanUnsupported;
    if (f->mac168) {
        if (count!=2 || !r.m4Pro) return FanUnsupported;
        if (!session->handoff && !session->owned && (f->mode[0]==3 || f->mode[1]==3)) {
            if (f->mode[0]!=3 || f->mode[1]!=3) return FanBusy;
            // Arm a separate process before changing the system-wide flag.
            if (!session->watch || !session->watch(WatchOpening)) return FanGuardFailed;
            ModeResult start=rotorSetDiagnostic(m,true,request->sent);
            if (start!=ModeAccepted && start!=ModeUncertain) {
                session->watch(WatchDisarm);
                return FanModeDenied;
            }
            session->handoff=session->waiting=true;
            session->started=now;
            session->uncertain=start==ModeUncertain || rotorDiagnostic(m)!=1;
            if (session->uncertain) return FanModeDenied;
            return session->watch(0) ? FanOK:FanGuardFailed;
        }
        if (session->handoff && !session->watch(session->owned)) return FanGuardFailed;
        // Advance on app renewals. Never sleep through a cancellation, thermal
        // check, power notification or the four-second disconnect deadline.
        if (session->waiting) {
            if (now-session->started>=10) return FanModeDenied;
            if (f->mode[0]!=0 || f->mode[1]!=0) return FanOK;
            session->waiting=false;
        }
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
    if (session->owned && session->target==rpm) return FanOK;
    if (!session->owned) {
        for (int i=0;i<count;i++) {
            int startingMode=f->mode[i];
            if (!rotorLeaseCurrent(request->sent,clock_gettime_nsec_np(CLOCK_MONOTONIC))) return FanDisconnected;
            if (session->handoff && !session->watch(session->owned | (1<<i))) return FanGuardFailed;
            ModeResult write=rotorSetMode(m,i,true,session->handoff,request->sent);
            if (write==ModeHandoffLost) return fanLost(session);
            // An explicit rejection never grants a claim on this channel.
            if (write!=ModeAccepted && write!=ModeUncertain) return FanModeDenied;
            if (write==ModeUncertain) {
                session->pending|=1<<i;
                return FanModeDenied;
            }
            // Confirm all channels and temperatures again before any RPM write.
            monitorRead(m,&r);
            bool acquired=f->count==count && f->mode[i]==1;
            if (acquired) session->owned |= 1<<i;
            else if (f->count==count && f->mode[i]==startingMode) {
                // Some firmwares acknowledge before changing the mode. Keep
                // the request open briefly, without applying any RPM. Only
                // a transition during this request can authorize a reset.
                check=fanCheck(m,&r,session,request);
                if (session->unconfirmed) return check;
                for (int poll=0;poll<=20;poll++) {
                    int mode=rotorFanMode(m,i);
                    if (mode==1) { session->owned |= 1<<i; break; }
                    if (check!=FanOK || mode!=startingMode || poll==20) break;
                    usleep(50000);
                }
                if (!(session->owned & (1<<i))) session->verifyOnly |= 1<<i;
                return FanModeDenied;
            } else session->verifyOnly |= 1<<i;
            check=fanCheck(m,&r,session,request);
            if (!acquired) return FanModeDenied;
            if (check!=FanOK) return check;
        }
    }
    for (int i=0;i<count;i++) {
        if (i>0) {
            monitorRead(m,&r);
            if (f->count!=count) return FanUnsupported;
            check=fanCheck(m,&r,session,request);
            if (check!=FanOK) return check;
        }
        ModeResult write=rotorSetTarget(m,i,rpm,session->handoff,request->sent);
        if (write==ModeHandoffLost) return fanLost(session);
        if (write==ModeReleased || write==ModeUnknown) {
            fanDisown(session,1<<i,write==ModeUnknown);
            return FanReclaimed;
        }
        if (write!=ModeAccepted) return FanRejected;
    }
    session->target=rpm;
    return FanOK;
}

// Only release channels acquired by this session. Firmware mode 3 means
// the system already reclaimed the fan. Never force manual mode back on.
static bool fanRestoreModes(FanSession *session,Monitor *m) {
    if (!(session->owned | session->pending | session->verifyOnly)) return !session->unconfirmed;
    for (int attempt=0;attempt<6;attempt++) {
        for (int i=0;i<4;i++) {
            int bit=1<<i;
            // Acknowledgement alone is not ownership. Watch for delayed
            // changes, but never reset a manual mode we did not confirm.
            if (session->verifyOnly & bit) {
                int mode=rotorFanMode(m,i);
                if (attempt==5 && rotorSystemMode(mode)) session->verifyOnly &= ~bit;
                continue;
            }
            if (!((session->owned | session->pending) & bit)) continue;
            int mode=rotorFanMode(m,i);
            // A request with an uncertain reply may become effective after
            // the first read. Only write to a confirmed manual channel.
            if (rotorUnknownMode(mode)) {
                fanDisown(session,bit,true);
            } else if (rotorSystemMode(mode) && (!(session->pending & bit) || attempt==5)) {
                fanDisown(session,bit,false);
            } else if (mode==1 && attempt<5) {
                session->pending &= ~bit;
                session->owned |= bit;
                ModeResult release=rotorSetMode(m,i,false,session->handoff,0);
                if (release==ModeHandoffLost) {
                    fanLost(session);
                    return false;
                } else if (release==ModeReleased || release==ModeUnknown) {
                    fanDisown(session,bit,release==ModeUnknown);
                } else {
                    int after=rotorFanMode(m,i);
                    if (after>=0 && after!=1) fanDisown(session,bit,rotorUnknownMode(after));
                }
            }
        }
        if (!(session->owned | session->pending | session->verifyOnly)) return !session->unconfirmed;
        if (attempt<5) usleep(200000);
    }
    return false;
}

static bool fanRestore(FanSession *s,Monitor *m) {
    if (s->handoff && s->watch && !s->uncertain) s->watch(s->owned | s->pending);
    if (s->handoff && !s->uncertain && rotorDiagnostic(m)==0) {
        fanLost(s);
        return rotorSystemMode(rotorFanMode(m,0)) && rotorSystemMode(rotorFanMode(m,1)) &&
               rotorDiagnostic(m)==0;
    }
    bool restored=fanRestoreModes(s,m);
    if (!s->handoff) return restored;
    // Release the global lease even after a failed per-fan reset. Observing
    // automatic modes alone is insufficient while the flag remains set.
    for (int attempt=0;attempt<6;attempt++) {
        int flag=rotorDiagnostic(m);
        if (flag==0 && (!s->uncertain || attempt==5)) {
            s->handoff=s->waiting=false;
            if (s->watch) s->watch(WatchDisarm);
            return restored && rotorSystemMode(rotorFanMode(m,0)) &&
                   rotorSystemMode(rotorFanMode(m,1)) && rotorDiagnostic(m)==0;
        }
        if (flag>1) { fanLost(s); return false; }
        if (flag==1 && attempt<5) {
            s->uncertain=false;
            if (rotorSetDiagnostic(m,false,0)==ModeHandoffLost) { fanLost(s); return false; }
        }
        if (attempt<5) usleep(200000);
    }
    return false;
}
