#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>

// Check the process attached to this connection, not a PID supplied by a
// client. The installer pairs the helper with one hardened Rotor binary.
static inline bool rotorCheckClient(int fd, CFStringRef requirementText) {
    audit_token_t token;
    socklen_t size=sizeof token;
    if (getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&token,&size)!=0 || size!=sizeof token)
        return false;
    CFDataRef audit=CFDataCreate(NULL,(const UInt8 *)&token,size);
    if (!audit) return false;
    const void *key=kSecGuestAttributeAudit, *value=audit;
    CFDictionaryRef attributes=CFDictionaryCreate(NULL,&key,&value,1,
        &kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    SecCodeRef guest=NULL;
    SecRequirementRef requirement=NULL;
    bool ok=attributes &&
        SecCodeCopyGuestWithAttributes(NULL,attributes,kSecCSDefaultFlags,&guest)==errSecSuccess &&
        SecRequirementCreateWithString(requirementText,kSecCSDefaultFlags,&requirement)==errSecSuccess &&
        SecCodeCheckValidity(guest,kSecCSDefaultFlags,requirement)==errSecSuccess;
    if (requirement) CFRelease(requirement);
    if (guest) CFRelease(guest);
    if (attributes) CFRelease(attributes);
    CFRelease(audit);
    return ok;
}

static inline CFStringRef rotorRuleForHash(const unsigned char digest[20]) {
    char hex[41];
    for (size_t i=0;i<20;i++) snprintf(hex+2*i,3,"%02x",digest[i]);
    return CFStringCreateWithFormat(NULL,NULL,
        CFSTR("identifier \"local.kaede.Rotor\" and cdhash H\"%s\""),hex);
}

// Installer writes the 20-byte CDHash alongside the helper. No client can
// choose a requirement over the socket. Reject missing, writable or malformed pins.
static inline CFStringRef rotorClientRule(const char *path) {
    int fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if (fd<0) return NULL;
    struct stat info;
    unsigned char digest[20];
    bool ok=fstat(fd,&info)==0 && S_ISREG(info.st_mode) && info.st_uid==0 &&
        !(info.st_mode & (S_IWGRP|S_IWOTH)) && info.st_size==sizeof digest &&
        read(fd,digest,sizeof digest)==sizeof digest;
    close(fd);
    if (!ok) return NULL;
    return rotorRuleForHash(digest);
}

static bool rotorConsoleUser(int fd) {
    struct stat console;
    uid_t uid;
    gid_t gid;
    return getpeereid(fd,&uid,&gid)==0 && uid>0 &&
        stat("/dev/console",&console)==0 && console.st_uid==uid;
}
