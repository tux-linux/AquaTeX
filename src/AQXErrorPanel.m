/*
 * AQXErrorPanel.m -- docked TeX error list and build log view using a
 * native NSTabView (Aqua tabs) with click-to-jump on errors.
 */
#import "AQXErrorPanel.h"
#import "AQTEmbeddedTerminal.h"

@interface AQXErrorTable : NSTableView
@end

@implementation AQXErrorTable
- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent
{
    (void)theEvent;
    return YES;
}
@end

@interface NSObject (AQXPageResizeTarget)
- (void)pageViewDidResize:(id)view;
@end

#ifndef AQX_PUMA
/* Tiger's NSTopTabsBezelBorder does not visibly frame our custom white page
   views.  Draw a crisp 1 px border on top of the page contents (without
   intercepting clicks) so the panel does not look like a gray-to-white seam. */
@interface AQXPageBorderView : NSView
@end
@implementation AQXPageBorderView
- (BOOL)isOpaque { return NO; }
- (NSView *)hitTest:(NSPoint)p { (void)p; return nil; }
- (void)drawRect:(NSRect)r
{
    (void)r;
    [[NSColor colorWithCalibratedWhite:0.58f alpha:1.0f] set];
    NSFrameRect([self bounds]);
}
@end
#endif

@interface AQXTabPageView : NSView
{
    NSScrollView *trackedScroll;
    id resizeTarget;
#ifndef AQX_PUMA
    NSView *tigerBorder;
#endif
}
- (void)setTrackedScroll:(NSScrollView *)sv;
- (void)setResizeTarget:(id)t;
- (void)showTigerBorder;
@end

@implementation AQXTabPageView
- (void)setTrackedScroll:(NSScrollView *)sv
{
    trackedScroll = sv;
}
- (void)setResizeTarget:(id)t
{
    resizeTarget = t;
}
- (void)showTigerBorder
{
#ifndef AQX_PUMA
    if (tigerBorder) {
        /* Keep the 1px page border above late-added content views such as
           the Packages panel. */
        [tigerBorder removeFromSuperview];
        [tigerBorder setFrame:[self bounds]];
        [self addSubview:tigerBorder];
        return;
    }
    tigerBorder = [[AQXPageBorderView alloc] initWithFrame:[self bounds]];
    [tigerBorder setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [self addSubview:tigerBorder];
    [tigerBorder release];
#endif
}
- (void)finishResize
{
    if (trackedScroll) [trackedScroll setFrame:[self bounds]];
#ifndef AQX_PUMA
    if (tigerBorder) [tigerBorder setFrame:[self bounds]];
#endif
    if (resizeTarget &&
        [resizeTarget respondsToSelector:@selector(pageViewDidResize:)])
        [resizeTarget pageViewDidResize:self];
}
- (void)setFrame:(NSRect)frameRect
{
    [super setFrame:frameRect];
    [self finishResize];
}
- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    [self finishResize];
}
- (BOOL)isOpaque
{
    return YES;
}
- (void)drawRect:(NSRect)rect
{
    (void)rect;
    [[NSColor whiteColor] set];
    NSRectFill([self bounds]);
}
@end

#ifdef AQX_PUMA
@interface NSTabView (AQXPumaTabs)
- (void)_layoutTabs;
@end
#endif

/* Puma's native NSTabView centres its tab row unless the tab rects are
   nudged after the private layout pass (same trick as AquaTerm).  Tiger
   lays tabs out normally. */
@interface AQXTabView : NSTabView
@end
@implementation AQXTabView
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

@interface AQXErrorPanel (Private)
- (void)layoutContents;
- (void)layoutTable;
- (void)layoutLog;
- (void)layoutTerminal;
- (void)layoutPackages;
@end

@implementation AQXErrorPanel

- (id)initWithTarget:(id)t jumpAction:(SEL)action
{
    NSView *errorsPage, *logPage;
    NSTabViewItem *item;
    NSTableColumn *col;
    NSTextFieldCell *cell;
    NSFont *logFont;
    self = [super initWithFrame:NSMakeRect(0, 0, 600, 200)];
    if (!self) return nil;
    target = t;
    jumpAction = action;
    mode = 0;
    errors = [[NSArray alloc] init];
    logText = [@"" retain];
    errorsScrollerShown = YES;
    logScrollerShown = YES;
    inPanelLayout = NO;
    [self setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];

    tabView = [[AQXTabView alloc] initWithFrame:[self bounds]];
    [tabView setTabViewType:NSTopTabsBezelBorder];
    [tabView setFont:[NSFont systemFontOfSize:11.0f]];
    [tabView setAllowsTruncatedLabels:YES];
    [tabView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [tabView setDelegate:self];
    [self addSubview:tabView];

    errorsPage = [[AQXTabPageView alloc] initWithFrame:NSMakeRect(0, 0, 580, 120)];
    [errorsPage setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    scroll = [[NSScrollView alloc] initWithFrame:[errorsPage bounds]];
    [scroll setHasVerticalScroller:YES];
    [scroll setHasHorizontalScroller:NO];
    [scroll setBorderType:NSNoBorder];
    [scroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:[NSColor whiteColor]];

    table = [[AQXErrorTable alloc] initWithFrame:[[scroll contentView] bounds]];
    col = [[NSTableColumn alloc] initWithIdentifier:@"error"];
    cell = [[NSTextFieldCell alloc] initTextCell:@""];
    [cell setEditable:NO];
    [col setDataCell:cell];
    [cell release];
    [col setWidth:560.0f];
    [col setMinWidth:160.0f];
    [table addTableColumn:col];
    [col release];
    [table setHeaderView:nil];
    [table setDataSource:self];
    [table setTarget:self];
    [table setAction:@selector(rowClicked:)];
    [table setDoubleAction:@selector(rowClicked:)];
    [table setRowHeight:17.0f];
    [table setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [table setAllowsEmptySelection:YES];
    [scroll setDocumentView:table];
    [scroll setFrame:[errorsPage bounds]];
    [errorsPage addSubview:scroll];
    if ([errorsPage isKindOfClass:[AQXTabPageView class]]) {
        [(AQXTabPageView *)errorsPage setTrackedScroll:scroll];
        [(AQXTabPageView *)errorsPage setResizeTarget:self];
        [(AQXTabPageView *)errorsPage showTigerBorder];
    }
    item = [[NSTabViewItem alloc] initWithIdentifier:@"errors"];
    [item setLabel:@"Errors"];
    [item setView:errorsPage];
    [tabView addTabViewItem:item];
    [item release];
    [errorsPage release];

    logPage = [[AQXTabPageView alloc] initWithFrame:NSMakeRect(0, 0, 580, 120)];
    [logPage setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    logScroll = [[NSScrollView alloc] initWithFrame:[logPage bounds]];
    [logScroll setHasVerticalScroller:YES];
    [logScroll setHasHorizontalScroller:NO];
    [logScroll setBorderType:NSNoBorder];
    [logScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [logScroll setDrawsBackground:YES];
    [logScroll setBackgroundColor:[NSColor whiteColor]];
    logFont = [NSFont userFixedPitchFontOfSize:10.0f];
    if (!logFont) logFont = [NSFont systemFontOfSize:10.0f];
    logView = [[NSTextView alloc] initWithFrame:[[logScroll contentView] bounds]];
    [logView setEditable:NO];
    [logView setSelectable:YES];
    [logView setRichText:NO];
    [logView setImportsGraphics:NO];
    [logView setFont:logFont];
    [logView setTextColor:[NSColor colorWithCalibratedWhite:0.10f alpha:1.0f]];
    [logView setBackgroundColor:[NSColor whiteColor]];
    [logView setDrawsBackground:YES];
    [logView setVerticallyResizable:YES];
    [logView setHorizontallyResizable:NO];
    [logView setMinSize:NSMakeSize(0.0f, 0.0f)];
    [logView setMaxSize:NSMakeSize(100000.0f, 100000.0f)];
    [logView setTextContainerInset:NSMakeSize(4.0f, 4.0f)];
    [[logView textContainer] setWidthTracksTextView:YES];
    [[logView textContainer] setContainerSize:NSMakeSize(560.0f, 1000000.0f)];
    [logView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [logScroll setDocumentView:logView];
    [logScroll setFrame:[logPage bounds]];
    [logPage addSubview:logScroll];
    if ([logPage isKindOfClass:[AQXTabPageView class]]) {
        [(AQXTabPageView *)logPage setTrackedScroll:logScroll];
        [(AQXTabPageView *)logPage setResizeTarget:self];
        [(AQXTabPageView *)logPage showTigerBorder];
    }
    item = [[NSTabViewItem alloc] initWithIdentifier:@"log"];
    [item setLabel:@"Build Log"];
    [item setView:logPage];
    [tabView addTabViewItem:item];
    [item release];
    [logPage release];

    terminalPage = [[AQXTabPageView alloc] initWithFrame:NSMakeRect(0, 0, 580, 120)];
    [terminalPage setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    terminal = [[AQTEmbeddedTerminal alloc] initWithFrame:[terminalPage bounds]];
    [terminal setWorkingDirectory:NSHomeDirectory()];
    [terminal setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [terminalPage addSubview:terminal];
    if ([terminalPage isKindOfClass:[AQXTabPageView class]]) {
        [(AQXTabPageView *)terminalPage setResizeTarget:self];
        [(AQXTabPageView *)terminalPage showTigerBorder];
    }
    item = [[NSTabViewItem alloc] initWithIdentifier:@"terminal"];
    [item setLabel:@"Terminal"];
    [item setView:terminalPage];
    [tabView addTabViewItem:item];
    [item release];

    packagesPage = [[AQXTabPageView alloc] initWithFrame:NSMakeRect(0, 0, 580, 120)];
    [packagesPage setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    if ([packagesPage isKindOfClass:[AQXTabPageView class]]) {
        [(AQXTabPageView *)packagesPage setResizeTarget:self];
        [(AQXTabPageView *)packagesPage showTigerBorder];
    }
    item = [[NSTabViewItem alloc] initWithIdentifier:@"packages"];
    [item setLabel:@"Packages"];
    [item setView:packagesPage];
    [tabView addTabViewItem:item];
    [item release];

    [tabView selectTabViewItemAtIndex:0];
    return self;
}

- (void)dealloc
{
    if (table) [table setDataSource:nil];
    [tabView setDelegate:nil];
    [terminal shutdown];
    [terminal release];
    [terminalPage release];
    [table release];
    [scroll release];
    [logView release];
    [logScroll release];
    [tabView release];
    [packagesView release];
    [packagesPage release];
    [errors release];
    [logText release];
    [super dealloc];
}

- (int)mode
{
    return mode;
}

- (void)layoutContents
{
    NSRect b = [self bounds];
    NSSize ccs;
    if (tabView) {
        if (b.size.height >= 30.0f)
            [tabView setFrame:NSMakeRect(0.0f, -5.0f, b.size.width,
                                         b.size.height)];
        else
            [tabView setFrame:NSMakeRect(0.0f, 0.0f, b.size.width,
                                         b.size.height)];
    }
    (void)ccs;
    [self layoutTable];
    [self layoutLog];
    [self layoutTerminal];
    [self layoutPackages];
}

- (void)layoutTable
{
    int pass;
    if (!scroll || !table || inPanelLayout) return;
    inPanelLayout = YES;
    for (pass = 0; pass < 2; pass++) {
        NSSize ccs;
        float contentH, th;
        BOOL need;
        ccs = [[scroll contentView] bounds].size;
        if (ccs.width < 1.0f) ccs.width = [scroll bounds].size.width;
        if (ccs.height < 1.0f) ccs.height = [scroll bounds].size.height;
        if (ccs.width < 1.0f) ccs.width = 1.0f;
        if (ccs.height < 1.0f) ccs.height = 1.0f;
        contentH = (float)[errors count] * 17.0f + 2.0f;
        need = contentH > ccs.height + 0.5f;
        if (need != errorsScrollerShown) {
            errorsScrollerShown = need;
            [scroll setHasVerticalScroller:need];
            continue;
        }
        th = contentH < ccs.height ? ccs.height : contentH;
        [table setFrame:NSMakeRect(0.0f, 0.0f, ccs.width, th)];
        [scroll reflectScrolledClipView:[scroll contentView]];
        break;
    }
    inPanelLayout = NO;
}

- (void)pageViewDidResize:(id)view
{
    (void)view;
    [self layoutTable];
    [self layoutLog];
    [self layoutTerminal];
}

- (void)layoutLog
{
    int pass;
    if (!logScroll || !logView || inPanelLayout) return;
    inPanelLayout = YES;
    for (pass = 0; pass < 2; pass++) {
        NSSize cs;
        float lw, minH, contentH;
        BOOL need;
        NSTextContainer *tc;
        NSLayoutManager *lm;
        NSRect used;
        cs = [logScroll contentSize];
        lw = cs.width > 16.0f ? cs.width : 1.0f;
        minH = cs.height > 1.0f ? cs.height : 1.0f;
        [logView setFrameSize:NSMakeSize(lw, minH)];
        tc = [logView textContainer];
        [tc setContainerSize:NSMakeSize(lw > 8.0f ? lw - 8.0f : 1.0f, 1000000.0f)];
        lm = [logView layoutManager];
        [lm glyphRangeForTextContainer:tc];
        used = [lm usedRectForTextContainer:tc];
        contentH = used.size.height + 8.0f;
        need = contentH > minH + 0.5f;
        if (need != logScrollerShown) {
            logScrollerShown = need;
            [logScroll setHasVerticalScroller:need];
            continue;
        }
        [logView setFrameSize:NSMakeSize(lw, contentH < minH ? minH : contentH)];
        break;
    }
    inPanelLayout = NO;
}

- (void)layoutTerminal
{
    if (!terminal || !terminalPage) return;
    [terminal setFrame:[terminalPage bounds]];
}

- (void)layoutPackages
{
    if (!packagesView || !packagesPage) return;
    [packagesView setFrame:[packagesPage bounds]];
}

- (void)setPackagesView:(NSView *)view
{
    if (packagesView == view) return;
    [packagesView removeFromSuperview];
    [packagesView release];
    packagesView = [view retain];
    if (packagesView && packagesPage) {
        [packagesView setFrame:[packagesPage bounds]];
        [packagesView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
        [packagesPage addSubview:packagesView];
        if ([packagesPage isKindOfClass:[AQXTabPageView class]])
            [(AQXTabPageView *)packagesPage showTigerBorder];
        [self layoutPackages];
    }
}

- (void)setFrame:(NSRect)frameRect
{
    [super setFrame:frameRect];
    [self layoutContents];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    NSDrawWindowBackground([self bounds]);
}

- (void)setErrors:(NSArray *)newErrors
{
    NSTabViewItem *item;
    [errors release];
    errors = newErrors ? [newErrors copy] : [[NSArray alloc] init];
    [table reloadData];
    [self layoutContents];
    item = [tabView tabViewItemAtIndex:0];
    if (item) {
        if ([errors count] > 0)
            [item setLabel:[NSString stringWithFormat:@"Errors (%d)",
                                                      (int)[errors count]]];
        else
            [item setLabel:@"Errors"];
    }
    [tabView setNeedsDisplay:YES];
}

- (void)setLog:(NSString *)newLog
{
    if (!newLog) newLog = @"";
    if (logText == newLog || [logText isEqualToString:newLog]) return;
    [logText release];
    logText = [newLog copy];
    [logView setString:logText];
    [self layoutLog];
    [logView scrollRectToVisible:NSMakeRect(0.0f, 0.0f, 1.0f, 1.0f)];
}

- (void)setMode:(int)newMode
{
    if (newMode < 0 || newMode > 3) newMode = 0;
    mode = newMode;
    if (mode == 2 && terminal) [terminal startIfNeeded];
    [tabView selectTabViewItemAtIndex:mode];
    [self layoutContents];
    if (mode == 2) {
        if (terminal) [terminal focus];
    } else if (mode != 3) {
        if (target && [target respondsToSelector:
                @selector(errorPanelDidSelectMode:)])
            [target performSelector:@selector(errorPanelDidSelectMode:)
                         withObject:[NSNumber numberWithInt:mode]];
    }
    if (mode == 1) {
        [logView scrollRectToVisible:NSMakeRect(0.0f, 0.0f, 1.0f, 1.0f)];
        [logScroll reflectScrolledClipView:[logScroll contentView]];
    }
}

- (void)setTerminalWorkingDirectory:(NSString *)dir
{
    if (terminal) [terminal setWorkingDirectory:dir];
}

- (void)shutdownTerminal
{
    if (terminal) [terminal shutdown];
}

- (void)tabView:(NSTabView *)tv
    didSelectTabViewItem:(NSTabViewItem *)item
{
    int idx = (int)[tv indexOfTabViewItem:item];
    mode = (idx == 1) ? 1 : (idx == 2 ? 2 : (idx == 3 ? 3 : 0));
    if (mode == 2 && terminal) [terminal startIfNeeded];
    [self layoutContents];
    if (mode == 2) {
        if (terminal) [terminal focus];
    } else if (mode != 3) {
        if (target && [target respondsToSelector:
                @selector(errorPanelDidSelectMode:)])
            [target performSelector:@selector(errorPanelDidSelectMode:)
                         withObject:[NSNumber numberWithInt:mode]];
    }
}

- (int)numberOfRowsInTableView:(NSTableView *)tv
{
    (void)tv;
    return (int)[errors count];
}

- (id)tableView:(NSTableView *)tv
    objectValueForTableColumn:(NSTableColumn *)col row:(int)row
{
    id item;
    (void)tv;
    (void)col;
    if (row < 0 || row >= (int)[errors count]) return @"";
    item = [errors objectAtIndex:row];
    if ([item isKindOfClass:[NSDictionary class]])
        return [item objectForKey:@"display"];
    return [item description];
}

- (void)rowClicked:(id)sender
{
    int row = [table clickedRow];
    (void)sender;
    if (row < 0 || row >= (int)[errors count]) return;
    {
        id item = [errors objectAtIndex:row];
        if ([item isKindOfClass:[NSDictionary class]]) {
            NSNumber *line = [item objectForKey:@"line"];
            if (line && target && jumpAction &&
                [target respondsToSelector:jumpAction]) {
                [table selectRow:row byExtendingSelection:NO];
                [target performSelector:jumpAction withObject:line];
            }
        }
    }
}

@end
