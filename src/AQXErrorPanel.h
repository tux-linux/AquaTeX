/*
 * AQXErrorPanel.h -- docked TeX error list / build log panel using native
 * Aqua tabs, with click-to-jump on errors.
 */
#ifndef AQX_ERROR_PANEL_H
#define AQX_ERROR_PANEL_H

#import <Cocoa/Cocoa.h>

@interface AQXErrorPanel : NSView
{
    NSTabView *tabView;
    NSScrollView *scroll;
    NSTableView *table;
    NSScrollView *logScroll;
    NSTextView *logView;
    NSArray *errors;
    NSString *logText;
    int mode; /* 0 = TeX errors, 1 = build log */
    BOOL errorsScrollerShown;
    BOOL logScrollerShown;
    BOOL inPanelLayout;
    id target;       /* not retained */
    SEL jumpAction;
}

- (id)initWithTarget:(id)t jumpAction:(SEL)action;
- (void)setErrors:(NSArray *)newErrors;
- (void)setLog:(NSString *)newLog;
- (void)setMode:(int)newMode;
- (int)mode;
- (void)rowClicked:(id)sender;
- (void)tabView:(NSTabView *)tv
    didSelectTabViewItem:(NSTabViewItem *)item;
- (int)numberOfRowsInTableView:(NSTableView *)tv;
- (id)tableView:(NSTableView *)tv
    objectValueForTableColumn:(NSTableColumn *)col row:(int)row;

@end

#endif /* AQX_ERROR_PANEL_H */
