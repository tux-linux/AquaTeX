/*
 * AQXPreferencesController.m -- nibless Settings sheet attached to the
 * document window through the native NSApplication sheet API.
 */
#import "AQXPreferencesController.h"
#import "AQXMainWindowController.h"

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
@end

static NSArray *aqx_preference_keys(void)
{
    return [NSArray arrayWithObjects:
        @"AQXFontName", @"AQXFontSize", @"AQXLineSpacing", @"AQXIndentWidth",
        @"AQXWrapLines", @"AQXIdleDebounceSeconds",
        @"AQXTypingDebounceSeconds", @"AQXCompletionDelaySeconds",
        @"AQXTextThickness", nil];
}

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

/* Native rounded push button matched to the alert/sheet buttons: the
   13 pt system font and 96x24 frame with a 2 px gap render the same 83 px
   bezel and 16 px bezel-to-bezel spacing as the native save alert. */
static NSButton *aqx_add_sheet_button(NSView *cv, NSString *title,
                                      NSRect frame, id target, SEL action)
{
    NSButton *b = [[NSButton alloc] initWithFrame:frame];
    [b setTitle:title];
    [b setBezelStyle:NSRoundedBezelStyle];
    [b setButtonType:NSMomentaryPushInButton];
    [b setFont:[NSFont systemFontOfSize:13.0f]];
    [b setTarget:target];
    [b setAction:action];
    [cv addSubview:b];
    return [b autorelease];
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

@implementation AQXPreferencesController

- (id)initWithController:(AQXMainWindowController *)c
{
    NSWindow *w;
    NSView *bg;
    NSRect frame = NSMakeRect(0, 0, 440, 420);
    w = [[NSWindow alloc] initWithContentRect:frame
                                     styleMask:NSTitledWindowMask
                                       backing:NSBackingStoreBuffered
                                         defer:NO];
    [w setTitle:@"AquaTeX Settings"];
    [w setReleasedWhenClosed:NO];
    [w setHasShadow:YES];
    bg = [[AQXPrefsBackgroundView alloc] initWithFrame:
        NSMakeRect(0, 0, 440, 420)];
    [bg setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [w setContentView:bg];
    [bg release];
    self = [super initWithWindow:w];
    if (!self) { [w release]; return nil; }
    controller = c; /* not retained; controller owns us */
    savedDefaults = nil;
    [self buildUI];
    [self syncFromDefaults];
    return self;
}

- (void)dealloc
{
    [savedDefaults release];
    [super dealloc];
}

- (void)buildUI
{
    NSView *cv = [[self window] contentView];
    NSButton *resetBtn;
    NSButton *cancelBtn;
    NSButton *saveBtn;

    aqx_add_label(cv, @"Font:", NSMakeRect(18, 380, 110, 26));
    fontPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(138, 380, 240, 26)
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
    [cv addSubview:fontPopup];
    [fontPopup release];

    aqx_add_label(cv, @"Size:", NSMakeRect(18, 346, 110, 26));
    sizeCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 346, 90, 26)];
    {
        NSArray *sizes = [NSArray arrayWithObjects:@"9",@"10",@"11",@"12",@"13",@"14",@"16",@"18",@"20",@"24",nil];
        [sizeCombo addItemsWithObjectValues:sizes];
    }
    [sizeCombo setEditable:YES];
    [sizeCombo setCompletes:NO];
    [sizeCombo setTarget:self];
    [sizeCombo setAction:@selector(applyLive:)];
    [cv addSubview:sizeCombo];
    [sizeCombo release];

    aqx_add_label(cv, @"Line spacing:", NSMakeRect(18, 312, 110, 26));
    lineSpacingCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 312, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0",@"1",@"2",@"3",@"4",@"6",@"8",nil];
        [lineSpacingCombo addItemsWithObjectValues:vals];
    }
    [lineSpacingCombo setEditable:YES];
    [lineSpacingCombo setCompletes:NO];
    [lineSpacingCombo setTarget:self];
    [lineSpacingCombo setAction:@selector(applyLive:)];
    [cv addSubview:lineSpacingCombo];
    [lineSpacingCombo release];

    aqx_add_label(cv, @"Indent width:", NSMakeRect(18, 278, 110, 26));
    indentCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 278, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"2", @"4", @"8", nil];
        [indentCombo addItemsWithObjectValues:vals];
    }
    [indentCombo setEditable:YES];
    [indentCombo setCompletes:NO];
    [indentCombo setTarget:self];
    [indentCombo setAction:@selector(applyLive:)];
    [cv addSubview:indentCombo];
    [indentCombo release];

    wrapCheck = [[NSButton alloc] initWithFrame:NSMakeRect(138, 245, 220, 20)];
    [wrapCheck setButtonType:NSSwitchButton];
    [wrapCheck setTitle:@"Wrap lines"];
    [wrapCheck setTarget:self];
    [wrapCheck setAction:@selector(applyLive:)];
    [cv addSubview:wrapCheck];
    [wrapCheck release];

    aqx_add_label(cv, @"Text thickness:", NSMakeRect(18, 212, 110, 26));
    textThicknessCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 212, 90, 26)];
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
    [cv addSubview:textThicknessCombo];
    [textThicknessCombo release];

    aqx_add_label(cv, @"Idle delay (s):", NSMakeRect(18, 178, 110, 26));
    idleDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 178, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.02", @"0.05", @"0.1",
                                                  @"0.15", @"0.25", @"0.4", @"0.6", @"1", nil];
        [idleDebounceCombo addItemsWithObjectValues:vals];
    }
    [idleDebounceCombo setEditable:YES];
    [idleDebounceCombo setCompletes:NO];
    [idleDebounceCombo setTarget:self];
    [idleDebounceCombo setAction:@selector(applyLive:)];
    [cv addSubview:idleDebounceCombo];
    [idleDebounceCombo release];

    aqx_add_label(cv, @"Typing delay (s):", NSMakeRect(18, 144, 110, 26));
    typingDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 144, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.05", @"0.1", @"0.2",
                                                  @"0.25", @"0.35", @"0.4", @"0.6", @"1", nil];
        [typingDebounceCombo addItemsWithObjectValues:vals];
    }
    [typingDebounceCombo setEditable:YES];
    [typingDebounceCombo setCompletes:NO];
    [typingDebounceCombo setTarget:self];
    [typingDebounceCombo setAction:@selector(applyLive:)];
    [cv addSubview:typingDebounceCombo];
    [typingDebounceCombo release];

    aqx_add_label(cv, @"Completion (s):", NSMakeRect(18, 110, 110, 26));
    completionDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(138, 110, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.05", @"0.1", @"0.15",
                                                  @"0.2", @"0.3", @"0.5", @"1", nil];
        [completionDebounceCombo addItemsWithObjectValues:vals];
    }
    [completionDebounceCombo setEditable:YES];
    [completionDebounceCombo setCompletes:NO];
    [completionDebounceCombo setTarget:self];
    [completionDebounceCombo setAction:@selector(applyLive:)];
    [cv addSubview:completionDebounceCombo];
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
    aqx_add_hint(cv, @"Idle: wait before compiling an isolated edit (0 = immediate).",
                 NSMakeRect(18, 78, 404, 14));
    aqx_add_hint(cv, @"Typing: pause after rapid edits (set both to 0 for live typing).",
                 NSMakeRect(18, 64, 404, 14));
    aqx_add_hint(cv, @"Completion: pause before refreshing suggestions.",
                 NSMakeRect(18, 50, 404, 14));

    resetBtn = aqx_add_sheet_button(cv, @"Reset Defaults",
                                    NSMakeRect(18, 14, 140, 24),
                                    self, @selector(resetDefaults:));
    [resetBtn setToolTip:@"Restore default font, wrapping, text thickness and delay settings"];

    cancelBtn = aqx_add_sheet_button(cv, @"Cancel",
                                     NSMakeRect(228, 14, 96, 24),
                                     self, @selector(cancelPanel:));
    [cancelBtn setKeyEquivalent:@"\033"];
    [cancelBtn setToolTip:@"Cancel changes (Escape)"];

    saveBtn = aqx_add_sheet_button(cv, @"Save",
                                   NSMakeRect(326, 14, 96, 24),
                                   self, @selector(savePanel:));
    [saveBtn setKeyEquivalent:@"\r"];
    [saveBtn setToolTip:@"Save settings (Return)"];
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

- (void)showPreferences:(id)sender
{
    (void)sender;
    if (!controller) return;
    if ([[controller window] attachedSheet]) return;
    [self snapshotDefaults];
    [self syncFromDefaults];
    [NSApp beginSheet:[self window]
       modalForWindow:[controller window]
        modalDelegate:self
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
          contextInfo:NULL];
}

@end
