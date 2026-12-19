#ifndef AQX_COMPAT_H
#define AQX_COMPAT_H

#import <Foundation/Foundation.h>

#ifdef AQX_PUMA
void AQXPrepareMainThreadDispatcher(void);

@interface NSObject (AQXMainThread)
- (void)performSelectorOnMainThread:(SEL)aSelector
                         withObject:(id)anArgument
                      waitUntilDone:(BOOL)wait;
@end
#endif

#endif /* AQX_COMPAT_H */
