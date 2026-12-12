// Fake SMC only. No IOKit calls or administrator privileges.
#define ROTOR_FAN_TOOL
#include "../Sources/FanGuard.h"
#include "../Sources/Temperature.h"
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
static void checkTemperatureBanks(void) {
    // Both M4 Pro layouts, deliberately out of directory order. One active
    // bank, 15 offset triplets and six unused cluster summaries in the other.
    const char *codes[]={"01245689ACDEGHIKLMOPQSTUWXYabcdefgiklmnoqtuvw",
                         "ijkmnoqtuvwxyz", "0123456789ABCDEGIJKLMNOQRSTUVWX", "01234589ABCD"};
    uint32_t keys[130]={0};
    for (int row=0;row<4;row++) {
        for (int i=0;codes[row][i];i++) {
            uint32_t key='Tp00'+("012x"[row]-'0')*256+codes[row][i]-'0';
            int slot=rotorM4Slot(key);
            assert(slot>=0 && slot<102 && !keys[101-slot]);
            keys[101-slot]=key;
        }
    }
    for (int i=0;i<102;i++) assert(keys[i]);
    for (int i=0;i<6;i++) keys[102+i]='Te00'+"456RST"[i]-'0';
    for (int i=0;i<22;i++) keys[108+i]='Tg00'+i;
    for (int bank=0;bank<2;bank++) {
        bool seen[130]={0};
        double raw[130];
        for (int pass=0;pass<8;pass++) {
            Reading r={.m4Pro=true,.hottest=NAN};
            for (int i=0;i<130;i++) raw[i]=58;
            for (int i=0;i<51;i++) {
                const double offsets[]={1.5,2.1999998,3.4,5.2};
                raw[101-bank*51-i]=(pass>=3 && pass<=5) ? 40 : i>=45 ? 0 :
                    i%3==0 ? -4 : i%3==1 ? offsets[(i/3)%4] : 0;
            }
            int middle=100-bank*51;
            if (pass==1 || pass==4) raw[middle+1]=NAN;
            if (pass==6) raw[middle]=97;
            if (pass==7) raw[101-(1-bank)*51-2]=0; // a real loss in the active bank
            raw[101-(1-bank)*51]=40;
            rotorCollectTemperatures(&r,130,keys,raw,seen);
            if (pass==1 || pass==4) {
                assert(!rotorFanTemperaturesReady(&r) && !seen[middle]);
            } else if (pass<6) {
                assert(r.probes==79 && r.hottest==58 && rotorFanTemperaturesReady(&r));
                for (unsigned i=0;i<r.probes;i++) assert(r.temperatures[i]>=40);
                Monitor m=fixture();
                r.control=m.reading.control; r.fanCount=2;
                m.reading=r;
                FanSession session={0};
                assert(step(&session,&m,2400,0)==FanOK && m.writes==2);
                assert(fanRestore(&session,&m));
            } else if (pass==6) {
                assert(r.probes==80 && r.hottest==97 && seen[middle]);
            } else assert(!rotorFanTemperaturesReady(&r));
        }
    }
    // A single persistent monitor. Send the app's previous sample to a
    // helper which can already be reading the other bank.
    for (int bank=0;bank<2;bank++) {
        bool seen[130]={0};
        FanCommand previous={0},both={0};
        Monitor m=fixture();
        FanSession session={0};
        for (int pass=0;pass<10;pass++) {
            Reading r={.m4Pro=true,.hottest=NAN,.control=m.reading.control,.fanCount=2};
            double raw[130];
            for (int i=0;i<130;i++) raw[i]=61;
            int base=101-bank*51,other=101-(1-bank)*51;
            if (pass==1) {
                for (int i=0;i<51;i++) raw[other-i]=40;
            } else if (pass>=2 && pass<=8) {
                for (int i=0;i<51;i++)
                    raw[base-i]=i>=45 ? 0:i%3==0 ? -4:i%3==1 ? 3.4:0;
                if (pass==3 || pass==6) {
                    raw[base-2]=pass==6 ? 96:73;
                    raw[base-3]=42; raw[base-4]=49; raw[base-5]=54;
                    raw[base-6]=41; raw[base-7]=47; raw[base-8]=58;
                }
                if (pass==4) raw[other-1]=0;
                if (pass==5) raw[base-1]=NAN;
                if (pass==7) raw[base-8]=NAN;
                if (pass==8) raw[other-40]=NAN;
            }
            rotorCollectTemperatures(&r,130,keys,raw,seen);
            if (!pass) both=previous=commandFor(&r,2400);
            m.reading=r;
            int check=fanCheck(&m,&r,&session,&previous);
            if (pass>=4 && pass<=8) {
                assert(check==(pass==6 ? FanThermal:FanSensor));
                assert(pass!=6 || r.hottest==96);
                continue;
            }
            assert(r.probes==(pass==0 || pass==9 ? 130:pass==3 ? 86:79));
            assert(pass!=3 || r.hottest==73);
            assert(check==FanOK && fanCheck(&m,&r,&session,&both)==FanOK);
            FanCommand bad=both;
            bad.keys[0]='TpZZ';
            assert(fanCheck(&m,&r,&session,&bad)==FanSensor);
            previous=commandFor(&r,2400);
        }
    }
    puts("通过  同一进程下正常切组、部分切组与组件错时复核，真实缺读、陌生编号和过热仍阻止调速");
    // Report 5 has both parked triplets and isolated -4 values from startup.
    // A subsequent loss of just Tp0W must fail, even on a fresh helper scan.
    {
        Monitor m=fixture();
        bool seen[130]={0}, helper[130]={0};
        FanCommand previous={0};
        FanSession session={0};
        for (int pass=0;pass<3;pass++) {
            double raw[130];
            for (int i=0;i<130;i++) raw[i]=51;
            for (int i=0;i<51;i++)
                raw[101-i]=i>=45 ? 0:i%3==0 ? -4:i%3==1 ? 2.2:0;
            int w=101-rotorM4Slot('Tp0W');
            raw[w]=pass ? -4:34; raw[w-1]=42; raw[w-2]=43;
            raw[101-rotorM4Slot('Tp0q')]=44; raw[101-rotorM4Slot('Tp0t')]=46;
            Reading r={.m4Pro=true,.hottest=NAN,.control=m.reading.control,.fanCount=2};
            rotorCollectTemperatures(&r,130,keys,raw,pass==2 ? helper:seen);
            assert(rotorFanTemperaturesReady(&r)==(pass!=1));
            if (!pass) previous=commandFor(&r,2400);
            m.reading=r;
            assert(fanCheck(&m,&r,&session,&previous)==(pass ? FanSensor:FanOK));
        }
    }
    puts("通过  部分切组时单个活跃通道变为 −4，应用和刚启动的组件均拒绝调速");
    // One triplet is still finishing its transition. Its last live value
    // can land on 40 without the rest of the bank being a flat set of 40s.
    {
        bool seen[130]={0};
        FanCommand previous={0};
        Monitor m=fixture();
        FanSession session={0};
        for (int pass=0;pass<3;pass++) {
            double raw[130];
            for (int i=0;i<130;i++) raw[i]=57;
            for (int i=0;i<51;i++)
                raw[101-i]=i>=45 ? 0:i%3==0 ? -4:i%3==1 ? 2.2:0;
            raw[101-rotorM4Slot('Tp0c')]=pass==0 ? 41.9:pass==1 ? 40:0;
            Reading r={.m4Pro=true,.hottest=NAN,.control=m.reading.control,.fanCount=2};
            rotorCollectTemperatures(&r,130,keys,raw,seen);
            assert(r.probes==(pass==2 ? 79:80));
            if (pass==1) {
                bool found=false;
                for (unsigned i=0;i<r.probes;i++)
                    if (r.keys[i]=='Tp0c' && r.temperatures[i]==40) found=true;
                assert(found);
            }
            m.reading=r;
            if (pass) assert(fanCheck(&m,&r,&session,&previous)==FanOK);
            previous=commandFor(&r,2400);
        }
    }
    puts("通过  部分切组时最后一项有效温度从 41.9 降到 40 仍可见，完整闲置后正常交接");
    // An incomplete SMC directory is not the same as a failed value read.
    // Keep the other bank parked and omit one key of a flat bank.
    for (int bank=0;bank<2;bank++) {
        for (int missing=0;missing<45;missing++) {
            uint32_t subset[130];
            double raw[130];
            bool seen[130]={0};
            unsigned n=0;
            for (int i=0;i<130;i++) {
                int slot=rotorM4Slot(keys[i]);
                if (slot==bank*51+missing) continue;
                subset[n]=keys[i];
                raw[n++]=slot<0 ? 53 : slot/51==bank ? 40:0;
            }
            Reading partial={.m4Pro=true,.hottest=NAN};
            rotorCollectTemperatures(&partial,n,subset,raw,seen);
            assert(partial.probes==28 && rotorTemperatureStatus(&partial)==RotorMissingPerformance);
        }
    }
    puts("通过  逐一模拟两组性能核通道枚举漏项，未启用的 40 °C 不会被当作实测温度");
    uint32_t small[]={'Tp01','Tp00','Tp02','Te05','Tg04','Tpx0'};
    double values[]={2.2,-4,0,48,54,52};
    bool seen[6]={0};
    Reading r={.m4Pro=true,.hottest=NAN};
    rotorCollectTemperatures(&r,6,small,values,seen);
    assert(r.probes==3 && rotorTemperatureStatus(&r)==RotorMissingPerformance);
    Monitor m=fixture();
    r.control=m.reading.control; r.fanCount=2;
    m.reading=r;
    FanSession session={0};
    assert(step(&session,&m,2400,0)==FanSensor && !m.writes && !m.starts);
    r=(Reading){.m4Pro=true,.hottest=NAN};
    values[0]=2.2;values[1]=NAN;values[2]=67;
    rotorCollectTemperatures(&r,6,small,values,seen);
    assert(r.probes==6 && !rotorFanTemperaturesReady(&r) && r.hottest==67);
    r=(Reading){.hottest=NAN};values[1]=-4;values[0]=2.2;
    rotorCollectTemperatures(&r,6,small,values,seen);
    assert(r.probes==6 && r.temperatures[0]>2 && !rotorFanTemperaturesReady(&r));
    r=(Reading){.m4Pro=true,.hottest=NAN};
    bool fresh=false;
    rotorRecordTemperature(&r,'Te04',51,&fresh);
    rotorRecordTemperature(&r,'Tg04',48,&fresh);
    rotorRecordTemperature(&r,'Tp0d',54,&fresh);
    rotorRecordTemperature(&r,'Tp2I',51,&fresh);
    assert(rotorTemperatureStatus(&r)==RotorMissingPerformance);
    rotorRecordTemperature(&r,'Tp0c',40,&fresh);
    assert(rotorTemperatureStatus(&r)==RotorMissingPerformance);
    puts("通过  M4 Pro 两组通道交替、偏移量、整组 40 °C、恢复读数、丢失读数和其他芯片隔离");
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
    checkTemperatureBanks();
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
