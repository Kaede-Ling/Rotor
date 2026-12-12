#pragma once
#include <stdbool.h>
#include <stdint.h>
typedef struct {
    int32_t count, minimum, maximum;
    int32_t mode[4];
    double target[4];
} FanReading;

typedef struct {
    double rpm, limit, watts, hottest, gpu, used, compressed, swap, swapTotal;
    double renderer, tiler;
    double joules[4], fans[4];
    int32_t fanCount;
    FanReading control;
    uint32_t probes, keys[256];
    float temperatures[256];
    uint64_t swapIn, swapOut;
    bool vmValid;
    uint32_t count;
    uint32_t busy[64], total[64];
} Reading;

typedef struct Monitor Monitor;
Monitor *monitorOpen(void);
void monitorRead(Monitor *monitor, Reading *out);
uint32_t monitorGPU(Monitor *monitor);
void monitorClose(Monitor *monitor);

typedef struct { uint64_t sent; int32_t rpm; uint32_t reserved; } FanCommand;

int rotorListen(const char *path);
int rotorAccept(int listener);
bool rotorCommand(int channel,int32_t rpm);

#ifdef ROTOR_FAN_TOOL
typedef enum { ModeNotSent, ModeAccepted, ModeUncertain } ModeResult;
ModeResult rotorSetMode(Monitor *m,int index,bool manual);
bool rotorSetTarget(Monitor *m,int index,int32_t rpm);
#endif
