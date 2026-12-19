#import <Cocoa/Cocoa.h>
#import "AQXAppDelegate.h"

int main(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSApplication *app = [NSApplication sharedApplication];
    AQXAppDelegate *delegate = [[AQXAppDelegate alloc] init];
    int i;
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
