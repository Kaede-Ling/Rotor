// Optional, read-only IOReport counters. Aggregate joules once per subsystem.
// macOS 27 driver IDs: macmon src/clpc.rs (see THIRD_PARTY.md).
#pragma once
#include <dlfcn.h>
#include <stdio.h>

typedef struct {
    void *library;
    CFTypeRef subscription;
    CFDictionaryRef channels;
    CFDictionaryRef (*samples)(CFTypeRef,CFDictionaryRef,void *);
    CFStringRef (*name)(CFDictionaryRef);
    CFStringRef (*unit)(CFDictionaryRef);
    int64_t (*read)(CFDictionaryRef,int);
} Energy;

static CFNumberRef integer(int64_t value) {
    return CFNumberCreate(NULL,kCFNumberSInt64Type,&value);
}

static CFDictionaryRef chipCounters(void) {
    static const struct { const char *bundle; uint32_t report[4]; } catalogue[] = {
        {"com.apple.driver.AppleT6000CLPCv3", {0x47479059, 0x4519bf1e, 0xd6ca0cfb, 0x9aaa17f8}},
        {"com.apple.driver.AppleT6002CLPC", {0xb501816b, 0x9e2c3e8b, 0x76704b08, 0x14d5a574}},
        {"com.apple.driver.AppleT6020CLPC", {0xe301cd75, 0x8f34cc7a, 0x26244bb6, 0x7415fb0f}},
        {"com.apple.driver.AppleT6022CLPC", {0x76f5fd21, 0x90624499, 0xe8f2ddf9, 0x3c097307}},
        {"com.apple.driver.AppleT6030CLPC", {0xbe03a01a, 0x472d6c9c, 0x23809c0f, 0xb8990c38}},
        {"com.apple.driver.AppleT6031CLPC", {0xd81e0084, 0x1085f98b, 0x65ff699d, 0x313a3be1}},
        {"com.apple.driver.AppleT6032CLPC", {0xf4a21308, 0x85e80513, 0x63dcaae5, 0x63dc8e25}},
        {"com.apple.driver.AppleT6041CLPC", {0x263cf1f0, 0x22e4cf59, 0xfe932624, 0x7849fb5c}},
        {"com.apple.driver.AppleT6050CLPC", {0xd3ab60bb, 0x27cd4ce5, 0xf3c81737, 0x8c0f1c59}},
        {"com.apple.driver.AppleT6050dCLPC", {0x18b3010e, 0xedeca11a, 0xa33196f9, 0x188bd883}},
        {"com.apple.driver.AppleT8103CLPCv3", {0x2cdd31f2, 0x21becf42, 0xc0c20839, 0x0667fb81}},
        {"com.apple.driver.AppleT8112CLPC", {0xb5435137, 0x638d9d52, 0x8b6e0faa, 0xea089c36}},
        {"com.apple.driver.AppleT8122CLPC", {0x54b51c99, 0xce2dd9dc, 0x0b9641d3, 0x960afe2f}},
        {"com.apple.driver.AppleT8132CLPC", {0x4a854d94, 0x3b3e3b79, 0x9a44d225, 0x1ff4a9ec}},
        {"com.apple.driver.AppleT8140CLPC", {0x9bf54436, 0xef70589c, 0x035f5005, 0x569d941b}},
        {"com.apple.driver.AppleT8142CLPC", {0x43708744, 0x6a010933, 0xe13633aa, 0xbc5efdf0}},
        {"com.apple.driver.AppleT8152CLPC", {0x485d4bfc, 0x11784654, 0xe17c13bf, 0x9380c6bb}},
    };
    io_service_t chip=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleCLPC"));
    if (!chip) return NULL;
    uint64_t entry=0;
    CFTypeRef bundle=IORegistryEntryCreateCFProperty(chip,CFSTR("CFBundleIdentifier"),NULL,0);
    IORegistryEntryGetRegistryEntryID(chip,&entry);
    IOObjectRelease(chip);
    if (!bundle) return NULL;
    char name[100]={0};
    if (CFGetTypeID(bundle)==CFStringGetTypeID())
        CFStringGetCString(bundle,name,sizeof(name),kCFStringEncodingUTF8);
    CFRelease(bundle);
    const uint32_t *ids=NULL;
    for (size_t i=0;i<sizeof catalogue/sizeof *catalogue;i++)
        if (!strcmp(name,catalogue[i].bundle)) ids=catalogue[i].report;
    if (!ids || !entry) return NULL;
    const int64_t index[]={16,25,26,24};
    const CFStringRef names[]={CFSTR("CPU Energy"),CFSTR("GPU Energy"),CFSTR("DRAM"),CFSTR("ANE")};
    CFNumberRef driver=integer(entry), format=integer(0x100020001LL), nj=integer(0x0300007600000000LL);
    CFMutableDictionaryRef info=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(info,CFSTR("IOReportChannelUnit"),nj);
    CFMutableArrayRef channels=CFArrayCreateMutable(NULL,0,&kCFTypeArrayCallBacks);
    for (int i=0;i<4;i++) {
        CFNumberRef code=integer((index[i]<<32)|ids[i]);
        const void *fields[]={code,format,names[i]};
        CFArrayRef legend=CFArrayCreate(NULL,fields,3,&kCFTypeArrayCallBacks);
        CFMutableDictionaryRef ch=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
        CFDictionarySetValue(ch,CFSTR("LegendChannel"),legend);
        CFDictionarySetValue(ch,CFSTR("DriverID"),driver);
        CFDictionarySetValue(ch,CFSTR("DriverName"),CFSTR("AppleCLPC"));
        CFDictionarySetValue(ch,CFSTR("IOReportGroupName"),CFSTR("CLPC"));
        CFDictionarySetValue(ch,CFSTR("IOReportSubGroupName"),CFSTR("Energy Counters"));
        CFDictionarySetValue(ch,CFSTR("IOReportChannelInfo"),info);
        CFArrayAppendValue(channels,ch);
        CFRelease(legend); CFRelease(code); CFRelease(ch);
    }
    CFMutableDictionaryRef group=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(group,CFSTR("IOReportChannels"),channels);
    CFRelease(channels); CFRelease(driver); CFRelease(format); CFRelease(nj); CFRelease(info);
    return group;
}

static void energyOpen(Energy *e) {
    void *lib=e->library=dlopen("/usr/lib/libIOReport.dylib",RTLD_LOCAL|RTLD_LAZY);
    if (!lib) return;
    CFTypeRef (*subscribe)(void*,CFDictionaryRef,CFDictionaryRef*,uint64_t,void*)=dlsym(lib,"IOReportCreateSubscription");
    e->samples=dlsym(lib,"IOReportCreateSamples");
    e->name=dlsym(lib,"IOReportChannelGetChannelName");
    e->unit=dlsym(lib,"IOReportChannelGetUnitLabel");
    e->read=dlsym(lib,"IOReportSimpleGetIntegerValue");
    if (!subscribe || !e->samples || !e->name || !e->unit || !e->read) return;
    char version[48]={0}; size_t length=sizeof version;
    if (sysctlbyname("kern.osproductversion",version,&length,NULL,0)) return;
    if (atoi(version)==27) e->channels=chipCounters();
    if (atoi(version)==26) {
        CFDictionaryRef (*copy)(CFStringRef,CFStringRef,uint64_t,uint64_t,uint64_t)=dlsym(lib,"IOReportCopyChannelsInGroup");
        if (copy) e->channels=copy(CFSTR("Energy Model"),NULL,0,0,0);
    }
    if (!e->channels) return;
    CFDictionaryRef subscribed=NULL;
    e->subscription=subscribe(NULL,e->channels,&subscribed,0,NULL);
    if (subscribed) CFRelease(subscribed);
}

static void energyRead(Energy *e,double result[4]) {
    for (int i=0;i<4;i++) result[i]=NAN;
    if (!e->subscription) return;
    CFDictionaryRef snapshot=e->samples(e->subscription,e->channels,NULL);
    if (!snapshot) return;
    CFArrayRef a=CFDictionaryGetValue(snapshot,CFSTR("IOReportChannels"));
    double parts[4]={0}; bool present[4]={0}, aggregate[4]={0};
    if (a && CFGetTypeID(a)==CFArrayGetTypeID()) for (int i=0;i<CFArrayGetCount(a);i++) {
        CFDictionaryRef channel=CFArrayGetValueAtIndex(a,i);
        CFStringRef key=e->name(channel),unit=e->unit(channel);
        char n[96];
        if (!key || !unit || !CFStringGetCString(key,n,sizeof n,kCFStringEncodingUTF8)) continue;
        const char *id=n;
        if (!strncmp(id,"DIE_",4) && id[4]>='0' && id[4]<='9' && id[5]=='_') id+=6;
        int k=!strcmp(id,"CPU Energy")?0:!strcmp(id,"GPU Energy")?1:
            !strncmp(id,"DRAM",4) && strspn(id+4,"0123456789")==strlen(id+4)?2:
            !strncmp(id,"ANE",3) && strspn(id+3,"0123456789")==strlen(id+3)?3:-1;
        if (k<0) continue;
        int64_t value=e->read(channel,0);
        double factor=CFEqual(unit,CFSTR("nJ"))?1e-9:CFEqual(unit,CFSTR("mJ"))?1e-3:
            CFEqual(unit,CFSTR("uJ"))?1e-6:CFEqual(unit,CFSTR("J"))?1:0;
        if (value<0 || !factor) continue;
        bool total=id==n && (k<2 || strlen(id)==(k==2?4:3));
        if (total) { parts[k]=value*factor; aggregate[k]=true; }
        else if (!aggregate[k]) parts[k]+=value*factor;
        present[k]=true;
    }
    for (int i=0;i<4;i++) if (present[i]) result[i]=parts[i];
    CFRelease(snapshot);
}

static void energyClose(Energy *e) {
    if (e->subscription) CFRelease(e->subscription);
    if (e->channels) CFRelease(e->channels);
    if (e->library) dlclose(e->library);
}
