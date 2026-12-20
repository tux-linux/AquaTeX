#ifndef AQX_COMPAT_H
#define AQX_COMPAT_H

#import <Foundation/Foundation.h>

#ifdef AQX_PUMA
void AQXPrepareMainThreadDispatcher(void);

/* Lower only the calling worker thread's scheduling precedence so main-thread
   typing/event handling preempts preview rasterization and compile serving.
   (setpriority(PRIO_PROCESS, ...) is process-wide on Puma and would nice the
   whole app, including the UI thread.) */
void AQXLowerCurrentThreadPriority(void);

@interface NSObject (AQXMainThread)
- (void)performSelectorOnMainThread:(SEL)aSelector
                         withObject:(id)anArgument
                      waitUntilDone:(BOOL)wait;
@end
#endif

#endif /* AQX_COMPAT_H */
