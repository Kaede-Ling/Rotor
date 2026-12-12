#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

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

static bool rotorConsoleUser(int fd) {
    struct stat console;
    uid_t uid;
    gid_t gid;
    return getpeereid(fd,&uid,&gid)==0 && uid>0 &&
        stat("/dev/console",&console)==0 && console.st_uid==uid;
}
