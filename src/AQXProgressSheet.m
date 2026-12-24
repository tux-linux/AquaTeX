/*
 * AQXProgressSheet.m -- growing confirmation/progress sheet with native
 * Aqua buttons and NSProgressIndicator.
 */
#import "AQXProgressSheet.h"

/* Optional 10.1+ selector; declared locally because the Puma SDK header
   does not mention it. */
@interface NSObject (AQXProgressVectorMovement)
- (void)setUsesVectorMovement:(BOOL)flag;
@end

#ifdef AQX_PKG_DEBUG
static void aqx_psdbg(const char *m){FILE *f=fopen("/tmp/aqx-pkg-debug.log","a");if(f){fprintf(f,"%s\n",m);fclose(f);}}
#else
#define aqx_psdbg(m) ((void)0)
#endif

#define AQX_PS_WIDTH 440.0f
#define AQX_PS_PROGRESS_EXTRA 54.0f

@interface AQXProgressSheetBackground : NSView
@end
@implementation AQXProgressSheetBackground
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    float y;
    (void)dirty;
    [[NSColor colorWithCalibratedWhite:0.925f alpha:1.0f] set];
    NSRectFill(b);
    [[NSColor colorWithCalibratedWhite:0.875f alpha:1.0f] set];
    for (y = 2.0f; y < b.size.height; y += 5.0f)
        NSRectFill(NSMakeRect(0.0f, y, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.68f alpha:1.0f] set];
    NSFrameRect(b);
}
@end

@implementation AQXProgressSheet

- (id)init
{
    self = [super init];
    if (self) {
        delegate = nil;
        hostWindow = nil;
        showing = NO;
        progressMode = NO;
        baseHeight = 0.0f;
        messageHeight = 0.0f;
    }
    return self;
}

- (void)dealloc
{
    [self close];
    [super dealloc];
}

- (void)setDelegate:(id)d
{
    delegate = d;
}

- (BOOL)isShowing { return showing; }

- (void)sheetDidEnd:(NSWindow *)s returnCode:(int)code contextInfo:(void *)info
{
    (void)s; (void)code; (void)info;
}

- (void)buildSheet
{
    sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, AQX_PS_WIDTH, 150)
                                         styleMask:NSTitledWindowMask
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    if (!sheet) return;
    [sheet setReleasedWhenClosed:NO];
    [sheet setTitle:@"AquaTeX"];
    [sheet setHasShadow:YES];
    bg = [[AQXProgressSheetBackground alloc] initWithFrame:NSMakeRect(0, 0, AQX_PS_WIDTH, 150)];
    [bg setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [sheet setContentView:bg];
    [bg release];

    titleLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(18, 0, 404, 18)];
    [titleLabel setEditable:NO];
    [titleLabel setSelectable:NO];
    [titleLabel setBezeled:NO];
    [titleLabel setBordered:NO];
    [titleLabel setDrawsBackground:NO];
    /* 13 pt bold: matches the native NSAlertPanel message text height
       (measured 13 px of ink vs 11 px at 12 pt on Puma). */
    [titleLabel setFont:[NSFont boldSystemFontOfSize:13.0f]];
    [titleLabel setStringValue:@""];
    [bg addSubview:titleLabel];
    [titleLabel release];

    messageField = [[NSTextField alloc] initWithFrame:NSMakeRect(18, 0, 404, 40)];
    [messageField setEditable:NO];
    [messageField setSelectable:NO];
    [messageField setBezeled:NO];
    [messageField setBordered:NO];
    [messageField setDrawsBackground:NO];
    [messageField setFont:[NSFont systemFontOfSize:11.0f]];
    [messageField setTextColor:[NSColor controlTextColor]];
    [[messageField cell] setWraps:YES];
    [messageField setStringValue:@""];
    [bg addSubview:messageField];
    [messageField release];

    detailLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(18, 0, 404, 16)];
    [detailLabel setEditable:NO];
    [detailLabel setSelectable:NO];
    [detailLabel setBezeled:NO];
    [detailLabel setBordered:NO];
    [detailLabel setDrawsBackground:NO];
    [detailLabel setFont:[NSFont systemFontOfSize:11.0f]];
    [detailLabel setStringValue:@""];
    [detailLabel retain];

    bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(18, 0, 404, 20)];
    [bar setIndeterminate:NO];
    [bar setMinValue:0.0];
    [bar setMaxValue:100.0];
    [bar setDoubleValue:0.0];
    [bar setControlSize:NSRegularControlSize];
    if ([bar respondsToSelector:@selector(setUsesVectorMovement:)])
        [(id)bar setUsesVectorMovement:YES];
    [bar retain];

    /* Explicit 13 pt: the NSButton default is 12 pt (see tools/fontprobe.m,
       run on the guest), but the native save panel/alert buttons use the
       13 pt system font, so 12 pt rendered visibly smaller than Don't
       Save/Save/Cancel.  A 96 px frame renders an 83 px bezel
       (border-to-border) on Puma, matching the native Cancel button. */
    okButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 96, 24)];
    [okButton setBezelStyle:NSRoundedBezelStyle];
    [okButton setButtonType:NSMomentaryPushInButton];
    [okButton setFont:[NSFont systemFontOfSize:13.0f]];
    [okButton setTarget:self];
    [okButton setAction:@selector(okClicked:)];
    [okButton setKeyEquivalent:@"\r"];
    [bg addSubview:okButton];
    [okButton release];

    cancelButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 96, 24)];
    [cancelButton setBezelStyle:NSRoundedBezelStyle];
    [cancelButton setButtonType:NSMomentaryPushInButton];
    [cancelButton setFont:[NSFont systemFontOfSize:13.0f]];
    [cancelButton setTarget:self];
    [cancelButton setAction:@selector(cancelClicked:)];
    [cancelButton setKeyEquivalent:@"\033"];
    [bg addSubview:cancelButton];
    [cancelButton release];
}

/* Bold the lead-in labels ("Package:", "Packages to install:",
   "Download size:", "Warning:", ...) while leaving the values in the
   regular body font. */
- (NSAttributedString *)formattedMessageForText:(NSString *)message
{
    NSString *text = message ? message : @"";
    NSFont *regular = [NSFont systemFontOfSize:11.0f];
    NSFont *bold = [NSFont boldSystemFontOfSize:11.0f];
    NSColor *ink = [NSColor controlTextColor];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        regular, NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSMutableAttributedString *attr = [[[NSMutableAttributedString alloc]
        initWithString:text attributes:attrs] autorelease];
    NSArray *labels = [NSArray arrayWithObjects:
        @"Package:", @"Packages to install:", @"Dependencies to install:",
        @"Download size:", @"Warning:", @"Missing file:", nil];
    unsigned int pos = 0, len = [text length];
    while (pos < len) {
        unsigned int end = pos;
        NSString *line;
        NSEnumerator *e;
        NSString *label;
        while (end < len && [text characterAtIndex:end] != '\n') end++;
        line = [text substringWithRange:NSMakeRange(pos, end - pos)];
        e = [labels objectEnumerator];
        while ((label = [e nextObject])) {
            if ([line hasPrefix:label]) {
                [attr addAttribute:NSFontAttributeName value:bold
                             range:NSMakeRange(pos, [label length])];
                break;
            }
        }
        pos = end + 1;
    }
    return attr;
}

- (float)messageHeightForWidth:(float)w text:(NSString *)message
{
    NSSize sz;
    float mh;
    if (!messageField) return 16.0f;
    [messageField setAttributedStringValue:
        [self formattedMessageForText:message]];
    sz = [[messageField cell] cellSizeForBounds:NSMakeRect(0, 0, w, 10000.0f)];
    mh = sz.height + 2.0f;
    if (mh < 16.0f) mh = 16.0f;
    return mh;
}

- (void)layoutForHeight:(float)h
{
    float btnY = 14.0f;
    /* Measured against the native save alert on Puma (pk24.png), using
       bezel border-to-border positions on the button center row: native
       Cancel is 83 px wide and Save sits 16 px from Don't Save; a 96 px
       frame with a 2 px frame gap reproduces both exactly. */
    float btnW = 96.0f, btnH = 24.0f, gap = 2.0f;
    float right = AQX_PS_WIDTH - 18.0f;
    float msgW = AQX_PS_WIDTH - 36.0f;
    float msgBottom;
    [titleLabel setFrame:NSMakeRect(18.0f, h - 30.0f, msgW, 18.0f)];
    if (progressMode) {
        msgBottom = btnY + btnH + 14.0f + 20.0f + 6.0f + 16.0f + 12.0f;
        [detailLabel setFrame:NSMakeRect(18.0f, btnY + btnH + 14.0f + 20.0f + 6.0f,
                                         msgW, 16.0f)];
        [bar setFrame:NSMakeRect(18.0f, btnY + btnH + 14.0f, msgW, 20.0f)];
    } else {
        msgBottom = btnY + btnH + 14.0f;
    }
    [messageField setFrame:NSMakeRect(18.0f, msgBottom, msgW, messageHeight)];
    [okButton setFrame:NSMakeRect(right - btnW, btnY, btnW, btnH)];
    [cancelButton setFrame:NSMakeRect(right - btnW - gap - btnW, btnY, btnW, btnH)];
}

- (void)showConfirmationForWindow:(NSWindow *)window
                            title:(NSString *)title
                          message:(NSString *)message
                    defaultButton:(NSString *)defaultButton
                        altButton:(NSString *)altButton
{
    float msgW = AQX_PS_WIDTH - 36.0f;
    NSRect oldFrame;
    float h;
    if (!window) return;
    if (showing) [self close];
    hostWindow = window;
    if (!sheet) [self buildSheet];
    if (!sheet) return;
    progressMode = NO;
    [detailLabel removeFromSuperview];
    [bar removeFromSuperview];
    [okButton setEnabled:YES];
    [cancelButton setEnabled:YES];
    [okButton setTitle:(defaultButton ? defaultButton : @"OK")];
    [cancelButton setTitle:(altButton ? altButton : @"Cancel")];
    [titleLabel setStringValue:title ? title : @""];
    messageHeight = [self messageHeightForWidth:msgW text:message];
    baseHeight = 12.0f + 18.0f + 4.0f + messageHeight + 14.0f + 24.0f + 14.0f;
    h = baseHeight;
    oldFrame = [sheet frame];
    {
        NSRect newFrame = [NSWindow frameRectForContentRect:
            NSMakeRect(0.0f, 0.0f, AQX_PS_WIDTH, h)
            styleMask:NSTitledWindowMask];
        newFrame.origin = oldFrame.origin;
        [sheet setFrame:newFrame display:NO];
    }
    [bg setFrame:NSMakeRect(0, 0, AQX_PS_WIDTH, h)];
    [self layoutForHeight:h];
    [bg setNeedsDisplay:YES];
    aqx_psdbg("confirm sheet before beginSheet");
    showing = YES;
    [NSApp beginSheet:sheet
       modalForWindow:window
        modalDelegate:self
       didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
          contextInfo:NULL];
    aqx_psdbg("confirm sheet after beginSheet");
}

- (void)beginProgressWithTitle:(NSString *)title
                        detail:(NSString *)detail
                      fraction:(double)fraction
{
    NSRect f;
    float h;
    if (!sheet || !showing || progressMode) return;
    progressMode = YES;
    [okButton setEnabled:NO];
    [cancelButton setEnabled:NO];
    if (title) [titleLabel setStringValue:title];
    [detailLabel setStringValue:detail ? detail : @""];
    [bg addSubview:detailLabel];
    [bg addSubview:bar];
    h = baseHeight + AQX_PS_PROGRESS_EXTRA;
    [self layoutForHeight:h];
    f = [sheet frame];
    f.origin.y -= AQX_PS_PROGRESS_EXTRA;
    f.size.height += AQX_PS_PROGRESS_EXTRA;
    aqx_psdbg("beginProgress before setFrame animate");
    [sheet setFrame:f display:YES animate:YES];
    aqx_psdbg("beginProgress after setFrame animate");
    [self updateTitle:nil detail:detail fraction:fraction];
    [[sheet contentView] setNeedsDisplay:YES];
    [sheet display];
}

- (void)setBarFraction:(double)fraction
{
    if (!bar) return;
    if (fraction < 0.0) {
        /* Keep the native progress indicator determinate on Puma; the
           indeterminate animation path is unstable in 10.1. */
        fraction = 0.0;
    }
    if (fraction > 1.0) fraction = 1.0;
    [bar setIndeterminate:NO];
    [bar setDoubleValue:fraction * 100.0];
    [bar display];
}

- (void)updateTitle:(NSString *)title
             detail:(NSString *)detail
           fraction:(double)fraction
{
    if (!sheet) return;
    if (title) [titleLabel setStringValue:title];
    if (detail) [detailLabel setStringValue:detail];
    if (progressMode && fraction > -1.5)
        [self setBarFraction:fraction];
    if (showing) {
        if (title) [titleLabel display];
        if (detail) [detailLabel display];
    }
}

- (void)okClicked:(id)sender
{
    (void)sender;
    if (!showing || progressMode || ![okButton isEnabled]) return;
    [okButton setEnabled:NO];
    [cancelButton setEnabled:NO];
    if (delegate && [delegate respondsToSelector:@selector(progressSheetDidConfirm:)])
        [(id<AQXProgressSheetDelegate>)delegate progressSheetDidConfirm:self];
}

- (void)cancelClicked:(id)sender
{
    (void)sender;
    if (!showing || progressMode || ![cancelButton isEnabled]) return;
    if (delegate && [delegate respondsToSelector:@selector(progressSheetDidCancel:)])
        [(id<AQXProgressSheetDelegate>)delegate progressSheetDidCancel:self];
    if (showing) [self close];
}

- (void)close
{
    if (!sheet) {
        showing = NO;
        progressMode = NO;
        return;
    }
    {
        NSWindow *oldSheet = sheet;
        aqx_psdbg("progress close before endSheet");
        if (showing) [NSApp endSheet:oldSheet];
        [oldSheet orderOut:nil];
        /* Do not deallocate the sheet while its own button action is still
           unwinding on Puma; release after the current event returns. */
        [oldSheet autorelease];
    }
    sheet = nil;
    bg = nil;
    titleLabel = nil;
    messageField = nil;
    detailLabel = nil;
    bar = nil;
    okButton = nil;
    cancelButton = nil;
    showing = NO;
    progressMode = NO;
    /* Puma's WindowServer leaves the last animation frame of the dismissed
       sheet (often just its buttons) painted over the main window's toolbar
       when the sheet is closed during its slide-up.  Repaint the host window
       after the event unwinds and again once the animation has finished. */
    if (hostWindow) {
        NSWindow *w = hostWindow;
        hostWindow = nil;
        [w setViewsNeedDisplay:YES];
        [w performSelector:@selector(display) withObject:nil afterDelay:0.05];
        [w performSelector:@selector(display) withObject:nil afterDelay:0.5];
    }
    aqx_psdbg("progress close done");
}

@end
