#import <Cocoa/Cocoa.h>
#import "AQXAppDelegate.h"
#import "AQXDebug.h"
#include <signal.h>
#include <stdlib.h>
#include <unistd.h>

#ifdef AQX_PKG_DEBUG
static void aqx_crash_signal(int sig, int code, struct sigcontext *scp)
{
    unsigned int *w = (scp && scp->sc_regs) ?
        (unsigned int *)scp->sc_regs : NULL;
    aqx_log("CRASH signal=%d code=%d pc=%08x sp=%08x psw=%08x pid=%d sleeping",
            sig, code,
            (scp ? (unsigned int)scp->sc_ir : 0),
            (scp ? (unsigned int)scp->sc_sp : 0),
            (scp ? (unsigned int)scp->sc_psw : 0),
            (int)getpid());
    if (w)
        aqx_log("CRASH regs r3=%08x r4=%08x r5=%08x r6=%08x r7=%08x "
                "r8=%08x r9=%08x r10=%08x r11=%08x r12=%08x "
                "dar=%08x sp=%08x lr=%08x",
                w[5], w[6], w[7], w[8], w[9], w[10], w[11], w[12],
                w[13], w[14], w[31], w[32], w[33]);
    sleep(180);
    _exit(128 + sig);
}
static void aqx_install_crash_handler(int sig)
{
    struct sigvec sv;
    sv.sv_handler = (void (*)())aqx_crash_signal;
    sv.sv_mask = 0;
    sv.sv_flags = SV_SAVE_REGS;
    sigvec(sig, &sv, NULL);
}
#endif

int main(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSApplication *app = [NSApplication sharedApplication];
    AQXAppDelegate *delegate = [[AQXAppDelegate alloc] init];
    int i;
#ifdef AQX_PKG_DEBUG
    aqx_install_crash_handler(SIGSEGV);
    aqx_install_crash_handler(SIGBUS);
    aqx_install_crash_handler(SIGABRT);
    aqx_install_crash_handler(SIGILL);
    aqx_install_crash_handler(SIGFPE);
    aqx_log("main begin argc=%d", argc);
#endif
    for (i = 1; i < argc; i++) {
        if (argv[i][0] != '-') {
            [delegate setInitialPath:[NSString stringWithUTF8String:argv[i]]];
            break;
        }
    }
    [app setDelegate:delegate];
    [app run];
    [delegate release];
    [pool release];
    return 0;
}
