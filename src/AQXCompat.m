/*
 * AQXCompat.m -- Puma main-thread dispatch compatibility layer.
 *
 * Mac OS X 10.1's Foundation does not implement
 * -performSelectorOnMainThread:withObject:waitUntilDone:.  This is the small
 * CFRunLoop-backed queue used by AquaTerm on 10.1, adapted for AquaTeX.
 */
#import "AQXCompat.h"
#import <AppKit/NSApplication.h>

#ifdef AQX_PUMA

#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>
#include <mach/thread_policy.h>
#include <string.h>

@interface AQXMainWork : NSObject
{
    id target;
    SEL selector;
    id argument;
}
- (id)initWithTarget:(id)t selector:(SEL)s argument:(id)a;
- (void)perform;
@end

@implementation AQXMainWork
- (id)initWithTarget:(id)t selector:(SEL)s argument:(id)a
{
    self = [super init];
    if (self) {
        target = [t retain];
        selector = s;
        argument = [a retain];
    }
    return self;
}
- (void)dealloc
{
    [target release];
    [argument release];
    [super dealloc];
}
- (void)perform
{
    [target performSelector:selector withObject:argument];
}
@end

static CFRunLoopSourceRef aqx_source = NULL;
static CFRunLoopRef aqx_runloop = NULL;
static NSMutableArray *aqx_queue = nil;
static NSLock *aqx_lock = nil;

static void aqx_source_perform(void *info)
{
    NSArray *work;
    NSEnumerator *e;
    AQXMainWork *w;
    (void)info;
    [aqx_lock lock];
    work = [[aqx_queue copy] autorelease];
    [aqx_queue removeAllObjects];
    [aqx_lock unlock];
    e = [work objectEnumerator];
    while ((w = [e nextObject])) [w perform];
}

void AQXLowerCurrentThreadPriority(void)
{
    thread_precedence_policy_data_t info;
    info.importance = -1;
    (void)thread_policy_set(mach_thread_self(), THREAD_PRECEDENCE_POLICY,
                            (thread_policy_t)&info,
                            THREAD_PRECEDENCE_POLICY_COUNT);
}

void AQXPrepareMainThreadDispatcher(void);

void AQTPrepareMainThreadDispatcher(void)
{
    AQXPrepareMainThreadDispatcher();
}

void AQXPrepareMainThreadDispatcher(void)
{
    CFRunLoopSourceContext ctx;
    if (aqx_source) return;
    aqx_queue = [[NSMutableArray alloc] init];
    aqx_lock = [[NSLock alloc] init];
    memset(&ctx, 0, sizeof(ctx));
    ctx.info = NULL;
    ctx.perform = aqx_source_perform;
    aqx_source = CFRunLoopSourceCreate(NULL, 0, &ctx);
    aqx_runloop = CFRunLoopGetCurrent();
    CFRunLoopAddSource(aqx_runloop, aqx_source, kCFRunLoopCommonModes);
    /* AppKit modal sessions for sheets (and menu/event tracking) run in
       their own run-loop modes on Puma; add the dispatcher source there too
       so background jobs can complete while a sheet is attached. */
    CFRunLoopAddSource(aqx_runloop, aqx_source,
                       (CFStringRef)NSModalPanelRunLoopMode);
    CFRunLoopAddSource(aqx_runloop, aqx_source,
                       (CFStringRef)NSEventTrackingRunLoopMode);
}

static void aqx_enqueue_main(id target, SEL selector, id argument)
{
    AQXMainWork *w;
    if (!aqx_source) AQXPrepareMainThreadDispatcher();
    w = [[AQXMainWork alloc] initWithTarget:target
                                   selector:selector
                                   argument:argument];
    [aqx_lock lock];
    [aqx_queue addObject:w];
    [aqx_lock unlock];
    [w release];
    CFRunLoopSourceSignal(aqx_source);
    if (aqx_runloop) CFRunLoopWakeUp(aqx_runloop);
}

@implementation NSObject (AQXMainThread)
- (void)performSelectorOnMainThread:(SEL)aSelector
                         withObject:(id)anArgument
                      waitUntilDone:(BOOL)wait
{
    (void)wait;
    aqx_enqueue_main(self, aSelector, anArgument);
}
@end

#else /* !AQX_PUMA (Tiger) */
void AQXLowerCurrentThreadPriority(void)
{
    /* Native threads are fine on Tiger; keep the hook for shared callers. */
}
#endif /* AQX_PUMA */
