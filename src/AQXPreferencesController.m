/*
 * AQXPreferencesController.m -- nibless settings dialog.
 */
#import "AQXPreferencesController.h"
#import "AQXMainWindowController.h"

@interface AQXPreferencesController (Private)
- (void)buildUI;
- (void)syncFromDefaults;
- (void)applyLive:(id)sender;
- (void)closePanel:(id)sender;
@end

static void aqx_add_label(NSView *cv, NSString *text, NSRect frame)
{
    NSTextField *l = [[NSTextField alloc] initWithFrame:frame];
    [l setStringValue:text];
    [l setEditable:NO];
    [l setSelectable:NO];
    [l setBezeled:NO];
    [l setDrawsBackground:NO];
    [l setFont:[NSFont systemFontOfSize:12.0f]];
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
    [l setDrawsBackground:NO];
    [l setFont:[NSFont systemFontOfSize:10.0f]];
    [l setAlignment:NSLeftTextAlignment];
    [cv addSubview:l];
    [l release];
}

@implementation AQXPreferencesController

- (id)initWithController:(AQXMainWindowController *)c
{
    NSWindow *w;
    NSRect frame = NSMakeRect(0, 0, 420, 372);
    w = [[NSWindow alloc] initWithContentRect:frame
                                     styleMask:(NSTitledWindowMask | NSClosableWindowMask)
                                       backing:NSBackingStoreBuffered
                                         defer:NO];
    [w setTitle:@"AquaTeX Settings"];
    [w setReleasedWhenClosed:NO];
    [w center];
    self = [super initWithWindow:w];
    if (!self) { [w release]; return nil; }
    controller = c; /* not retained; controller owns us */
    [self buildUI];
    [self syncFromDefaults];
    return self;
}

- (void)dealloc
{
    [super dealloc];
}

- (void)buildUI
{
    NSView *cv = [[self window] contentView];
    NSButton *closeBtn;

    aqx_add_label(cv, @"Font:", NSMakeRect(20, 316, 100, 20));
    fontPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(130, 312, 260, 26)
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

    aqx_add_label(cv, @"Size:", NSMakeRect(20, 280, 100, 20));
    sizeCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(130, 276, 90, 26)];
    {
        NSArray *sizes = [NSArray arrayWithObjects:@"9",@"10",@"11",@"12",@"13",@"14",@"16",@"18",@"20",@"24",nil];
        [sizeCombo addItemsWithObjectValues:sizes];
    }
    [sizeCombo setTarget:self];
    [sizeCombo setAction:@selector(applyLive:)];
    [cv addSubview:sizeCombo];
    [sizeCombo release];

    aqx_add_label(cv, @"Line spacing:", NSMakeRect(20, 244, 100, 20));
    lineSpacingCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(130, 240, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0",@"1",@"2",@"3",@"4",@"6",@"8",nil];
        [lineSpacingCombo addItemsWithObjectValues:vals];
    }
    [lineSpacingCombo setTarget:self];
    [lineSpacingCombo setAction:@selector(applyLive:)];
    [cv addSubview:lineSpacingCombo];
    [lineSpacingCombo release];

    aqx_add_label(cv, @"Indent width:", NSMakeRect(20, 208, 100, 20));
    indentCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(130, 206, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"2", @"4", @"8", nil];
        [indentCombo addItemsWithObjectValues:vals];
    }
    [indentCombo setTarget:self];
    [indentCombo setAction:@selector(applyLive:)];
    [cv addSubview:indentCombo];
    [indentCombo release];

    wrapCheck = [[NSButton alloc] initWithFrame:NSMakeRect(130, 168, 200, 20)];
    [wrapCheck setButtonType:NSSwitchButton];
    [wrapCheck setTitle:@"Wrap lines"];
    [wrapCheck setTarget:self];
    [wrapCheck setAction:@selector(applyLive:)];
    [cv addSubview:wrapCheck];
    [wrapCheck release];

    aqx_add_label(cv, @"Idle delay (s):", NSMakeRect(20, 128, 100, 20));
    idleDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(130, 126, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.02", @"0.05", @"0.1",
                                                  @"0.15", @"0.25", @"0.4", @"0.6", @"1", nil];
        [idleDebounceCombo addItemsWithObjectValues:vals];
    }
    [idleDebounceCombo setTarget:self];
    [idleDebounceCombo setAction:@selector(applyLive:)];
    [cv addSubview:idleDebounceCombo];
    [idleDebounceCombo release];

    aqx_add_label(cv, @"Typing delay (s):", NSMakeRect(20, 92, 100, 20));
    typingDebounceCombo = [[NSComboBox alloc] initWithFrame:NSMakeRect(130, 90, 90, 26)];
    {
        NSArray *vals = [NSArray arrayWithObjects:@"0", @"0.05", @"0.1", @"0.2",
                                                  @"0.25", @"0.35", @"0.4", @"0.6", @"1", nil];
        [typingDebounceCombo addItemsWithObjectValues:vals];
    }
    [typingDebounceCombo setTarget:self];
    [typingDebounceCombo setAction:@selector(applyLive:)];
    [cv addSubview:typingDebounceCombo];
    [typingDebounceCombo release];
    if ([idleDebounceCombo respondsToSelector:@selector(setToolTip:)])
        [idleDebounceCombo setToolTip:
            @"Seconds to wait after an isolated edit before compiling (default 0.05)."];
    if ([typingDebounceCombo respondsToSelector:@selector(setToolTip:)])
        [typingDebounceCombo setToolTip:
            @"Seconds to wait after rapid typing pauses before compiling (default 0.35)."];
    aqx_add_hint(cv, @"Idle: wait before compiling an isolated edit.",
                 NSMakeRect(20, 66, 380, 14));
    aqx_add_hint(cv, @"Typing: pause required after rapid edits.",
                 NSMakeRect(20, 52, 380, 14));

    /* Compile debounce values are edited above the Close button. */
    closeBtn = [[NSButton alloc] initWithFrame:NSMakeRect(165, 12, 90, 28)];
    [closeBtn setTitle:@"Close"];
    [closeBtn setBezelStyle:NSRoundedBezelStyle];
    [closeBtn setTarget:self];
    [closeBtn setAction:@selector(closePanel:)];
    [closeBtn setKeyEquivalent:@"\r"];
    [closeBtn setToolTip:@"Close settings (Return)"];
    [cv addSubview:closeBtn];
    closeButton = closeBtn;
    [[self window] setDefaultButtonCell:[closeBtn cell]];
    [closeBtn release];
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
        id obj = [d objectForKey:@"AQXIdleDebounceSeconds"];
        float v = obj ? [d floatForKey:@"AQXIdleDebounceSeconds"] : 0.05f;
        if (v < 0.0f || v > 5.0f) v = 0.05f;
        [idleDebounceCombo setStringValue:[NSString stringWithFormat:@"%g", v]];
        obj = [d objectForKey:@"AQXTypingDebounceSeconds"];
        v = obj ? [d floatForKey:@"AQXTypingDebounceSeconds"] : 0.35f;
        if (v < 0.0f || v > 5.0f) v = 0.35f;
        [typingDebounceCombo setStringValue:[NSString stringWithFormat:@"%g", v]];
    }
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

    [d setObject:fontName forKey:@"AQXFontName"];
    [d setFloat:size forKey:@"AQXFontSize"];
    [d setInteger:ls forKey:@"AQXLineSpacing"];
    [d setInteger:iw forKey:@"AQXIndentWidth"];
    [d setBool:wrap forKey:@"AQXWrapLines"];
    [d setFloat:idleDelay forKey:@"AQXIdleDebounceSeconds"];
    [d setFloat:typingDelay forKey:@"AQXTypingDebounceSeconds"];

    [controller applyPreferences];
}

- (void)showPreferences:(id)sender
{
    (void)sender;
    [self syncFromDefaults];
    [self showWindow:nil];
    [[self window] makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (closeButton) [[self window] makeFirstResponder:closeButton];
}

- (void)closePanel:(id)sender
{
    (void)sender;
    [self applyLive:nil];
    [[self window] close];
}

@end
