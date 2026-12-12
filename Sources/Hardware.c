#include "Temperature.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#ifndef ROTOR_FAN_TOOL
#include "Energy.h"
#endif

// The app and the short-lived fan helper share the read-only sensor path.
typedef struct {
    uint32_t key;
    uint8_t version[6], padding[2];
    uint32_t limits[4];
    struct { uint32_t size, type; uint8_t flags; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} Packet;
_Static_assert(sizeof(Packet) == 80 && offsetof(Packet, bytes) == 48, "SMC packet layout");

typedef struct { Packet request; } Sensor;
typedef struct { Sensor mode, target; } FanKeys;
struct Monitor {
    io_connect_t connection;
    Sensor fan[4], power, temp[256], diagnostic;
    bool m4Pro, seenTemperature[256];
    uint32_t temperatureKeys[256];
    double limit[4];
    int fanCount;
    FanKeys control[4];
    FanReading range;
#ifndef ROTOR_FAN_TOOL
    Energy energy;
#endif
    int n;
    io_service_t accelerator;
    mach_port_t host;
};

static bool exchangePacket(io_connect_t port, Packet *request, Packet *reply) {
    size_t s = sizeof(*reply);
    return IOConnectCallStructMethod(port, 2, request, sizeof(*request), reply, &s)
        == KERN_SUCCESS && s == sizeof(*reply);
}

static bool call(io_connect_t port, Packet *request, Packet *reply) {
    return exchangePacket(port,request,reply) && reply->result==0;
}

static Sensor sensor(Monitor *m, const char *name) {
    Packet req = { .command=9 }, reply = {0};
    for (int i = 0; i < 4; i++) req.key = (req.key << 8) | name[i];
    if (call(m->connection, &req, &reply) && reply.info.size <= sizeof(reply.bytes)) {
        req.info = reply.info;
        req.command = 5;
    }
    return (Sensor){ req };
}

static double value(Monitor *m, Sensor *s) {
    Packet reply = {0};
    if (s->request.command != 5 || !call(m->connection, &s->request, &reply)) return NAN;
    float f;
    uint16_t hi = (reply.bytes[0] << 8) | reply.bytes[1];
    switch (s->request.info.type) {
        case 'flt ': if (s->request.info.size != 4) return NAN;
                     memcpy(&f, reply.bytes, 4); return isfinite(f) ? f : NAN;
        case 'ui8 ': return reply.bytes[0];
        case 'sp78': return (int16_t)hi / 256.;
        case 'fpe2': return hi / 4.;
        default: return NAN;
    }
}

#ifndef ROTOR_FAN_TOOL
static double percentage(CFDictionaryRef stats, CFStringRef key) {
    CFNumberRef item = CFDictionaryGetValue(stats, key);
    double result = NAN;
    if (item && CFGetTypeID(item) == CFNumberGetTypeID())
        CFNumberGetValue(item, kCFNumberDoubleType, &result);
    return result >= 0 && result <= 100 ? result : NAN;
}

static double gpu(io_service_t device, Reading *o) {
    if (!device) return NAN;
    CFTypeRef stats = IORegistryEntryCreateCFProperty(device, CFSTR("PerformanceStatistics"), NULL, 0);
    double result = NAN;
    if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
        result = percentage(stats, CFSTR("Device Utilization %"));
        if (o) {
            o->renderer = percentage(stats, CFSTR("Renderer Utilization %"));
            o->tiler = percentage(stats, CFSTR("Tiler Utilization %"));
        }
    }
    if (stats) CFRelease(stats);
    return result >= 0 && result <= 100 ? result : NAN;
}

uint32_t monitorGPU(Monitor *m) { return m ? m->accelerator : 0; }
#endif

// Read the key directory once. Tp, Te and Tg vary across Apple silicon generations.
// The alternate M3 Tf keys only have a known role for specific indices.
static void discoverTemperatures(Monitor *m) {
    Sensor count=sensor(m,"#KEY");
    Packet out={0};
    if (count.request.command!=5 || !call(m->connection,&count.request,&out)) return;
    uint32_t length=0;
    for (int i=0;i<4;i++) length=(length<<8)|out.bytes[i];
    if (!length || length>65536) return;
    char brand[80]={0}; size_t len=sizeof brand;
    sysctlbyname("machdep.cpu.brand_string",brand,&len,NULL,0);
    bool m3=strstr(brand,"Apple M3")!=NULL;
    m->m4Pro=strcmp(brand,"Apple M4 Pro")==0;
    for (uint32_t i=0;i<length && m->n<256;i++) {
        Packet req={.command=8,.index=i},reply={0};
        if (!call(m->connection,&req,&reply)) continue;
        char key[5]={reply.key>>24,reply.key>>16,reply.key>>8,reply.key,0};
        if (key[0]!='T') continue;
        bool alt=m3 && key[1]=='f' &&
            ((strchr("04",key[2]) && strchr("49ABDE",key[3])) ||
             (strchr("12",key[2]) && strchr("489A",key[3])));
        bool efficiency=key[1]=='e' && key[2]=='0' && strchr("4569GHIKLMPQRSTU",key[3]);
        if (!(key[1]=='p'||key[1]=='g'||efficiency||alt)) continue;
        Sensor s=sensor(m,key);
        if (s.request.command==5 && (s.request.info.type=='flt ' || s.request.info.type=='sp78')) {
            m->temperatureKeys[m->n]=s.request.key;
            m->temp[m->n++]=s;
        }
    }
}

// Control is available only with a complete inventory, writable targets and
// a common speed range. Never infer a write address from a missing sensor.
static void discoverControl(Monitor *m, double count) {
    if (count<1 || count>4 || count!=m->fanCount) return;
    int lo=1,hi=19999;
    for (int i=0;i<count;i++) {
        char key[]="F0Mn"; key[1]+=(char)i;
        Sensor minimum=sensor(m,key);
        double low=value(m,&minimum), high=m->limit[i];
        if (!(low>0 && high>low && high<20000)) return;
        lo=fmax(lo,ceil(low)); hi=fmin(hi,floor(high));
        key[2]='m'; key[3]='d';
        Sensor mode=sensor(m,key);
        if (mode.request.command!=5) { key[2]='M'; mode=sensor(m,key); }
        key[2]='T'; key[3]='g';
        Sensor target=sensor(m,key);
        if (mode.request.info.type!='ui8 ' || mode.request.info.size!=1 ||
            target.request.info.type!='flt ' || target.request.info.size!=4 ||
            !(mode.request.info.flags & 0x40) || !(target.request.info.flags & 0x40)) return;
        m->control[i]=(FanKeys){mode,target};
    }
    if (lo<hi) m->range=(FanReading){.count=m->fanCount,.minimum=lo,.maximum=hi};
}

int32_t rotorFanMode(Monitor *m,int index) {
    if (!m || index<0 || index>=m->range.count) return -1;
    double mode=value(m,&m->control[index].mode);
    return isfinite(mode) ? (int32_t)mode : -1;
}

// Only Mac16,8 with two M4 Pro fans has evidence for this handoff.
static void discoverHandoff(Monitor *m) {
    if (!m->m4Pro || m->range.count!=2) return;
    char model[64]={0};
    size_t size=sizeof(model);
    if (sysctlbyname("hw.model",model,&size,NULL,0)!=0 || strcmp(model,"Mac16,8")) return;
    m->range.mac168=true;
    Sensor flag=sensor(m,"Ftst");
    if (flag.request.command==5 && flag.request.info.type=='ui8 ' &&
        flag.request.info.size==1 && (flag.request.info.flags & 0x40))
        m->diagnostic=flag;
}

int rotorDiagnostic(Monitor *m) {
    if (!m || !m->range.mac168) return -1;
    double valueNow=value(m,&m->diagnostic);
    return isfinite(valueNow) ? (int)valueNow : -1;
}

static void readControl(Monitor *m, FanReading *out) {
    *out=m->range;
    out->diagnostic=rotorDiagnostic(m);
    for (int i=0;i<out->count;i++) {
        out->mode[i]=rotorFanMode(m,i);
        out->target[i]=value(m,&m->control[i].target);
    }
}

Monitor *monitorOpen(void) {
    Monitor *m = calloc(1, sizeof(Monitor));
    if (!m) return NULL;
    m->host = mach_host_self();
    m->fanCount=-1;
#ifndef ROTOR_FAN_TOOL
    energyOpen(&m->energy);
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS) {
        io_service_t d;
        while ((d = IOIteratorNext(it))) {
            if (isfinite(gpu(d,NULL))) { m->accelerator = d; break; }
            IOObjectRelease(d);
        }
        IOObjectRelease(it);
    }
#endif
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return m;
    kern_return_t ok = IOServiceOpen(service, mach_task_self(), 0, &m->connection);
    IOObjectRelease(service);
    if (ok != KERN_SUCCESS) return m;
    Sensor count=sensor(m,"FNum");
    double detected=value(m,&count);
    if (detected>=0 && detected<=4 && floor(detected)==detected) m->fanCount=(int)detected;
    int fanSlots=m->fanCount<0 ? 4 : m->fanCount;
    for (int i=0;i<fanSlots;i++) {
        char key[]="F0Ac";
        key[1]+=(char)i;
        Sensor rpm=sensor(m,key);
        if (rpm.request.command!=5) continue;
        m->fan[i]=rpm;
        key[2]='M';key[3]='x';
        Sensor limit=sensor(m,key);
        m->limit[i]=value(m,&limit);
        if (i>=m->fanCount) m->fanCount=i+1;
    }
    discoverControl(m,detected);
    m->power=sensor(m,"PSTR");
    discoverTemperatures(m);
    discoverHandoff(m);
    return m;
}

void monitorRead(Monitor *m, Reading *o) {
    *o = (Reading){ .rpm=NAN, .limit=NAN, .watts=NAN, .hottest=NAN, .gpu=NAN, .renderer=NAN, .tiler=NAN, .used=NAN, .compressed=NAN, .swap=NAN, .swapTotal=NAN };
    o->fanCount=m ? m->fanCount : -1;
    for (int i=0;i<4;i++) { o->fans[i]=NAN; o->joules[i]=NAN; }
    if (!m) return;
    readControl(m,&o->control);
#ifndef ROTOR_FAN_TOOL
    energyRead(&m->energy,o->joules);
    o->gpu = gpu(m->accelerator,o);
#endif
    for (int i=0;i<m->fanCount;i++) {
        double rpm=value(m,&m->fan[i]);
        if (rpm>=0 && rpm<20000) {
            o->fans[i]=rpm;
            if (!isfinite(o->rpm) || rpm>o->rpm) {
                o->rpm=rpm;
                o->limit=m->limit[i]>0 && m->limit[i]<20000 ? m->limit[i]:NAN;
            }
        }
    }
    double watts=value(m,&m->power);
    if (watts > 0 && watts < 2000) o->watts = watts;
    o->m4Pro=m->m4Pro;
    double temperatures[256];
    for (int i=0;i<m->n;i++) temperatures[i]=value(m,m->temp+i);
    rotorCollectTemperatures(o,m->n,m->temperatureKeys,temperatures,m->seenTemperature);
#ifndef ROTOR_FAN_TOOL
    natural_t count;
    processor_info_array_t data;
    mach_msg_type_number_t size;
    if (host_processor_info(m->host, PROCESSOR_CPU_LOAD_INFO, &count, &data, &size) == KERN_SUCCESS) {
        o->count = count < 64 ? count : 64;
        for (uint32_t i=0; i<o->count; i++) {
            const natural_t *cpu = ((processor_cpu_load_info_t)data)[i].cpu_ticks;
            o->busy[i] = cpu[CPU_STATE_USER] + cpu[CPU_STATE_SYSTEM] + cpu[CPU_STATE_NICE];
            o->total[i] = o->busy[i] + cpu[CPU_STATE_IDLE];
        }
        vm_deallocate(mach_task_self(), (vm_address_t)data, size * sizeof(integer_t));
    }
    vm_statistics64_data_t v;
    mach_msg_type_number_t n = HOST_VM_INFO64_COUNT;
    if (host_statistics64(m->host, HOST_VM_INFO64, (host_info64_t)&v, &n) == KERN_SUCCESS) {
        const double unit = (double)vm_page_size / 1073741824.;
        o->used = (fmax(0, (double)v.internal_page_count - v.purgeable_count) + v.wire_count + v.compressor_page_count) * unit;
        o->compressed = v.compressor_page_count * unit;
        o->swapIn = v.swapins;
        o->swapOut = v.swapouts;
        o->vmValid = true;
    }
    struct xsw_usage swap;
    size_t len = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &len, NULL, 0) == 0) {
        o->swap = swap.xsu_used / 1073741824.;
        o->swapTotal = swap.xsu_total / 1073741824.;
    }
#endif
}

void monitorClose(Monitor *m) {
    if (!m) return;
#ifndef ROTOR_FAN_TOOL
    energyClose(&m->energy);
#endif
    if (m->connection) IOServiceClose(m->connection);
    if (m->accelerator) IOObjectRelease(m->accelerator);
    mach_port_deallocate(mach_task_self(),m->host);
    free(m);
}

#ifdef ROTOR_FAN_TOOL
// Only the short-lived helper contains a write command. The key addresses
// and sizes come from discovery, never from the UI or the command channel.
static ModeResult writePacket(Monitor *m,Packet *p,bool releasing,uint64_t sent) {
    Packet reply={0};
    p->command=6;
    // A sensor scan or a scheduler pause can outlast the app's request.
    // Returning control must remain possible after the request expires.
    if (!releasing && !rotorLeaseCurrent(sent,clock_gettime_nsec_np(CLOCK_MONOTONIC))) return ModeNotSent;
    bool complete=exchangePacket(m->connection,p,&reply);
    return rotorWriteReply(complete,reply.result);
}

ModeResult rotorSetDiagnostic(Monitor *m,bool enable,uint64_t sent) {
    if (!m || !m->range.mac168 || m->diagnostic.request.command!=5) return ModeNotSent;
    if (enable && (rotorFanMode(m,0)!=3 || rotorFanMode(m,1)!=3)) return ModeNotSent;
    int flag=rotorDiagnostic(m);
    if (flag<0) return ModeNotSent;
    if (flag!=(enable ? 0:1)) return ModeHandoffLost;
    Packet p=m->diagnostic.request;
    p.bytes[0]=enable;
    return writePacket(m,&p,!enable,sent);
}

ModeResult rotorSetMode(Monitor *m,int index,bool manual,bool handoff,uint64_t sent) {
    if (!m || index<0 || index>=m->range.count) return ModeNotSent;
    int32_t current=rotorFanMode(m,index);
    if (rotorUnknownMode(current)) return ModeUnknown;
    if (!manual && rotorSystemMode(current)) return ModeReleased;
    if (manual ? current!=0 : current!=1) return ModeNotSent;
    if (m->range.mac168) {
        int flag=rotorDiagnostic(m);
        if (flag<0) return ModeNotSent;
        if (flag!=handoff) return ModeHandoffLost;
    }
    Packet p=m->control[index].mode.request;
    p.bytes[0]=manual ? 1:0;
    return writePacket(m,&p,!manual,sent);
}
ModeResult rotorSetTarget(Monitor *m,int index,int32_t rpm,bool handoff,uint64_t sent) {
    if (!m || index<0 || index>=m->range.count ||
        rpm<m->range.minimum || rpm>m->range.maximum) return ModeNotSent;
    int32_t current=rotorFanMode(m,index);
    if (rotorUnknownMode(current)) return ModeUnknown;
    if (rotorSystemMode(current)) return ModeReleased;
    if (current!=1) return ModeNotSent;
    if (m->range.mac168) {
        int flag=rotorDiagnostic(m);
        if (flag<0) return ModeNotSent;
        if (flag!=handoff) return ModeHandoffLost;
    }
    Packet p=m->control[index].target.request;
    float target=rpm;
    memcpy(p.bytes,&target,sizeof target);
    return writePacket(m,&p,false,sent);
}
#else
#include <sys/socket.h>
#include <sys/un.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

#include <sys/stat.h>
static const char servicePath[]="/var/run/local.kaede.Rotor.Fan.sock";
bool rotorServiceAvailable(void) {
    struct stat info;
    return lstat(servicePath,&info)==0 && S_ISSOCK(info.st_mode) && info.st_uid==0;
}

int rotorConnect(void) {
    if (!rotorServiceAvailable()) return -1;
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    strlcpy(addr.sun_path,servicePath,sizeof(addr.sun_path));
    addr.sun_len=SUN_LEN(&addr);
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0) return -1;
    uid_t uid; gid_t gid; int one=1;
    if (fcntl(fd,F_SETFD,FD_CLOEXEC)<0 || fcntl(fd,F_SETFL,O_NONBLOCK)<0 ||
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one))!=0 ||
        connect(fd,(struct sockaddr*)&addr,addr.sun_len)!=0 ||
        getpeereid(fd,&uid,&gid)!=0 || uid!=0) {
        close(fd); return -1;
    }
    return fd;
}
bool rotorCommand(int fd,int32_t rpm,const uint32_t *keys,uint32_t count) {
    if (count>256 || (rpm && !count) || (count && !keys)) return false;
    FanCommand request={.sent=clock_gettime_nsec_np(CLOCK_MONOTONIC),.rpm=rpm,.probeCount=count};
    if (count) memcpy(request.keys,keys,count*sizeof(*keys));
    size_t sent=0;
    while (sent<sizeof(request)) {
        ssize_t n=send(fd,(const char *)&request+sent,sizeof(request)-sent,0);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) {
            // Never append a release command to an incomplete frame.
            shutdown(fd,SHUT_WR);
            return false;
        }
        sent+=(size_t)n;
    }
    return true;
}
#endif
