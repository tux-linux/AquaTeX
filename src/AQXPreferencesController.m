/*
 * AQXPreferencesController.m -- nibless Settings sheet attached to the
 * document window through the native NSApplication sheet API.
 */
#import "AQXPreferencesController.h"
#import "AQXMainWindowController.h"
#import "AQXDebug.h"

@interface AQXPreferencesController (Private)
- (void)buildUI;
- (void)syncFromDefaults;
- (void)snapshotDefaults;
- (void)restoreDefaults;
- (void)applyLive:(id)sender;
- (void)resetDefaults:(id)sender;
- (void)savePanel:(id)sender;
- (void)cancelPanel:(id)sender;
- (void)sheetDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
        contextInfo:(void *)contextInfo;
- (void)resetPackagesClicked:(id)sender;
- (void)cancelResetPackages:(id)sender;
- (void)updateMaintenanceSummary;
- (void)setMaintenanceMessage:(NSString *)msg;
@end

static NSArray *aqx_preference_keys(void)
{
    return [NSArray arrayWithObjects:
        @"AQXFontName", @"AQXFontSize", @"AQXLineSpacing", @"AQXIndentWidth",
        @"AQXWrapLines", @"AQXIdleDebounceSeconds",
        @"AQXTypingDebounceSeconds", @"AQXCompletionDelaySeconds",
        @"AQXTextThickness", nil];
}

@interface AQXPrefsBackgroundView : NSView
@end
@implementation AQXPrefsBackgroundView
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    float y;
    (void)dirty;
    /* Match the native Aqua sheet background (NSDrawWindowBackground alone
       paints a transparent pinstripe tile on Puma). */
    [[NSColor colorWithCalibratedWhite:0.925f alpha:1.0f] set];
    NSRectFill(b);
    [[NSColor colorWithCalibratedWhite:0.875f alpha:1.0f] set];
    for (y = 2.0f; y < b.size.height; y += 5.0f)
        NSRectFill(NSMakeRect(0.0f, y, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.68f alpha:1.0f] set];
    NSFrameRect(b);
}
@end

#ifdef AQX_PUMA
@interface NSTabView (AQXPumaPrefsTabs)
- (void)_layoutTabs;
@end
#endif

/* Puma's native NSTabView centres its tab row unless the tab rects are
   nudged after the private layout pass (same trick as AQXErrorPanel). */
@interface AQXPrefsTabView : NSTabView
@end
@implementation AQXPrefsTabView
#ifdef AQX_PUMA
- (void)_layoutTabs
{
    NSArray *items;
    NSTabViewItem *item;
    NSRect *r;
    float delta;
    int i;
    [super _layoutTabs];
    items = [self tabViewItems];
    if ([items count] < 1) return;
    item = [items objectAtIndex:0];
    r = (NSRect *)((char *)item + 0x30);
    delta = 8.0f - NSMinX(*r);
    for (i = 0; i < (int)[items count]; i++) {
        item = [items objectAtIndex:i];
        r = (NSRect *)((char *)item + 0x30);
        r->origin.x += delta;
    }
}
#endif
@end

static void aqx_add_label(NSView *cv, NSString *text, NSRect frame)
{
    NSTextField *l;
    /* NSTextFieldCell draws a label near the top of a 26 px frame on Puma,
       so lower the frame 4 px to centre it on the 26 px combo boxes. */
    frame.origin.y -= 4.0f;
    l = [[NSTextField alloc] initWithFrame:frame];
    [l setStringValue:text];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setBordered:NO];
    [l setDrawsBackground:NO];
    [l setFont:[NSFont systemFontOfSize:13.0f]];
    [l setAlignment:NSRightTextAlignment];
    [cv addSubview:l];
    [l release];
}

static void aqx_add_hint(NSView *cv, NSString *text, NSRect frame)
{
    NSTextField *l = [[NSTextField alloc] initWithFrame:frame];
    [l setStringValue:text];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setBordered:NO];
    [l setDrawsBackground:NO];
    [l setFont:[NSFont systemFontOfSize:10.0f]];
    [l setAlignment:NSLeftTextAlignment];
    [cv addSubview:l];
    [l release];
}

static NSTextField *aqx_make_text_label(NSRect frame, NSString *text,
                                        float fontSize)
{
    NSTextField *l = [[NSTextField alloc] initWithFrame:frame];
    [l setStringValue:text];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setBordered:NO];
    [l setDrawsBackground:NO];
    [l setFont:[NSFont systemFontOfSize:fontSize]];
    [l setAlignment:NSLeftTextAlignment];
    [[l cell] setWraps:YES];
    return l;
}

/* Native rounded push button matched to the alert/sheet buttons: the
   13 pt system font and 96x24 frame with a 2 px gap render the same 83 px
   bezel and 16 px bezel-to-bezel spacing as the native save alert. */
static NSButton *aqx_make_sheet_button(NSString *title, NSRect frame,
                                       id target, SEL action)
{
    NSButton *b = [[NSButton alloc] initWithFrame:frame];
    [b setTitle:title];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setButtonType:NSMomentaryPushInButton];
    [b setFont:[NSFont systemFontOfSize:13.0f]];
    [b setTarget:target];
    [b setAction:action];
    return [b autorelease];
}

static void aqx_add_button(NSView *cv, NSButton *b)
{
    [cv addSubview:b];
}

@implementation AQXPreferencesController

- (id)initWithController:(AQXMainWindowController *)c
{
    NSWindow *w;
    NSView *bg;
    NSRect frame = NSMakeRect(0, 0, 440, 448);
    w = [[NSWindow alloc] initWithContentRect:frame
                                     styleMask:NSTitledWindowMask
                                       backing:NSBackingStoreBuffered
                                         defer:NO];
    [w setTitle:@"AquaTeX Settings"];
    [w setReleasedWhenClosed:NO];
    [w setHasShadow:YES];
    bg = [[AQXPrefsBackgroundView alloc] initWithFrame:
        NSMakeRect(0, 0, 440, 448)];
    [bg setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [w setContentView:bg];
    [bg release];
    self = [super initWithWindow:w];
    if (!self) { [w release]; return nil; }
    controller = c; /* not retained; controller owns us */
    savedDefaults = nil;
    resetPackagesArmed = NO;
    [self buildUI];
    [self syncFromDefaults];
    return self;
}

- (void)dealloc
{
    [tabView setDelegate:nil];
    [savedDefaults release];
    [cancelResetButton release];
    [super dealloc];
}

- (void)buildUI
{
    NSView *cv = [[self window] contentView];
    NSView *textPage;
    NSTabViewItem *item;
    NSButton *resetBtn;
    NSButton *cancelBtn;
    NSButton *saveBtn;
    NSRect tvFrame = NSMakeRect(10, 46, 420, 392);
    NSRect cr;
    float ph, pw, rowTop, y, fieldX, labelW, comboW, fontW, hintW;

    tabView = [[AQXPrefsTabView alloc] initWithFrame:tvFrame];
    [tabView setTabViewType:NSTopTabsBezelBorder];
    [tabView setFont:[NSFont systemFontOfSize:11.0f]];
    [tabView setAllowsTruncatedLabels:YES];
    [tabView setDelegate:self];
    [cv addSubview:tabView];
    cr = [tabView contentRect];
    if (cr.size.width < 200.0f) cr.size.width = 400.0f;
    if (cr.size.height < 200.0f) cr.size.height = 350.0f;
    pw = cr.size.width;
    ph = cr.size.height;
    aqx_log("prefs tab contentRect %.1fx%.1f", pw, ph);

    textPage = [[NSView alloc] initWithFrame:
        NSMakeRect(0, 0, pw, ph)];
    [textPage setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    fieldX = 138.0f;
    labelW = 110.0f;
    comboW = 90.0f;
    fontW = pw - fieldX - 14.0f;
    if (fontW > 240.0f) fontW = 240.0f;
    if (fontW < 120.0f) fontW = 120.0f;
    hintW = pw - 36.0f;
    rowTop = ph - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Font:", NSMakeRect(18, y, labelW, 26));
    fontPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(fieldX, y, fontW, 26)
                                            pullsDown:NO];
    {
        NSArray *families = [[NSFontManager sharedFontManager] availableFontFamilies];
        NSMutableArray *fixed = [NSMutableArray array];
        NSEnumerator *e = [families objectEnumerator];
        NSString *name;
        while ((name = [e nextObject])) {
            NSFont *f = [[NSFontManager sharedFontManager]
                fontWithFamily:name traits:0 weight:5 size:12.0f];
            if (f && [f isFixedPitch]) [fixed addObject:name];
        }
        [fixed sortUsingSelector:@selector(caseInsensitiveCompare:)];
        if ([fixed count] == 0) {
            [fixed addObject:@"Monaco"];
            [fixed addObject:@"Courier"];
        }
        e = [fixed objectEnumerator];
        while ((name = [e nextObject])) [fontPopup addItemWithTitle:name];
    }
    [fontPopup setTarget:self];
    [fontPopup setAction:@selector(applyLive:)];
    [textPage addSubview:fontPopup];
    [fontPopup release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Size:", NSMakeRect(18, y, labelW, 26));
    sizeCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *sizes = [NSArray arrayWithObjects:@"9",@"10",@"11",@"12",@"13",@"14",@"16",@"18",@"20",@"24",nil];
        [sizeCombo addItemsWithObjectValues:sizes];
    }
    [sizeCombo setEditable:YES];
    [sizeCombo setCompletes:NO];
    [sizeCombo setTarget:self];
    [sizeCombo setAction:@selector(applyLive:)];
    [textPage addSubview:sizeCombo];
    [sizeCombo release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Line spacing:", NSMakeRect(18, y, labelW, 26));
    lineSpacingCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0",@"1",@"2",@"3",@"4",@"6",@"8",nil];
        [lineSpacingCombo addItemsWithObjectValues:vals];
    }
    [lineSpacingCombo setEditable:YES];
    [lineSpacingCombo setCompletes:NO];
    [lineSpacingCombo setTarget:self];
    [lineSpacingCombo setAction:@selector(applyLive:)];
    [textPage addSubview:lineSpacingCombo];
    [lineSpacingCombo release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Indent width:", NSMakeRect(18, y, labelW, 26));
    indentCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"2", @"4", @"8", nil];
        [indentCombo addItemsWithObjectValues:vals];
    }
    [indentCombo setEditable:YES];
    [indentCombo setCompletes:NO];
    [indentCombo setTarget:self];
    [indentCombo setAction:@selector(applyLive:)];
    [textPage addSubview:indentCombo];
    [indentCombo release];
    rowTop = y - 6.0f;

    y = rowTop - 20.0f;
    wrapCheck = [[NSButton alloc] initWithFrame:NSMakeRect(fieldX, y, 220.0f, 20.0f)];
    [wrapCheck setButtonType:NSSwitchButton];
    [wrapCheck setTitle:@"Wrap lines"];
    [wrapCheck setTarget:self];
    [wrapCheck setAction:@selector(applyLive:)];
    [textPage addSubview:wrapCheck];
    [wrapCheck release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Text thickness:", NSMakeRect(18, y, labelW, 26));
    textThicknessCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.1", @"0.2", @"0.3",
                                                   @"0.4", @"0.5", @"0.75", @"1", nil];
        [textThicknessCombo addItemsWithObjectValues:vals];
    }
    [textThicknessCombo setEditable:YES];
    [textThicknessCombo setCompletes:NO];
    [textThicknessCombo setTarget:self];
    [textThicknessCombo setAction:@selector(applyLive:)];
    if ([textThicknessCombo respondsToSelector:@selector(setToolTip:)])
        [textThicknessCombo setToolTip:
            @"Stroke width added to preview glyph outlines in points (0 = plain fill; default 0). Also honors TEXT_THICKNESS when no saved value is set."];
    [textPage addSubview:textThicknessCombo];
    [textThicknessCombo release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Idle delay (s):", NSMakeRect(18, y, labelW, 26));
    idleDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.02", @"0.05", @"0.1",
                                                  @"0.15", @"0.25", @"0.4", @"0.6", @"1", nil];
        [idleDebounceCombo addItemsWithObjectValues:vals];
    }
    [idleDebounceCombo setEditable:YES];
    [idleDebounceCombo setCompletes:NO];
    [idleDebounceCombo setTarget:self];
    [idleDebounceCombo setAction:@selector(applyLive:)];
    [textPage addSubview:idleDebounceCombo];
    [idleDebounceCombo release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Typing delay (s):", NSMakeRect(18, y, labelW, 26));
    typingDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.05", @"0.1", @"0.2",
                                                  @"0.25", @"0.35", @"0.4", @"0.6", @"1", nil];
        [typingDebounceCombo addItemsWithObjectValues:vals];
    }
    [typingDebounceCombo setEditable:YES];
    [typingDebounceCombo setCompletes:NO];
    [typingDebounceCombo setTarget:self];
    [typingDebounceCombo setAction:@selector(applyLive:)];
    [textPage addSubview:typingDebounceCombo];
    [typingDebounceCombo release];
    rowTop = y - 6.0f;

    y = rowTop - 26.0f;
    aqx_add_label(textPage, @"Completion (s):", NSMakeRect(18, y, labelW, 26));
    completionDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(fieldX, y, comboW, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.05", @"0.1", @"0.15",
                                                  @"0.2", @"0.3", @"0.5", @"1", nil];
        [completionDebounceCombo addItemsWithObjectValues:vals];
    }
    [completionDebounceCombo setEditable:YES];
    [completionDebounceCombo setCompletes:NO];
    [completionDebounceCombo setTarget:self];
    [completionDebounceCombo setAction:@selector(applyLive:)];
    [textPage addSubview:completionDebounceCombo];
    [completionDebounceCombo release];
    if ([completionDebounceCombo respondsToSelector:@selector(setToolTip:)])
        [completionDebounceCombo setToolTip:
            @"Seconds to wait after typing pauses before refreshing completion suggestions (default 0.12)."];
    if ([idleDebounceCombo respondsToSelector:@selector(setToolTip:)])
        [idleDebounceCombo setToolTip:
            @"Seconds to wait after an isolated edit before compiling (default 0.05; 0 = immediate)."];
    if ([typingDebounceCombo respondsToSelector:@selector(setToolTip:)])
        [typingDebounceCombo setToolTip:
            @"Seconds to wait after rapid typing pauses before compiling (default 0.35; 0 = immediate live typing)."];
    rowTop = y - 6.0f;
    aqx_add_hint(textPage, @"Idle: wait before compiling an isolated edit (0 = immediate).",
                 NSMakeRect(18, rowTop - 14.0f, hintW, 14));
    rowTop -= 16.0f;
    aqx_add_hint(textPage, @"Typing: pause after rapid edits (set both to 0 for live typing).",
                 NSMakeRect(18, rowTop - 14.0f, hintW, 14));
    rowTop -= 16.0f;
    aqx_add_hint(textPage, @"Completion: pause before refreshing suggestions.",
                 NSMakeRect(18, rowTop - 14.0f, hintW, 14));

    maintenancePage = [[NSView alloc] initWithFrame:
        NSMakeRect(0, 0, pw, ph)];
    [maintenancePage setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    maintenanceSummary = aqx_make_text_label(
        NSMakeRect(18, ph - 46.0f, pw - 36.0f, 24.0f), @"", 13.0f);
    [maintenancePage addSubview:maintenanceSummary];
    [maintenanceSummary release];
    maintenanceMessage = aqx_make_text_label(
        NSMakeRect(18, 82.0f, pw - 36.0f, ph - 150.0f), @"", 11.0f);
    [maintenancePage addSubview:maintenanceMessage];
    [maintenanceMessage release];

    resetPackagesButton = aqx_make_sheet_button(
        @"Reset Installed Packages...", NSMakeRect(18, 40, 218, 24),
        self, @selector(resetPackagesClicked:));
    [resetPackagesButton setToolTip:
        @"Remove all packages downloaded into your user TeX tree and restore a clean default inventory"];
    aqx_add_button(maintenancePage, resetPackagesButton);

    cancelResetButton = [aqx_make_sheet_button(
        @"Cancel", NSMakeRect(244, 40, 90, 24),
        self, @selector(cancelResetPackages:)) retain];
    [maintenancePage addSubview:cancelResetButton];
    [cancelResetButton removeFromSuperview];

    item = [[NSTabViewItem alloc] initWithIdentifier:@"editing"];
    [item setLabel:@"Text Editing"];
    [item setView:textPage];
    [tabView addTabViewItem:item];
    [item release];
    [textPage release];

    item = [[NSTabViewItem alloc] initWithIdentifier:@"maintenance"];
    [item setLabel:@"Maintenance"];
    [item setView:maintenancePage];
    [tabView addTabViewItem:item];
    [item release];
    [maintenancePage release];

    [tabView selectTabViewItemAtIndex:0];

    resetBtn = aqx_make_sheet_button(@"Reset Defaults",
                                     NSMakeRect(18, 14, 140, 24),
                                     self, @selector(resetDefaults:));
    [resetBtn setToolTip:@"Restore default font, wrapping, text thickness and delay settings"];
    aqx_add_button(cv, resetBtn);

    cancelBtn = aqx_make_sheet_button(@"Cancel",
                                      NSMakeRect(228, 14, 96, 24),
                                      self, @selector(cancelPanel:));
    [cancelBtn setKeyEquivalent:@"\033"];
    [cancelBtn setToolTip:@"Cancel changes (Escape)"];
    aqx_add_button(cv, cancelBtn);

    saveBtn = aqx_make_sheet_button(@"Save",
                                    NSMakeRect(326, 14, 96, 24),
                                    self, @selector(savePanel:));
    [saveBtn setKeyEquivalent:@"\r"];
    [saveBtn setToolTip:@"Save settings (Return)"];
    aqx_add_button(cv, saveBtn);
    [[self window] setDefaultButtonCell:[saveBtn cell]];
}

- (void)syncFromDefaults
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *fontName = [d stringForKey:@"AQXFontName"];
    float size = [d floatForKey:@"AQXFontSize"];
    int ls = [d integerForKey:@"AQXLineSpacing"];
    int iw = [d integerForKey:@"AQXIndentWidth"];
    id wrapObj = [d objectForKey:@"AQXWrapLines"];

    if (!fontName || ![fontName length]) fontName = @"Monaco";
    if (size < 9.0f || size > 72.0f) size = 11.0f;
    if (iw != 2 && iw != 4 && iw != 8) iw = 4;
    if (ls < 0) ls = 0; if (ls > 24) ls = 24;

    if ([fontPopup indexOfItemWithTitle:fontName] >= 0)
        [fontPopup selectItemWithTitle:fontName];
    else {
        [fontPopup insertItemWithTitle:fontName atIndex:0];
        [fontPopup selectItemAtIndex:0];
    }
    [sizeCombo setStringValue:[NSString stringWithFormat:@"%g", size]];
    [lineSpacingCombo setStringValue:[NSString stringWithFormat:@"%d", ls]];
    [indentCombo setStringValue:[NSString stringWithFormat:@"%d", iw]];
    [wrapCheck setState:((wrapObj == nil) ? YES : [d boolForKey:@"AQXWrapLines"]) ? NSOnState : NSOffState];
    {
        float tv = aqx_preview_text_thickness();
        if (tv < 0.0f) tv = 0.0f;
        if (tv > 2.0f) tv = 2.0f;
        [textThicknessCombo setStringValue:[NSString stringWithFormat:@"%g", tv]];
    }
    {
        id obj = [d objectForKey:@"AQXIdleDebounceSeconds"];
        float v = obj ? [d floatForKey:@"AQXIdleDebounceSeconds"] : 0.05f;
        if (v < 0.0f || v > 5.0f) v = 0.05f;
        [idleDebounceCombo setStringValue:[NSString stringWithFormat:@"%g", v]];
        obj = [d objectForKey:@"AQXTypingDebounceSeconds"];
        v = obj ? [d floatForKey:@"AQXTypingDebounceSeconds"] : 0.35f;
        if (v < 0.0f || v > 5.0f) v = 0.35f;
        [typingDebounceCombo setStringValue:[NSString stringWithFormat:@"%g", v]];
        obj = [d objectForKey:@"AQXCompletionDelaySeconds"];
        v = obj ? [d floatForKey:@"AQXCompletionDelaySeconds"] : 0.12f;
        if (v < 0.0f || v > 5.0f) v = 0.12f;
        [completionDebounceCombo setStringValue:[NSString stringWithFormat:@"%g", v]];
    }
    [self updateMaintenanceSummary];
}

- (void)snapshotDefaults
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    NSArray *keys = aqx_preference_keys();
    NSEnumerator *e = [keys objectEnumerator];
    NSString *key;
    while ((key = [e nextObject])) {
        id v = [d objectForKey:key];
        if (v) [dict setObject:v forKey:key];
    }
    [savedDefaults release];
    savedDefaults = [dict copy];
}

- (void)restoreDefaults
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSArray *keys = aqx_preference_keys();
    NSEnumerator *e = [keys objectEnumerator];
    NSString *key;
    while ((key = [e nextObject])) {
        id v = [savedDefaults objectForKey:key];
        if (v) [d setObject:v forKey:key];
        else [d removeObjectForKey:key];
    }
    [d synchronize];
}

- (void)applyLive:(id)sender
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *fontName = [fontPopup titleOfSelectedItem];
    float size = [sizeCombo floatValue];
    int ls = [lineSpacingCombo intValue];
    int iw = [indentCombo intValue];
    BOOL wrap = ([wrapCheck state] == NSOnState);
    float idleDelay = [idleDebounceCombo floatValue];
    float typingDelay = [typingDebounceCombo floatValue];
    float completionDelay = [completionDebounceCombo floatValue];
    float textThickness = [textThicknessCombo floatValue];
    (void)sender;

    if (!fontName || ![fontName length]) fontName = @"Monaco";
    if (size < 9.0f) size = 9.0f;
    if (size > 72.0f) size = 72.0f;
    if (ls < 0) ls = 0;
    if (ls > 24) ls = 24;
    if (iw != 2 && iw != 4 && iw != 8) iw = 4;
    if (idleDelay < 0.0f) idleDelay = 0.0f;
    if (idleDelay > 5.0f) idleDelay = 5.0f;
    if (typingDelay < 0.0f) typingDelay = 0.0f;
    if (typingDelay > 5.0f) typingDelay = 5.0f;
    if (completionDelay < 0.0f) completionDelay = 0.0f;
    if (completionDelay > 5.0f) completionDelay = 5.0f;
    if (textThickness < 0.0f) textThickness = 0.0f;
    if (textThickness > 2.0f) textThickness = 2.0f;

    [d setObject:fontName forKey:@"AQXFontName"];
    [d setFloat:size forKey:@"AQXFontSize"];
    [d setInteger:ls forKey:@"AQXLineSpacing"];
    [d setInteger:iw forKey:@"AQXIndentWidth"];
    [d setBool:wrap forKey:@"AQXWrapLines"];
    [d setFloat:idleDelay forKey:@"AQXIdleDebounceSeconds"];
    [d setFloat:typingDelay forKey:@"AQXTypingDebounceSeconds"];
    [d setFloat:completionDelay forKey:@"AQXCompletionDelaySeconds"];
    [d setFloat:textThickness forKey:@"AQXTextThickness"];
    [d synchronize];

    [controller applyPreferences];
}

- (void)updateMaintenanceSummary
{
    if (!maintenanceSummary) return;
    [maintenanceSummary setStringValue:[NSString stringWithFormat:
        @"Installed user packages: %d", [controller installedPackageCount]]];
}

- (void)setMaintenanceMessage:(NSString *)msg
{
    if (maintenanceMessage) [maintenanceMessage setStringValue:msg ? msg : @""];
}

- (void)cancelResetPackages:(id)sender
{
    (void)sender;
    resetPackagesArmed = NO;
    if (resetPackagesButton) [resetPackagesButton setTitle:@"Reset Installed Packages..."];
    if (cancelResetButton) [cancelResetButton removeFromSuperview];
    [self updateMaintenanceSummary];
    [self setMaintenanceMessage:
        @"Resetting removes every package downloaded into your user TeX tree "
        @"and restores the package inventory to its fresh default. Bundled "
        @"TeX Live files, settings and your documents are not changed."];
}

- (void)resetPackagesClicked:(id)sender
{
    (void)sender;
    if (!resetPackagesArmed) {
        int count = [controller installedPackageCount];
        aqx_log("prefs resetPackagesClicked count=%d", count);
        resetPackagesArmed = YES;
        [resetPackagesButton setTitle:@"Confirm Reset Packages"];
        [self setMaintenanceMessage:[NSString stringWithFormat:
            @"Remove all %d installed user package%@ and reset the package "
            @"inventory to default?\n\nThis cannot be undone. Packages will "
            @"need to be downloaded again before they can be used.",
            count, (count == 1 ? @"" : @"s")]];
        if (cancelResetButton) [maintenancePage addSubview:cancelResetButton];
        return;
    }
    {
        BOOL ok = [controller resetInstalledPackages];
        aqx_log("prefs resetInstalledPackages ok=%d", ok);
        resetPackagesArmed = NO;
        [resetPackagesButton setTitle:@"Reset Installed Packages..."];
        if (cancelResetButton) [cancelResetButton removeFromSuperview];
        [self updateMaintenanceSummary];
        if (ok) {
            [self setMaintenanceMessage:
                @"Installed packages reset to default. The user TeX tree is "
                @"empty and bundled TeX Live files remain available."];
        } else {
            [self setMaintenanceMessage:
                @"Could not reset packages because a package operation is in "
                @"progress. Wait for it to finish and try again."];
        }
    }
}

- (void)resetDefaults:(id)sender
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    (void)sender;
    [d removeObjectForKey:@"AQXFontName"];
    [d removeObjectForKey:@"AQXFontSize"];
    [d removeObjectForKey:@"AQXLineSpacing"];
    [d removeObjectForKey:@"AQXIndentWidth"];
    [d removeObjectForKey:@"AQXWrapLines"];
    [d removeObjectForKey:@"AQXIdleDebounceSeconds"];
    [d removeObjectForKey:@"AQXTypingDebounceSeconds"];
    [d removeObjectForKey:@"AQXCompletionDelaySeconds"];
    [d removeObjectForKey:@"AQXTextThickness"];
    [d synchronize];
    [self syncFromDefaults];
    [controller applyPreferences];
}

- (void)savePanel:(id)sender
{
    (void)sender;
    [self applyLive:nil];
    [NSApp endSheet:[self window] returnCode:NSOKButton];
}

- (void)cancelPanel:(id)sender
{
    (void)sender;
    [self restoreDefaults];
    [controller preferencesCanceled];
    [NSApp endSheet:[self window] returnCode:NSCancelButton];
}

- (void)sheetDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
        contextInfo:(void *)contextInfo
{
    (void)returnCode;
    (void)contextInfo;
    [sheet orderOut:nil];
}

- (void)tabView:(NSTabView *)tv didSelectTabViewItem:(NSTabViewItem *)item
{
    (void)tv;
    if (resetPackagesArmed &&
        ![[item identifier] isEqualToString:@"maintenance"])
        [self cancelResetPackages:nil];
}

- (void)showPreferences:(id)sender
{
    (void)sender;
    if (!controller) return;
    if ([[controller window] attachedSheet]) return;
    [self cancelResetPackages:nil];
    [self snapshotDefaults];
    [self syncFromDefaults];
    [tabView selectTabViewItemAtIndex:0];
    [NSApp beginSheet:[self window]
       modalForWindow:[controller window]
        modalDelegate:self
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
          contextInfo:NULL];
}

@end
