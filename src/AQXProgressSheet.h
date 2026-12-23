/*
 * AQXProgressSheet.h -- native descending sheet used for package
 * confirmations and in-place install/remove progress.  The confirmation
 * contents stay in place; on confirmation the same sheet grows to reveal a
 * native NSProgressIndicator while the buttons are disabled below it.
 */
#ifndef AQX_PROGRESS_SHEET_H
#define AQX_PROGRESS_SHEET_H

#import <Cocoa/Cocoa.h>

@class AQXProgressSheet;

@protocol AQXProgressSheetDelegate
- (void)progressSheetDidConfirm:(AQXProgressSheet *)sheet;
- (void)progressSheetDidCancel:(AQXProgressSheet *)sheet;
@end

@interface AQXProgressSheet : NSObject
{
    NSWindow *sheet;
    NSWindow *hostWindow; /* not retained; redrawn after sheet dismisses */
    NSView *bg;
    NSTextField *titleLabel;
    NSTextField *messageField;
    NSTextField *detailLabel;
    NSProgressIndicator *bar;
    NSButton *okButton;
    NSButton *cancelButton;
    id delegate; /* not retained */
    BOOL showing;
    BOOL progressMode;
    float baseHeight;
    float messageHeight;
}
- (void)setDelegate:(id)d;
- (void)showConfirmationForWindow:(NSWindow *)window
                            title:(NSString *)title
                          message:(NSString *)message
                    defaultButton:(NSString *)defaultButton
                        altButton:(NSString *)altButton;
- (void)beginProgressWithTitle:(NSString *)title
                        detail:(NSString *)detail
                      fraction:(double)fraction;
- (void)updateTitle:(NSString *)title
             detail:(NSString *)detail
           fraction:(double)fraction;
- (void)close;
- (BOOL)isShowing;
@end

#endif /* AQX_PROGRESS_SHEET_H */
