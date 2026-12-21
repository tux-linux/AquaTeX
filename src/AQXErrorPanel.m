/*
 * AQXErrorPanel.m -- docked TeX error list and build log view using a
 * native NSTabView (Aqua tabs) with click-to-jump on errors.
 */
#import "AQXErrorPanel.h"

@interface AQXErrorTable : NSTableView
@end

@implementation AQXErrorTable
- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent
{
    (void)theEvent;
    return YES;
}
@end

@interface AQXTabPageView : NSView
@end

@implementation AQXTabPageView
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

@interface NSTabView (AQXPumaTabs)
- (void)_layoutTabs;
@end

/* Puma's native NSTabView centres its tab row unless the tab rects are
   nudged after the private layout pass (same trick as AquaTerm). */
@interface AQXTabView : NSTabView
@end
@implementation AQXTabView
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
@end

@interface AQXErrorPanel (Private)
- (void)layoutContents;
- (void)layoutLog;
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
    [errorsPage addSubview:scroll];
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
    [logPage addSubview:logScroll];
    item = [[NSTabViewItem alloc] initWithIdentifier:@"log"];
    [item setLabel:@"Build Log"];
    [item setView:logPage];
    [tabView addTabViewItem:item];
    [item release];
    [logPage release];

    [tabView selectTabViewItemAtIndex:0];
    return self;
}

- (void)dealloc
{
    if (table) [table setDataSource:nil];
    [tabView setDelegate:nil];
    [table release];
    [scroll release];
    [logView release];
    [logScroll release];
    [tabView release];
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
        [tabView setFrame:NSMakeRect(0.0f, 0.0f, b.size.width,
                                     b.size.height > 2.0f ?
                                     b.size.height - 2.0f : b.size.height)];
    }
    if (scroll && table) {
        ccs = [[scroll contentView] bounds].size;
        if (ccs.width < 1.0f) ccs.width = 1.0f;
        if (ccs.height < 1.0f) ccs.height = 1.0f;
        [table setFrame:NSMakeRect(0.0f, 0.0f, ccs.width, ccs.height)];
    }
    [self layoutLog];
}

- (void)layoutLog
{
    NSSize cs;
    float lw, minH, need;
    NSTextContainer *tc;
    NSLayoutManager *lm;
    NSRect used;
    if (!logScroll || !logView) return;
    cs = [logScroll contentSize];
    lw = cs.width > 16.0f ? cs.width : 1.0f;
    minH = cs.height > 1.0f ? cs.height : 1.0f;
    [logView setFrameSize:NSMakeSize(lw, minH)];
    tc = [logView textContainer];
    [tc setContainerSize:NSMakeSize(lw > 8.0f ? lw - 8.0f : 1.0f, 1000000.0f)];
    lm = [logView layoutManager];
    [lm glyphRangeForTextContainer:tc];
    used = [lm usedRectForTextContainer:tc];
    need = used.size.height + 8.0f;
    if (need < minH) need = minH;
    [logView setFrameSize:NSMakeSize(lw, need)];
}

- (void)setFrame:(NSRect)frameRect
{
    [super setFrame:frameRect];
    [self layoutContents];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    (void)dirty;
    [[NSColor windowBackgroundColor] set];
    NSRectFill(b);
    if (b.size.height >= 2.0f) {
        [[NSColor colorWithCalibratedWhite:0.86f alpha:1.0f] set];
        NSRectFill(NSMakeRect(0.0f, b.size.height - 2.0f, b.size.width, 1.0f));
        [[NSColor colorWithCalibratedWhite:0.52f alpha:1.0f] set];
        NSRectFill(NSMakeRect(0.0f, b.size.height - 1.0f, b.size.width, 1.0f));
    }
}

- (void)setErrors:(NSArray *)newErrors
{
    NSTabViewItem *item;
    [errors release];
    errors = newErrors ? [newErrors copy] : [[NSArray alloc] init];
    [table reloadData];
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
    if (newMode != 0 && newMode != 1) newMode = 0;
    mode = newMode;
    [tabView selectTabViewItemAtIndex:mode];
    [self layoutContents];
    if (mode == 1) {
        [logView scrollRectToVisible:NSMakeRect(0.0f, 0.0f, 1.0f, 1.0f)];
        [logScroll reflectScrolledClipView:[logScroll contentView]];
    }
}

- (void)tabView:(NSTabView *)tv
    didSelectTabViewItem:(NSTabViewItem *)item
{
    int idx = (int)[tv indexOfTabViewItem:item];
    mode = (idx == 1) ? 1 : 0;
    [self layoutContents];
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
