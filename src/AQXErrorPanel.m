/*
 * AQXErrorPanel.m -- docked TeX error list view with click-to-jump.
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

@implementation AQXErrorPanel

- (id)initWithTarget:(id)t jumpAction:(SEL)action
{
    self = [super initWithFrame:NSMakeRect(0, 0, 600, 132)];
    if (!self) return nil;
    target = t;
    jumpAction = action;
    errors = [[NSArray alloc] init];
    [self setAutoresizingMask:(NSViewWidthSizable | NSViewMaxYMargin)];

    scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(1, 1, 598, 110)];
    [scroll setHasVerticalScroller:YES];
    [scroll setHasHorizontalScroller:NO];
    [scroll setBorderType:NSNoBorder];
    [scroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:[NSColor whiteColor]];

    table = [[AQXErrorTable alloc] initWithFrame:NSMakeRect(0, 0, 598, 110)];
    {
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"error"];
        NSTextFieldCell *cell = [[NSTextFieldCell alloc] initTextCell:@""];
        [cell setEditable:NO];
        [col setDataCell:cell];
        [cell release];
        [col setWidth:580.0f];
        [col setMinWidth:160.0f];
        [table addTableColumn:col];
        [col release];
    }
    [table setHeaderView:nil];
    [table setDataSource:self];
    [table setTarget:self];
    [table setAction:@selector(rowClicked:)];
    [table setDoubleAction:@selector(rowClicked:)];
    [table setRowHeight:17.0f];
    [table setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [table setAllowsEmptySelection:YES];
    [scroll setDocumentView:table];
    [self addSubview:scroll];
    return self;
}

- (void)dealloc
{
    if (table) [table setDataSource:nil];
    [table release];
    [scroll release];
    [errors release];
    [super dealloc];
}

- (void)setFrame:(NSRect)frameRect
{
    [super setFrame:frameRect];
    if (scroll) {
        float w = frameRect.size.width > 2.0f ? frameRect.size.width - 2.0f : 0.0f;
        float h = frameRect.size.height > 22.0f ? frameRect.size.height - 22.0f : 0.0f;
        [scroll setFrame:NSMakeRect(1, 1, w, h)];
        [table setFrame:NSMakeRect(0, 0, w, h)];
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    NSRect titleBar = NSMakeRect(0, b.size.height - 20.0f, b.size.width, 20.0f);
    NSDictionary *attrs;
    NSString *title;
    (void)dirty;

    [[NSColor colorWithCalibratedRed:0.90f green:0.90f blue:0.87f alpha:1.0f]
        set];
    NSRectFill(titleBar);
    [[NSColor colorWithCalibratedWhite:0.55f alpha:1.0f] set];
    NSRectFill(NSMakeRect(0, b.size.height - 1.0f, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.70f alpha:1.0f] set];
    NSRectFill(NSMakeRect(0, 0, b.size.width, 1.0f));

    if ([errors count] > 0)
        title = [NSString stringWithFormat:@"TeX Errors (%d)",
                                          (int)[errors count]];
    else
        title = @"TeX Errors";
    attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSFont systemFontOfSize:11.0f], NSFontAttributeName,
        [NSColor colorWithCalibratedWhite:0.15f alpha:1.0f],
        NSForegroundColorAttributeName, nil];
    [title drawAtPoint:NSMakePoint(8.0f, b.size.height - 16.0f)
        withAttributes:attrs];
}

- (void)setErrors:(NSArray *)newErrors
{
    [errors release];
    errors = newErrors ? [newErrors copy] : [[NSArray alloc] init];
    [table reloadData];
    [self setNeedsDisplay:YES];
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
