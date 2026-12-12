#pragma once
#include "Hardware.h"

static inline bool rotorM4Offset(double t) {
    return fabs(t-1.5)<0.001 || fabs(t-2.2)<0.001 ||
           fabs(t-3.4)<0.001 || fabs(t-5.2)<0.001;
}

// A complete scan can distinguish a bank switch from a disconnected probe.
// During a switch a triplet can be partly live (M4 Pro report 5). Keep every
// live value, even in the bank that is going idle.
static inline uint64_t rotorM4IdleSlots(const int *index,double *values,bool *live) {
    bool complete=true, active=true, flatCore=true, flat=true;
    bool zeroSummary=true, flatSummary=true, idleTriplet=false;
    uint64_t idle=0;
    for (int j=0;j<RotorTripletKeys;j+=3) {
        int left=index[j], middle=index[j+1], right=index[j+2];
        bool offset=middle>=0 && rotorM4Offset(values[middle]);
        if (offset && (left<0 || !isfinite(values[left]))) values[middle]=NAN;
        // A lone -4 beside normal temperatures is not a switch signature.
        if (!offset || left<0 || values[left]!=-4) continue;
        values[middle]=0;
        idle |= 3ULL<<j;
        if (right>=0 && values[right]==0) {
            idleTriplet=true;
            idle |= 1ULL<<(j+2);
        }
    }
    for (int j=0;j<RotorBankKeys;j++) {
        int i=index[j];
        if (i<0 || !isfinite(values[i])) { complete=false; continue; }
        double t=values[i];
        if (t<=0 || t>=130) active=false;
        if (j<RotorCoreKeys && t!=40) flatCore=false;
        if (j<RotorTripletKeys) {
            if (t!=40) flat=false;
        } else {
            if (t!=0) zeroSummary=false;
            if (t!=40) flatSummary=false;
        }
    }
    // A missing entry cannot turn a bank of parked 40s into live readings.
    // An individual 40 in a live group remains a real temperature.
    for (int j=0;j<RotorBankKeys;j++) {
        int i=index[j];
        if (i>=0 && values[i]==40 && (flat || (j<RotorCoreKeys && flatCore)))
            values[i]=0;
    }
    *live=complete && active && !flatCore;
    if (!complete) return 0;
    const uint64_t all=(1ULL<<RotorBankKeys)-1;
    if (flat && (flatSummary || zeroSummary)) return all;
    if (idleTriplet && zeroSummary) return idle | (all & ~((1ULL<<RotorTripletKeys)-1));
    return 0;
}

static inline void rotorCollectTemperatures(Reading *out, unsigned count,
        const uint32_t *keys, double *values, bool *seen) {
    if (out->m4Pro) {
        int slots[2*RotorBankKeys];
        for (unsigned i=0;i<2*RotorBankKeys;i++) slots[i]=-1;
        for (unsigned i=0;i<count;i++) {
            int slot=rotorM4Slot(keys[i]);
            if (slot>=0) slots[slot]=(int)i;
        }
        bool live[2];
        uint64_t idle[2];
        for (int bank=0;bank<2;bank++)
            idle[bank]=rotorM4IdleSlots(slots+bank*RotorBankKeys,values,&live[bank]);
        for (int bank=0;bank<2;bank++)
            out->idleSlots[bank]=live[1-bank] ? idle[bank]:0;
    }
    for (unsigned i=0;i<count;i++) {
        if (!rotorCoveredByOtherBank(out,keys[i]))
            rotorRecordTemperature(out,keys[i],values[i],&seen[i]);
    }
}
