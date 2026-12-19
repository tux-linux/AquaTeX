/*
 * AQXErrorPanel.h -- docked TeX error list view with click-to-jump.
 */
#ifndef AQX_ERROR_PANEL_H
#define AQX_ERROR_PANEL_H

#import <Cocoa/Cocoa.h>

@interface AQXErrorPanel : NSView
{
    NSScrollView *scroll;
    NSTableView *table;
    NSArray *errors;
    id target;       /* not retained */
    SEL jumpAction;
}

- (id)initWithTarget:(id)t jumpAction:(SEL)action;
- (void)setErrors:(NSArray *)newErrors;
- (void)rowClicked:(id)sender;
- (int)numberOfRowsInTableView:(NSTableView *)tv;
- (id)tableView:(NSTableView *)tv
    objectValueForTableColumn:(NSTableColumn *)col row:(int)row;

@end

#endif /* AQX_ERROR_PANEL_H */
