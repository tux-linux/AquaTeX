/*
 * AQXLineNumberRuler.m -- draws logical line numbers aligned with the text
 * view's layout manager, highlighting the current line.
 */
#import "AQXLineNumberRuler.h"

@implementation AQXLineNumberRulerView

- (id)initWithTextView:(NSTextView *)tv scrollView:(NSScrollView *)sv
{
    self = [super initWithScrollView:sv orientation:NSVerticalRuler];
    if (!self) return nil;
    textView = tv;
    numberFont = [[NSFont systemFontOfSize:9.0f] retain];
    if (!numberFont) numberFont = [[NSFont userFontOfSize:9.0f] retain];
    normalAttrs = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSColor colorWithCalibratedWhite:0.42f alpha:1.0f],
        NSForegroundColorAttributeName, numberFont, NSFontAttributeName, nil];
    currentAttrs = [[NSDictionary alloc] initWithObjectsAndKeys:
        [NSColor colorWithCalibratedRed:0.10f green:0.25f blue:0.58f alpha:1.0f],
        NSForegroundColorAttributeName, numberFont, NSFontAttributeName, nil];
    [self setClientView:tv];
    [self setRuleThickness:36.0f];
    currentLine = 1;
    return self;
}

- (void)dealloc
{
    [normalAttrs release];
    [currentAttrs release];
    [numberFont release];
    [super dealloc];
}

- (void)setCurrentLine:(int)line
{
    currentLine = line;
}

- (int)currentLine
{
    return currentLine;
}

- (BOOL)isFlipped
{
    return YES;
}

- (void)drawHashMarksAndLabelsInRect:(NSRect)rect
{
    NSRect bounds = [self bounds];
    NSRect visible;
    NSLayoutManager *lm;
    NSTextContainer *tc;
    NSPoint origin;
    NSRange glyphRange, lineGlyphs;
    unsigned int glyphIndex, numGlyphs, firstChar;
    NSString *str;
    int number = 1;
    int i;
    BOOL startOfLine;
    (void)rect;

    [[NSColor colorWithCalibratedWhite:0.93f alpha:1.0f] set];
    NSRectFill(bounds);
    /* separator line at right edge */
    [[NSColor colorWithCalibratedWhite:0.78f alpha:1.0f] set];
    NSRectFill(NSMakeRect(bounds.size.width - 1.0f, 0, 1.0f, bounds.size.height));

    if (!textView) return;
    str = [textView string];
    if (!str) return;
    lm = [textView layoutManager];
    tc = [textView textContainer];
    numGlyphs = [lm numberOfGlyphs];
    if (numGlyphs == 0) {
        NSPoint p = [self convertPoint:NSMakePoint(0, 0) fromView:textView];
        NSString *s = @"1";
        NSSize sz = [s sizeWithAttributes:currentAttrs];
        [s drawAtPoint:NSMakePoint(bounds.size.width - sz.width - 6.0f,
                                   p.y + 2.0f)
        withAttributes:currentAttrs];
        return;
    }
    visible = [textView visibleRect];
    glyphRange = [lm glyphRangeForBoundingRect:visible inTextContainer:tc];
    if (glyphRange.length == 0) glyphRange.length = 1;
    glyphIndex = glyphRange.location;
    if (glyphIndex >= numGlyphs) glyphIndex = numGlyphs - 1;
    firstChar = [lm characterIndexForGlyphAtIndex:glyphIndex];
    for (i = 0; i < (int)firstChar && i < (int)[str length]; i++)
        if ([str characterAtIndex:i] == '\n') number++;
    origin = [textView textContainerOrigin];
    {
        unsigned int startChar = [lm characterIndexForGlyphAtIndex:glyphIndex];
        startOfLine = (startChar == 0 ||
                       [str characterAtIndex:startChar - 1] == (unichar)'\n');
    }

    while (glyphIndex < numGlyphs) {
        NSRect lineRect = [lm lineFragmentRectForGlyphAtIndex:glyphIndex
                                              effectiveRange:&lineGlyphs];
        NSRange charRange;
        NSPoint p;
        unsigned int c;
        BOOL hasNewline = NO;
        if (lineGlyphs.length == 0) break;
        charRange = [lm characterRangeForGlyphRange:lineGlyphs
                                    actualGlyphRange:NULL];
        for (c = charRange.location;
             c < charRange.location + charRange.length && c < [str length];
             c++)
            if ([str characterAtIndex:c] == '\n') { hasNewline = YES; break; }

        p = [self convertPoint:NSMakePoint(0, lineRect.origin.y + origin.y)
                       fromView:textView];
        if (startOfLine && p.y + lineRect.size.height >= -20.0f &&
            p.y <= bounds.size.height + 20.0f) {
            NSString *s = [NSString stringWithFormat:@"%d", number];
            NSDictionary *attrs = (number == currentLine) ? currentAttrs :
                                                               normalAttrs;
            NSSize sz = [s sizeWithAttributes:attrs];
            [s drawAtPoint:NSMakePoint(bounds.size.width - sz.width - 7.0f,
                                       p.y + 1.0f)
            withAttributes:attrs];
        }
        if (hasNewline) {
            number++;
            startOfLine = YES;
        } else {
            startOfLine = NO;
        }
        glyphIndex = NSMaxRange(lineGlyphs);
        if (p.y > bounds.size.height + 40.0f) break;
    }
}

@end
