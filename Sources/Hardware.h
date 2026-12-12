#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <math.h>
#include <string.h>
typedef struct {
    int32_t count, minimum, maximum;
    int32_t mode[4];
    double target[4];
    bool mac168;
    int32_t diagnostic;
} FanReading;

typedef struct {
    double rpm, limit, watts, hottest, gpu, used, compressed, swap, swapTotal;
    double renderer, tiler;
    double joules[4], fans[4];
    int32_t fanCount;
    FanReading control;
    uint32_t probes, keys[256];
    float temperatures[256];
    bool m4Pro;
    uint64_t idleSlots[2]; // confirmed by this scan, never by the caller
    uint64_t swapIn, swapOut;
    bool vmValid;
    uint32_t count;
    uint32_t busy[64], total[64];
} Reading;

// Both states belong to the system. Only a new request may ask for manual mode.
static inline bool rotorSystemMode(int32_t mode) {
    return mode==0 || mode==3;
}

// M4 Pro exposes two layouts, sometimes both in the same scan. A row
// consists of 15 triplets followed by six cluster readings. SMC directory
// order is not guaranteed. See README for the device captures.
enum { RotorCoreKeys=30, RotorTripletKeys=45, RotorBankKeys=51 };
static inline int rotorM4Slot(uint32_t key) {
    if (key>>16!=0x5470) return -1;
    const char *suffix=NULL;
    int start=0;
    switch ((key>>8)&255) {
        case '0': suffix="01245689ACDEGHIKLMOPQSTUWXYabc" "defgiklmnoqtuvw"; break;
        case '1': suffix="ijkmnoqtuvwxyz"; start=RotorBankKeys; break;
        case '2': suffix="0123456789ABCDEGIJKLMNOQRSTUVWX"; start=RotorBankKeys+14; break;
        case 'x': suffix="01234589ABCD"; start=RotorTripletKeys; break;
        default: return -1;
    }
    unsigned char last=key&255;
    const char *pos=last ? strchr(suffix,last) : NULL;
    if (!pos) return -1;
    int offset=(int)(pos-suffix);
    if (start==RotorTripletKeys && offset>=6) offset+=RotorTripletKeys;
    return start+offset;
}

static inline bool rotorCoveredByOtherBank(const Reading *r,uint32_t key) {
    if (!r->m4Pro || !(r->idleSlots[0] | r->idleSlots[1])) return false;
    int slot=rotorM4Slot(key);
    return slot>=0 && (r->idleSlots[slot/RotorBankKeys] & (1ULL<<(slot%RotorBankKeys)));
}

// Some M4 Pro keys report a placeholder from startup. Keep polling them,
// but never hide a failed read or the loss of a previously live sensor.
static inline void rotorRecordTemperature(Reading *r, uint32_t key, double t, bool *seen) {
    if (r->m4Pro && !*seen && (t==0 || t==-4)) return;
    if (r->probes>=256) return;
    bool valid=t>0 && t<130;
    if (valid) *seen=true;
    uint32_t i=r->probes++;
    r->keys[i]=key;
    r->temperatures[i]=valid ? (float)t : NAN;
    r->hottest=fmax(r->hottest,r->temperatures[i]);
}

enum { RotorSensorsReady, RotorMissingReading, RotorMissingPerformance, RotorMissingEfficiency, RotorMissingGPU };
static inline int rotorTemperatureStatus(const Reading *r) {
    if (!r->probes || r->probes>256 || !isfinite(r->hottest) || r->hottest<=0) return RotorMissingReading;
    bool performance=false, efficiency=false, gpu=false;
    for (uint32_t i=0;i<r->probes;i++) {
        if (!isfinite(r->temperatures[i]) || r->temperatures[i]<=0) return RotorMissingReading;
        switch (r->keys[i]>>16) {
            case 0x5470: { // Die fabric and cluster summaries alone do not cover P-cores.
                int slot=rotorM4Slot(r->keys[i]);
                // Show isolated 40s, but require at least one unambiguous P-core reading.
                if (slot>=0 && slot%RotorBankKeys<RotorCoreKeys && r->temperatures[i]!=40)
                    performance=true;
                break;
            }
            case 0x5465: efficiency=true; break;  // Te
            case 0x5467: gpu=true; break;         // Tg
        }
    }
    if (r->m4Pro) {
        if (!performance) return RotorMissingPerformance;
        if (!efficiency) return RotorMissingEfficiency;
        if (!gpu) return RotorMissingGPU;
    }
    return RotorSensorsReady;
}

static inline bool rotorFanTemperaturesReady(const Reading *r) {
    return rotorTemperatureStatus(r)==RotorSensorsReady;
}

typedef struct Monitor Monitor;
Monitor *monitorOpen(void);
void monitorRead(Monitor *monitor, Reading *out);
int32_t rotorFanMode(Monitor *monitor, int index);
uint32_t monitorGPU(Monitor *monitor);
void monitorClose(Monitor *monitor);

// The helper opens its own connection. A sensor already seen by the app
// must not be mistaken for an unused key when that connection starts.
typedef struct {
    uint64_t sent;
    int32_t rpm;
    uint32_t probeCount, keys[256];
} FanCommand;

enum { RotorReady=64, RotorWrongBuild=12 };
bool rotorServiceAvailable(void);
int rotorConnect(void);
bool rotorCommand(int channel,int32_t rpm,const uint32_t *keys,uint32_t count);

#ifdef ROTOR_FAN_TOOL
typedef enum { ModeNotSent, ModeAccepted, ModeUncertain, ModeReleased, ModeRefused, ModeUnknown, ModeHandoffLost } ModeResult;
static inline bool rotorUnknownMode(int mode) {
    return mode>=0 && mode!=1 && !rotorSystemMode(mode);
}
static inline ModeResult rotorWriteReply(bool complete,uint8_t result) {
    if (!complete) return ModeUncertain;
    return result==0 ? ModeAccepted : ModeRefused;
}
int rotorDiagnostic(Monitor *m);
static inline bool rotorLeaseCurrent(uint64_t sent,uint64_t now) {
    return sent>0 && sent<=now && now-sent<=4000000000ULL;
}
ModeResult rotorSetDiagnostic(Monitor *m,bool enable,uint64_t sent);
ModeResult rotorSetMode(Monitor *m,int index,bool manual,bool handoff,uint64_t sent);
ModeResult rotorSetTarget(Monitor *m,int index,int32_t rpm,bool handoff,uint64_t sent);
#endif
