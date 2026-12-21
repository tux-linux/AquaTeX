#ifndef AQX_APP_DELEGATE_H
#define AQX_APP_DELEGATE_H

#import <Cocoa/Cocoa.h>

@class AQXMainWindowController;

@interface AQXAppDelegate : NSObject
{
    AQXMainWindowController *controller;
    NSString *initialPath;
    NSMenu *recentMenu;
    BOOL quitSheetActive;
    BOOL launched;
}
- (void)setInitialPath:(NSString *)path;
@end

#endif /* AQX_APP_DELEGATE_H */
