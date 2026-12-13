// No launchd registration, elevated privileges or fan access in this test.
#include "../Sources/FanClient.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc,char **argv) {
    assert(argc==2 && strlen(argv[1])==40);
    char folder[]="/tmp/RotorCheck.XXXXXXXX";
    assert(mkdtemp(folder));
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    snprintf(addr.sun_path,sizeof addr.sun_path,"%s/test",folder);
    addr.sun_len=SUN_LEN(&addr);
    int listener=socket(AF_UNIX,SOCK_STREAM,0),client=socket(AF_UNIX,SOCK_STREAM,0);
    assert(bind(listener,(struct sockaddr*)&addr,addr.sun_len)==0 && listen(listener,1)==0);
    assert(connect(client,(struct sockaddr*)&addr,addr.sun_len)==0);
    int fd=accept(listener,NULL,NULL);
    assert(fd>=0);
    unlink(addr.sun_path);
    unsigned char hash[20];
    for (int i=0;i<20;i++) assert(sscanf(argv[1]+2*i,"%2hhx",&hash[i])==1);
    CFStringRef actual=rotorRuleForHash(hash);
    CFStringRef expected=CFStringCreateWithFormat(NULL,NULL,
        CFSTR("identifier \"local.kaede.Rotor\" and cdhash H\"%s\""),argv[1]);
    assert(CFEqual(actual,expected));
    CFRelease(actual); CFRelease(expected);
    assert(!rotorClientRule(addr.sun_path));
    int pin=open(addr.sun_path,O_CREAT|O_WRONLY|O_EXCL,0600);
    assert(pin>=0 && write(pin,hash,sizeof hash)==sizeof hash);
    assert(fchmod(pin,0666)==0 && !rotorClientRule(addr.sun_path));
    assert(fchmod(pin,0644)==0);
    if (geteuid()!=0) assert(!rotorClientRule(addr.sun_path));
    assert(ftruncate(pin,19)==0 && !rotorClientRule(addr.sun_path));
    close(pin);unlink(addr.sun_path);
    rmdir(folder);
    puts("通过  核对 20 字节配对摘要，拒绝缺失、非系统所有、可改写或长度异常的配对文件");
    CFStringRef rule=CFStringCreateWithFormat(NULL,NULL,
        CFSTR("identifier \"local.kaede.Rotor.Check\" and cdhash H\"%s\""),argv[1]);
    assert(rotorCheckClient(fd,rule));
    CFRelease(rule);
    assert(!rotorCheckClient(fd,CFSTR("identifier \"local.kaede.Rotor.Check\" and cdhash H\"0000000000000000000000000000000000000000\"")));
    assert(!rotorCheckClient(fd,CFSTR("identifier \"local.kaede.Rotor\"")));
    printf("通过  核对调速连接的签名，拒绝错误版本和其他应用，控制台用户 %d\n",rotorConsoleUser(fd));
    close(fd);close(client);close(listener);
}
