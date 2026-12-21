/*
 * AQXCompletionController.h -- VSCode-like LaTeX completion popup.
 */
#ifndef AQX_COMPLETION_CONTROLLER_H
#define AQX_COMPLETION_CONTROLLER_H

#import <Cocoa/Cocoa.h>

@class AQXEditorTextView;

@interface AQXCompletionController : NSObject
{
@public
    AQXEditorTextView *textView;
    NSWindow *hostWindow;
    NSWindow *popup;
    id listView;
    NSMutableArray *items;
    NSMutableArray *commands;
    NSMutableArray *environments;
    NSMutableArray *packages;
    NSArray *labels;
    NSArray *bibkeys;
    NSArray *images;
    NSArray *projectPackages;
    NSArray *macros;
    int selectedIndex;
    int contextKind;
    unsigned int triggerStart;
    NSString *query;
    BOOL closeBraceAlready;
    BOOL suppressOpen;
    int suppressKind;
    unsigned int suppressStart;
    int indexGeneration;
    NSTimer *updateTimer;
    BOOL pendingAllowOpen;
    float completionDelay;
}

- (id)initWithTextView:(AQXEditorTextView *)tv window:(NSWindow *)window;
- (void)textViewDidChange;
- (void)selectionDidChange;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)closePopup;
- (BOOL)isPopupVisible;
- (void)acceptSelected;
- (void)setSelectedIndexTo:(int)idx;
- (void)acceptIndex:(int)idx;
- (void)startProjectIndexForPath:(NSString *)path;
- (void)setCompletionDelay:(float)delay;

@end

#endif /* AQX_COMPLETION_CONTROLLER_H */
