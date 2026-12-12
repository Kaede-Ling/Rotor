#include "../Sources/Hardware.h"
#include <stdio.h>
#include <unistd.h>
int main(void) {
    Monitor *m = monitorOpen();
    for (int i=0; i<3; i++) {
        Reading o;
        monitorRead(m,&o);
        printf("fans %.0f/%.0f, hottest %.2f W %.2f GPU %.1f, physical %.3f compressed %.3f swap %.3f in/out %llu %llu cores %u\n",o.rpm,o.limit,o.hottest,o.watts,o.gpu,o.used,o.compressed,o.swap,o.swapIn,o.swapOut,o.count);
        if (i<2) sleep(1);
    }
    monitorClose(m);
}
