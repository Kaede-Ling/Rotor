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
    rmdir(folder);
    CFStringRef rule=CFStringCreateWithFormat(NULL,NULL,
        CFSTR("identifier \"local.kaede.Rotor.Check\" and cdhash H\"%s\""),argv[1]);
    assert(rotorCheckClient(fd,rule));
    CFRelease(rule);
    assert(!rotorCheckClient(fd,CFSTR("identifier \"local.kaede.Rotor.Check\" and cdhash H\"0000000000000000000000000000000000000000\"")));
    assert(!rotorCheckClient(fd,CFSTR("identifier \"local.kaede.Rotor\"")));
    printf("通过  核对调速连接的签名，拒绝错误版本和其他应用，控制台用户 %d\n",rotorConsoleUser(fd));
    close(fd);close(client);close(listener);
}
