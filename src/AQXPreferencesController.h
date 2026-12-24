/*
 * AQXPreferencesController.h -- Settings sheet for AquaTeX.
 */
#ifndef AQX_PREFERENCES_CONTROLLER_H
#define AQX_PREFERENCES_CONTROLLER_H

#import <Cocoa/Cocoa.h>

@class AQXMainWindowController;

@interface AQXPreferencesController : NSWindowController
{
    AQXMainWindowController *controller;
    NSTabView *tabView;
    NSView *maintenancePage;
    NSPopUpButton *fontPopup;
    NSComboBox *sizeCombo;
    NSComboBox *lineSpacingCombo;
    NSComboBox *indentCombo;
    NSComboBox *textThicknessCombo;
    NSButton *wrapCheck;
    NSComboBox *idleDebounceCombo;
    NSComboBox *typingDebounceCombo;
    NSComboBox *completionDebounceCombo;
    NSTextField *maintenanceSummary;
    NSTextField *maintenanceMessage;
    NSButton *resetPackagesButton;
    NSButton *cancelResetButton;
    BOOL resetPackagesArmed;
    NSDictionary *savedDefaults;
}

- (id)initWithController:(AQXMainWindowController *)c;
- (void)showPreferences:(id)sender;

@end

#endif /* AQX_PREFERENCES_CONTROLLER_H */
