/*
 * AQXEditorTextView.m -- LaTeX editing behaviour on top of NSTextView:
 *   - undoable programmatic edits
 *   - bracket pairing for { }, ( ) and [ ]
 *   - \begin{env} ... \end{env} auto-closing and body indentation
 *   - auto-indent on Return and auto-tab on Tab
 *   - snippet insertion with Tab stops
 */
#import "AQXEditorTextView.h"
#include <stdlib.h>

@interface AQXEditorTextView (Private)
- (void)applyEditorParagraphStyle;
- (void)applyReplacementRange:(NSRange)range
                   withString:(NSString *)string
                    selection:(NSRange)newSelection
                 registerUndo:(BOOL)registerUndo;
- (void)undoReplaceRange:(NSValue *)rangeValue
              withString:(NSString *)oldString
               selection:(NSValue *)selectionValue;
- (void)adjustStopsForRange:(NSRange)range delta:(int)delta;
- (BOOL)tryCloseEnvironmentWithBrace;
- (BOOL)isCommandDelimiterContextAtLocation:(unsigned int)loc;
- (BOOL)lineIsOnlyEnvironmentStart:(NSString *)line
                              upto:(unsigned int)caretOffset
                        envLength:(unsigned int *)envLen;
@end

@implementation AQXEditorTextView

- (void)dealloc
{
    [snippetStops release];
    [editorPara release];
    [editorFont release];
    [currentLineBg release];
    [super dealloc];
}

- (void)setEditorFont:(NSFont *)font
{
    if (editorFont != font) {
        [editorFont release];
        editorFont = [font retain];
    }
    [super setFont:font];
    [self applyEditorParagraphStyle];
}

- (int)indentWidth
{
    return indentWidth > 0 ? indentWidth : 4;
}

- (void)setIndentWidth:(int)width
{
    if (width < 1) width = 1;
    if (width > 16) width = 16;
    indentWidth = width;
}

- (float)aqxCharWidth
{
    NSFont *font = editorFont ? editorFont : [self font];
    NSDictionary *attrs;
    float cw = 6.6f;
    if (font) {
        attrs = [NSDictionary dictionaryWithObject:font
                                            forKey:NSFontAttributeName];
        cw = [@"00000000" sizeWithAttributes:attrs].width / 8.0f;
        if (cw < 1.0f) cw = 6.6f;
    }
    return cw;
}

- (void)applyWrappingIndentsInRange:(NSRange)range
{
    NSTextStorage *ts = [self textStorage];
    NSString *str;
    unsigned int textLen, p, end;
    float cw;
    int iw;
    if (!ts || !editorPara || !wrapEnabled) return;
    str = [ts string];
    textLen = [str length];
    if (textLen == 0) return;
    if (range.location > textLen) range.location = textLen;
    end = range.location + range.length;
    if (end > textLen) end = textLen;
    /* Expand to paragraph boundaries. */
    while (range.location > 0 && [str characterAtIndex:range.location - 1] != '\n')
        range.location--;
    while (end < textLen && [str characterAtIndex:end] != '\n') end++;
    if (end < textLen) end++;
    if (end <= range.location) return;
    cw = [self aqxCharWidth];
    iw = [self indentWidth];
    [ts beginEditing];
    p = range.location;
    while (p < end) {
        unsigned int lineStart = p;
        unsigned int q = p;
        unsigned int indentCols = 0;
        NSMutableParagraphStyle *ps;
        float head;
        while (q < end && [str characterAtIndex:q] != '\n') q++;
        while (p < q) {
            unichar c = [str characterAtIndex:p];
            if (c == ' ') indentCols++;
            else if (c == '\t') indentCols = (indentCols / iw + 1) * iw;
            else break;
            p++;
        }
        head = (float)indentCols * cw;
        /* Deeply indented LaTeX lines otherwise leave only a character or
           two per wrapped row when the editor is narrowed.  Continuation
           rows keep a modest indent instead of the full 24+ source columns. */
        if (head > 6.0f * cw) head = 6.0f * cw;
        {
            NSParagraphStyle *cur = nil;
            if (lineStart < [ts length])
                cur = (NSParagraphStyle *)[ts attribute:
                        NSParagraphStyleAttributeName
                        atIndex:lineStart effectiveRange:NULL];
            if (cur && [cur headIndent] == head &&
                [cur firstLineHeadIndent] == 0.0f &&
                [cur lineSpacing] == editorLineSpacing) {
                /* style already correct; avoid invalidating layout */
            } else {
                unsigned int lineEnd = q;
                if (lineEnd < textLen) lineEnd++; /* include newline */
                if (lineEnd > end) lineEnd = end;
                ps = [[editorPara mutableCopy] autorelease];
                [ps setHeadIndent:head];
                [ps setFirstLineHeadIndent:0.0f];
                [ps setLineSpacing:editorLineSpacing];
                [ts addAttribute:NSParagraphStyleAttributeName value:ps
                            range:NSMakeRange(lineStart, lineEnd - lineStart)];
            }
        }
        p = (q < end) ? q + 1 : end;
    }
    [ts endEditing];
}

- (void)applyEditorParagraphStyle
{
    NSTextStorage *ts = [self textStorage];
    NSMutableDictionary *ta;
    NSFont *font = editorFont ? editorFont : [self font];
    unsigned int len;
    if (!editorPara) return;
    len = ts ? [ts length] : 0;
    if (len > 0) {
        [ts beginEditing];
        [ts addAttribute:NSParagraphStyleAttributeName value:editorPara
                    range:NSMakeRange(0, len)];
        if (font)
            [ts addAttribute:NSFontAttributeName value:font
                        range:NSMakeRange(0, len)];
        [ts endEditing];
        [self applyWrappingIndentsInRange:NSMakeRange(0, len)];
    }
    ta = [NSMutableDictionary dictionary];
    if ([self typingAttributes])
        [ta addEntriesFromDictionary:[self typingAttributes]];
    if (font)
        [ta setObject:font forKey:NSFontAttributeName];
    [ta setObject:editorPara forKey:NSParagraphStyleAttributeName];
    [self setTypingAttributes:ta];
}

- (void)setEditorLineSpacing:(float)spacing
{
    if (spacing < 0.0f) spacing = 0.0f;
    if (spacing > 24.0f) spacing = 24.0f;
    editorLineSpacing = spacing;
}

- (void)setEditorWrapsLines:(BOOL)wrap font:(NSFont *)font
{
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    NSMutableArray *tabs = [NSMutableArray arrayWithCapacity:512];
    NSDictionary *attrs;
    float cw = 6.6f;
    float tabWidth;
    int i;
    int iw = [self indentWidth];

    wrapEnabled = wrap;
    if (editorFont) font = editorFont;
    if (font) {
        attrs = [NSDictionary dictionaryWithObject:font
                                            forKey:NSFontAttributeName];
        cw = [@"00000000" sizeWithAttributes:attrs].width / 8.0f;
        if (cw < 1.0f) cw = 6.6f;
    }
    tabWidth = cw * (float)iw;
    for (i = 1; i <= 512; i++) {
        NSTextTab *tab = [[NSTextTab alloc]
            initWithType:NSLeftTabStopType location:tabWidth * (float)i];
        [tabs addObject:tab];
        [tab release];
    }
    [style setTabStops:tabs];
    [style setLineBreakMode:(wrap ? NSLineBreakByCharWrapping :
                                    NSLineBreakByClipping)];
    [style setLineSpacing:editorLineSpacing];
    [editorPara release];
    editorPara = [style copy];
    [style release];
    [self applyEditorParagraphStyle];
}

- (void)setString:(NSString *)string
{
    [super setString:string];
    lineCacheValid = NO;
    [self applyEditorParagraphStyle];
}

- (void)didChangeText
{
    /* Avoid NSTextView's per-keystroke spelling cleanup and full auto-scroll
       layout pass; the controller coalesces syntax highlighting and scrolling
       after a short typing pause.  Still notify delegates of the edit. */
    [[NSNotificationCenter defaultCenter]
        postNotificationName:NSTextDidChangeNotification
                      object:self];
}

- (void)clearSnippetStops
{
    [snippetStops release];
    snippetStops = nil;
}

- (void)setSnippetStops:(NSArray *)absoluteLocations
{
    NSArray *sorted;
    [snippetStops release];
    if (absoluteLocations && [absoluteLocations count] > 0) {
        sorted = [absoluteLocations sortedArrayUsingSelector:@selector(compare:)];
        snippetStops = [sorted mutableCopy];
    } else {
        snippetStops = nil;
    }
}

- (void)adjustStopsForRange:(NSRange)range delta:(int)delta
{
    unsigned int i, n;
    NSMutableArray *next;
    if (!snippetStops || [snippetStops count] == 0) return;
    n = [snippetStops count];
    next = [[NSMutableArray alloc] initWithCapacity:n];
    for (i = 0; i < n; i++) {
        NSNumber *num = [snippetStops objectAtIndex:i];
        long loc = [num longValue];
        long rend = (long)range.location + (long)range.length;
        if (loc >= rend) {
            loc += delta;
            [next addObject:[NSNumber numberWithLong:loc]];
        } else if (loc > (long)range.location) {
            /* stop inside replaced span: clamp to the new span end */
            long nl = (long)range.location + (long)range.length + (long)delta;
            if (nl < 0) nl = 0;
            [next addObject:[NSNumber numberWithLong:nl]];
        } else {
            [next addObject:num];
        }
    }
    [snippetStops release];
    snippetStops = next;
}

- (void)applyReplacementRange:(NSRange)range
                   withString:(NSString *)string
                    selection:(NSRange)newSelection
                 registerUndo:(BOOL)registerUndo
{
    NSTextStorage *storage = [self textStorage];
    unsigned int oldLen = [storage length];
    int delta;

    if (!string) string = @"";
    if (range.location > oldLen) range.location = oldLen;
    if (range.location + range.length > oldLen)
        range.length = oldLen - range.location;

    if (registerUndo) {
        NSUndoManager *um = [self undoManager];
        if (um) {
            NSRange oldSel = [self selectedRange];
            NSString *oldString = [[storage string] substringWithRange:range];
            [[um prepareWithInvocationTarget:self]
                undoReplaceRange:[NSValue valueWithRange:range]
                      withString:oldString
                       selection:[NSValue valueWithRange:oldSel]];
            [um setActionName:@"Edit"];
        }
    }

    if (lineCacheValid && range.location < lineCacheLocation)
        lineCacheValid = NO;
    if ([self shouldChangeTextInRange:range replacementString:string]) {
        [storage replaceCharactersInRange:range withString:string];
        if (editorPara && [string length] > 0 &&
            range.location + [string length] <= [storage length]) {
            [storage addAttribute:NSParagraphStyleAttributeName value:editorPara
                            range:NSMakeRange(range.location, [string length])];
            if (editorFont)
                [storage addAttribute:NSFontAttributeName value:editorFont
                                range:NSMakeRange(range.location, [string length])];
        }
        [self setSelectedRange:newSelection];
        delta = (int)[storage length] - (int)oldLen;
        [self adjustStopsForRange:range delta:delta];
        if (wrapEnabled && editorPara)
            [self applyWrappingIndentsInRange:NSMakeRange(range.location,
                                                          [string length])];
        [self didChangeText];
    }
}

- (void)undoReplaceRange:(NSValue *)rangeValue
              withString:(NSString *)oldString
               selection:(NSValue *)selectionValue
{
    NSRange r = [rangeValue rangeValue];
    NSRange sel = [selectionValue rangeValue];
    [self applyReplacementRange:r withString:oldString selection:sel
                   registerUndo:YES];
}

- (void)replaceRange:(NSRange)range
          withString:(NSString *)string
           selection:(NSRange)newSelection
{
    [self applyReplacementRange:range withString:string selection:newSelection
                   registerUndo:YES];
}

- (void)insertSnippet:(NSString *)template replacingRange:(NSRange)range
{
    unsigned int i, len = [template length];
    NSMutableString *plain = [NSMutableString string];
    NSMutableArray *stops = [NSMutableArray array];
    BOOL haveFirst = NO;
    unsigned int firstMark = 0;

    for (i = 0; i < len; i++) {
        unichar c = [template characterAtIndex:i];
        if (c == 0x0001 || c == 0x0002) {
            unsigned int pos = range.location + [plain length];
            if (c == 0x0001 && !haveFirst) {
                haveFirst = YES;
                firstMark = pos;
            } else {
                [stops addObject:[NSNumber numberWithUnsignedInt:(unsigned)pos]];
            }
        } else {
            unichar ch = c;
            [plain appendString:[NSString stringWithCharacters:&ch length:1]];
        }
    }

    {
        unsigned int endPos = range.location + [plain length];
        unsigned int caretPos = haveFirst ? firstMark : endPos;
        if (caretPos > endPos) caretPos = endPos;
        /* A final Tab stop after the snippet lets Tab leave \section{...}
           instead of indenting inside the braces. */
        if (haveFirst &&
            ([stops count] == 0 ||
             (unsigned int)[[stops lastObject] longValue] != endPos))
            [stops addObject:[NSNumber numberWithUnsignedInt:endPos]];
        [self clearSnippetStops];
        [self applyReplacementRange:range withString:plain
                          selection:NSMakeRange(caretPos, 0)
                       registerUndo:YES];
        [self setSnippetStops:stops];
    }
}

- (BOOL)jumpToNextSnippetStop
{
    unsigned int len;
    NSNumber *num;
    long loc;
    if (!snippetStops || [snippetStops count] == 0) return NO;
    num = [snippetStops objectAtIndex:0];
    loc = [num longValue];
    len = [[self string] length];
    if (loc < 0) loc = 0;
    if ((unsigned int)loc > len) loc = (long)len;
    [snippetStops removeObjectAtIndex:0];
    [self setSelectedRange:NSMakeRange((unsigned int)loc, 0)];
    [self scrollRangeToVisible:NSMakeRange((unsigned int)loc, 0)];
    return YES;
}

/* ------------------------------- newline -------------------------------- */

- (void)insertNewline:(id)sender
{
    NSString *str = [self string];
    unsigned int len = [str length];
    NSRange sel = [self selectedRange];
    unsigned int lineStart = sel.location, lineEnd = sel.location;
    unsigned int indentEnd, k;
    NSMutableString *indent;
    NSString *linePrefix;
    BOOL inEnd, inBegin;

    (void)sender;
    [self clearSnippetStops];
    while (lineStart > 0 && [str characterAtIndex:lineStart - 1] != '\n')
        lineStart--;
    while (lineEnd < len && [str characterAtIndex:lineEnd] != '\n')
        lineEnd++;

    indentEnd = lineStart;
    while (indentEnd < len) {
        unichar c = [str characterAtIndex:indentEnd];
        if (c != ' ' && c != '\t') break;
        indentEnd++;
    }
    indent = [NSMutableString stringWithString:
                 [str substringWithRange:NSMakeRange(lineStart,
                                                      indentEnd - lineStart)]];

    linePrefix = [str substringWithRange:NSMakeRange(indentEnd,
                                                      lineEnd - indentEnd)];
    inEnd = [linePrefix hasPrefix:@"\\end{"];
    inBegin = [linePrefix hasPrefix:@"\\begin{"];

    if (inEnd) {
        /* outdent one level */
        int iw = [self indentWidth];
        unsigned int ilen = [indent length];
        if (ilen > 0 && [indent characterAtIndex:ilen - 1] == '\t') {
            [indent deleteCharactersInRange:NSMakeRange(ilen - 1, 1)];
        } else {
            int remove = 0;
            while (remove < iw && (ilen - (unsigned)remove) > 0 &&
                   [indent characterAtIndex:ilen - (unsigned)remove - 1] == ' ')
                remove++;
            if (remove > 0)
                [indent deleteCharactersInRange:NSMakeRange(ilen - (unsigned)remove,
                                                            (unsigned)remove)];
        }
    } else if (inBegin && sel.location >= indentEnd) {
        /* only indent further if the caret is after the \begin{...} token */
        BOOL afterBrace = NO;
        int iw = [self indentWidth];
        int j;
        for (k = indentEnd; k < sel.location && k < lineEnd; k++) {
            if ([str characterAtIndex:k] == '}') { afterBrace = YES; break; }
        }
        if (afterBrace) {
            for (j = 0; j < iw; j++) [indent appendString:@" "];
        }
    }

    {
        NSString *insert = [NSString stringWithFormat:@"\n%@", indent];
        unsigned int caret = sel.location + [insert length];
        [self applyReplacementRange:sel withString:insert
                          selection:NSMakeRange(caret, 0)
                       registerUndo:YES];
        [self scrollRangeToVisible:NSMakeRange(caret, 0)];
    }
}

/* ---------------------------------- tab --------------------------------- */

- (void)indentSelectedLines
{
    NSString *str = [self string];
    NSRange sel = [self selectedRange];
    unsigned int len = [str length];
    unsigned int start = sel.location, end = sel.location + sel.length;
    unsigned int p, q, i;
    NSMutableString *out;
    int lines = 0;

    if (end > len) end = len;
    if (sel.length > 0 && end > 0 && [str characterAtIndex:end - 1] == '\n')
        end--;
    while (start > 0 && [str characterAtIndex:start - 1] != '\n') start--;
    while (end < len && [str characterAtIndex:end] != '\n') end++;

    out = [NSMutableString string];
    {
        int iw = [self indentWidth];
        NSMutableString *pad = [NSMutableString string];
        int pi;
        for (pi = 0; pi < iw; pi++) [pad appendString:@" "];
        for (p = start; p <= end; ) {
            [out appendString:pad];
            lines++;
            q = p;
            while (q < end && [str characterAtIndex:q] != '\n') q++;
            if (q < end) {
                [out appendString:[str substringWithRange:NSMakeRange(p, q - p)]];
                [out appendString:@"\n"];
                p = q + 1;
                if (p > end) break;
            } else {
                [out appendString:[str substringWithRange:NSMakeRange(p, q - p)]];
                break;
            }
        }
    }
    (void)i;
    {
        NSRange r = NSMakeRange(start, end - start);
        NSRange ns;
        int iw = [self indentWidth];
        if (sel.length == 0) {
            ns = NSMakeRange(sel.location + (unsigned)iw, 0);
        } else {
            ns = NSMakeRange(sel.location + (unsigned)iw,
                             sel.length + (unsigned int)(iw * lines));
        }
        [self clearSnippetStops];
        [self applyReplacementRange:r withString:out selection:ns
                       registerUndo:YES];
    }
}

- (void)outdentSelectedLines
{
    NSString *str = [self string];
    NSRange sel = [self selectedRange];
    unsigned int len = [str length];
    unsigned int start = sel.location, end = sel.location + sel.length;
    unsigned int p, q;
    NSMutableString *out;
    unsigned int removed = 0, removedFirst = 0;

    if (end > len) end = len;
    if (sel.length > 0 && end > 0 && [str characterAtIndex:end - 1] == '\n')
        end--;
    while (start > 0 && [str characterAtIndex:start - 1] != '\n') start--;
    while (end < len && [str characterAtIndex:end] != '\n') end++;

    out = [NSMutableString string];
    for (p = start; p <= end; ) {
        unsigned int cut = 0;
        int iw = [self indentWidth];
        if (p < end && [str characterAtIndex:p] == ' ') {
            while (cut < (unsigned)iw && (p + cut) < end &&
                   [str characterAtIndex:p + cut] == ' ')
                cut++;
        } else if (p < end && [str characterAtIndex:p] == '\t') {
            cut = 1;
        }
        if (p == start) removedFirst = cut;
        removed += cut;
        p += cut;
        q = p;
        while (q < end && [str characterAtIndex:q] != '\n') q++;
        if (q < end) {
            [out appendString:[str substringWithRange:NSMakeRange(p, q - p)]];
            [out appendString:@"\n"];
            p = q + 1;
            if (p > end) break;
        } else {
            [out appendString:[str substringWithRange:NSMakeRange(p, q - p)]];
            break;
        }
    }
    {
        NSRange r = NSMakeRange(start, end - start);
        NSRange ns;
        if (sel.length == 0) {
            if (sel.location >= start + removedFirst)
                ns = NSMakeRange(sel.location - removedFirst, 0);
            else
                ns = NSMakeRange(start, 0);
        } else {
            unsigned int nloc = sel.location >= start + removedFirst ?
                sel.location - removedFirst : start;
            unsigned int nlen = sel.length > (removed - removedFirst) ?
                sel.length - (removed - removedFirst) : 0;
            ns = NSMakeRange(nloc, nlen);
        }
        [self clearSnippetStops];
        [self applyReplacementRange:r withString:out selection:ns
                       registerUndo:YES];
    }
}

- (void)insertTab:(id)sender
{
    NSRange sel;
    (void)sender;
    if ([self jumpToNextSnippetStop]) return;
    sel = [self selectedRange];
    if (sel.length > 0) {
        [self indentSelectedLines];
        return;
    }
    {
        NSString *str = [self string];
        unsigned int loc = sel.location, lineStart = loc;
        unsigned int col, n, i;
        NSMutableString *spaces = [NSMutableString string];
        while (lineStart > 0 && [str characterAtIndex:lineStart - 1] != '\n')
            lineStart--;
        col = loc - lineStart;
        {
            int iw = [self indentWidth];
            n = (unsigned)iw - (col % (unsigned)iw);
        }
        for (i = 0; i < n; i++) [spaces appendString:@" "];
        [self clearSnippetStops];
        [self applyReplacementRange:NSMakeRange(loc, 0) withString:spaces
                          selection:NSMakeRange(loc + n, 0)
                       registerUndo:YES];
    }
}

- (void)insertBacktab:(id)sender
{
    (void)sender;
    [self clearSnippetStops];
    [self outdentSelectedLines];
}

/* --------------------------- braces and environments -------------------- */

/* If text from the start of the current line up to `caret` (plus a typed
   closing brace) is exactly whitespace + \begin{env}, store env length and
   return YES. */
- (BOOL)lineIsOnlyEnvironmentStart:(NSString *)str
                              upto:(unsigned int)caret
                          envLength:(unsigned int *)envLen
{
    unsigned int lineStart = caret, i;
    NSString *line;
    if (caret == 0) return NO;
    while (lineStart > 0 && [str characterAtIndex:lineStart - 1] != '\n')
        lineStart--;
    line = [str substringWithRange:NSMakeRange(lineStart, caret - lineStart)];
    i = 0;
    while (i < [line length]) {
        unichar c = [line characterAtIndex:i];
        if (c != ' ' && c != '\t') break;
        i++;
    }
    if (i + 7 >= [line length]) return NO;
    if (![[line substringFromIndex:i] hasPrefix:@"\\begin{"]) return NO;
    {
        unsigned int nameStart = i + 7;
        unsigned int j = nameStart;
        while (j < [line length]) {
            unichar c = [line characterAtIndex:j];
            if (c == '}') break;
            if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                  (c >= '0' && c <= '9') || c == '*' || c == '@' ||
                  c == '_' || c == '-'))
                return NO;
            j++;
        }
        if (j != [line length] || j == nameStart) return NO;
        if (envLen) *envLen = j - nameStart;
        return YES;
    }
}

- (BOOL)tryCloseEnvironmentWithBrace
{
    NSRange sel = [self selectedRange];
    NSString *str = [self string];
    unsigned int len = [str length], lineEnd, envLen = 0, i, lineStart;
    NSString *env;
    NSMutableString *indent;
    NSMutableString *insert;
    unsigned int caret;
    BOOL replacedBrace;

    if (sel.length != 0) return NO;
    if (![self lineIsOnlyEnvironmentStart:str upto:sel.location
                                envLength:&envLen])
        return NO;
    /* An auto-inserted closing brace may sit just after the caret; typing
       the closing brace of \begin{env} consumes that brace and expands the
       environment.  Require the rest of the line after it to be blank. */
    lineEnd = sel.location;
    replacedBrace = NO;
    if (lineEnd < len && [str characterAtIndex:lineEnd] == '}') {
        replacedBrace = YES;
        lineEnd++;
    }
    while (lineEnd < len && [str characterAtIndex:lineEnd] != '\n') {
        unichar c = [str characterAtIndex:lineEnd];
        if (c != ' ' && c != '\t' && c != '\r') return NO;
        lineEnd++;
    }
    lineStart = sel.location;
    while (lineStart > 0 && [str characterAtIndex:lineStart - 1] != '\n')
        lineStart--;
    indent = [NSMutableString string];
    for (i = lineStart; i < sel.location; i++) {
        unichar c = [str characterAtIndex:i];
        if (c != ' ' && c != '\t') break;
        [indent appendString:[str substringWithRange:NSMakeRange(i, 1)]];
    }
    env = [str substringWithRange:NSMakeRange(sel.location - envLen, envLen)];
    insert = [NSMutableString string];
    {
        int iw = [self indentWidth];
        int j;
        NSMutableString *pad = [NSMutableString string];
        for (j = 0; j < iw; j++) [pad appendString:@" "];
        [insert appendString:@"}\n"];
        [insert appendString:indent];
        [insert appendString:pad];
        [insert appendString:@"\n"];
        [insert appendString:indent];
        [insert appendString:@"\\end{"];
        [insert appendString:env];
        [insert appendString:@"}"];
        /* caret sits on the blank body line after "}\n" + indent + pad */
        caret = sel.location + 2 + [indent length] + (unsigned)iw;
    }
    [self clearSnippetStops];
    [self applyReplacementRange:NSMakeRange(sel.location,
                                            replacedBrace ? 1 : 0)
                      withString:insert
                       selection:NSMakeRange(caret, 0)
                    registerUndo:YES];
    return YES;
}

/* Return YES for delimiter left-parens/brackets that are part of a TeX
   command rather than plain paired text, e.g. \left(, \right), \big[,
   or the inline/display math escapes \( and \[.  Those must not get an
   automatic closing delimiter. */
- (BOOL)isCommandDelimiterContextAtLocation:(unsigned int)loc
{
    NSString *str = [self string];
    unsigned int len = [str length], i, end;
    NSString *cmd;
    if (loc == 0 || loc > len) return NO;
    i = loc;
    while (i > 0) {
        unichar c = [str characterAtIndex:i - 1];
        if (c == ' ' || c == '\t') i--;
        else break;
    }
    end = i;
    while (i > 0) {
        unichar c = [str characterAtIndex:i - 1];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            c == '@')
            i--;
        else break;
    }
    if (i == 0 || [str characterAtIndex:i - 1] != '\\')
        return NO;
    if (i == end) return YES; /* \( or \[ */
    cmd = [str substringWithRange:NSMakeRange(i, end - i)];
    return [cmd isEqualToString:@"left"] ||
           [cmd isEqualToString:@"right"] ||
           [cmd isEqualToString:@"middle"] ||
           [cmd isEqualToString:@"big"] ||
           [cmd isEqualToString:@"Big"] ||
           [cmd isEqualToString:@"bigg"] ||
           [cmd isEqualToString:@"Bigg"] ||
           [cmd isEqualToString:@"bigl"] ||
           [cmd isEqualToString:@"bigr"] ||
           [cmd isEqualToString:@"Bigl"] ||
           [cmd isEqualToString:@"Bigr"] ||
           [cmd isEqualToString:@"biggl"] ||
           [cmd isEqualToString:@"biggr"] ||
           [cmd isEqualToString:@"Biggl"] ||
           [cmd isEqualToString:@"Biggr"] ||
           [cmd isEqualToString:@"bigm"] ||
           [cmd isEqualToString:@"Bigm"] ||
           [cmd isEqualToString:@"biggm"] ||
           [cmd isEqualToString:@"Biggm"];
}

- (void)insertText:(id)insertString
{
    NSString *str;
    NSRange sel;
    unsigned int oldLen, newLen;

    if (![insertString isKindOfClass:[NSString class]]) {
        [super insertText:insertString];
        return;
    }
    str = (NSString *)insertString;
    if ([str length] == 1) {
        unichar c = [str characterAtIndex:0];
        sel = [self selectedRange];
        oldLen = [[self string] length];

        if (c == '{' &&
            ![self isCommandDelimiterContextAtLocation:sel.location]) {
            if (sel.length > 0) {
                NSString *selected = [[self string] substringWithRange:sel];
                NSString *wrapped = [NSString stringWithFormat:@"{%@}", selected];
                [self clearSnippetStops];
                [self applyReplacementRange:sel withString:wrapped
                                  selection:NSMakeRange(sel.location + 1,
                                                        sel.length)
                               registerUndo:YES];
            } else {
                [self insertSnippet:@"{\001}" replacingRange:sel];
            }
            return;
        }
        if ((c == '(' || c == '[') &&
            ![self isCommandDelimiterContextAtLocation:sel.location]) {
            unichar close = (c == '(') ? ')' : ']';
            if (sel.length > 0) {
                NSString *selected = [[self string] substringWithRange:sel];
                NSString *wrapped = [NSString stringWithFormat:@"%C%@%C",
                    c, selected, close];
                [self clearSnippetStops];
                [self applyReplacementRange:sel withString:wrapped
                                  selection:NSMakeRange(sel.location + 1,
                                                        sel.length)
                               registerUndo:YES];
            } else {
                unichar pair[2];
                NSString *pairStr;
                pair[0] = c;
                pair[1] = close;
                pairStr = [NSString stringWithCharacters:pair length:2];
                [self clearSnippetStops];
                [self applyReplacementRange:sel withString:pairStr
                                  selection:NSMakeRange(sel.location + 1, 0)
                               registerUndo:YES];
            }
            return;
        }
        if (c == ')' || c == ']') {
            NSString *whole = [self string];
            if (sel.length == 0 && sel.location < oldLen &&
                [whole characterAtIndex:sel.location] == c &&
                ![self isCommandDelimiterContextAtLocation:sel.location])
            {
                [self clearSnippetStops];
                [self setSelectedRange:NSMakeRange(sel.location + 1, 0)];
                return;
            }
            [super insertText:insertString];
            newLen = [[self string] length];
            [self adjustStopsForRange:sel delta:(int)newLen - (int)oldLen];
            return;
        }
        if (c == '}') {
            NSString *whole = [self string];
            if (sel.length == 0 && [self tryCloseEnvironmentWithBrace])
                return;
            if (sel.length == 0 && sel.location < oldLen &&
                [whole characterAtIndex:sel.location] == '}' &&
                ![self isCommandDelimiterContextAtLocation:sel.location])
            {
                [self clearSnippetStops];
                [self setSelectedRange:NSMakeRange(sel.location + 1, 0)];
                return;
            }
            [super insertText:insertString];
            newLen = [[self string] length];
            [self adjustStopsForRange:sel delta:(int)newLen - (int)oldLen];
            return;
        }
        /* Fast path for ordinary single-character typing: avoid
           NSTextView's per-keystroke spelling cleanup and full auto-scroll
           layout pass, which are costly on 10.1 PowerPC. */
        if (c != '\n' && c != '\r') {
            NSRange ns = NSMakeRange(sel.location + 1, 0);
            [self applyReplacementRange:sel withString:str
                              selection:ns registerUndo:YES];
            return;
        }
    }
    sel = [self selectedRange];
    oldLen = [[self string] length];
    [super insertText:insertString];
    newLen = [[self string] length];
    if (newLen != oldLen)
        [self adjustStopsForRange:sel delta:(int)newLen - (int)oldLen];
}

- (void)deleteBackward:(id)sender
{
    NSString *str = [self string];
    NSRange sel = [self selectedRange];
    if (sel.length == 0 && sel.location > 0 &&
        sel.location < [str length])
    {
        unichar before = [str characterAtIndex:sel.location - 1];
        unichar after = [str characterAtIndex:sel.location];
        if ((before == '{' && after == '}') ||
            (before == '(' && after == ')') ||
            (before == '[' && after == ']')) {
            [self clearSnippetStops];
            [self applyReplacementRange:NSMakeRange(sel.location - 1, 2)
                              withString:@""
                               selection:NSMakeRange(sel.location - 1, 0)
                            registerUndo:YES];
            return;
        }
    }
    if (sel.length > 0) {
        [self clearSnippetStops];
        [self applyReplacementRange:sel withString:@""
                          selection:NSMakeRange(sel.location, 0)
                       registerUndo:YES];
        return;
    }
    if (sel.location > 0) {
        [self clearSnippetStops];
        [self applyReplacementRange:NSMakeRange(sel.location - 1, 1)
                          withString:@""
                          selection:NSMakeRange(sel.location - 1, 0)
                       registerUndo:YES];
        return;
    }
    [super deleteBackward:sender];
}

- (void)keyDown:(NSEvent *)event
{
    id delegate = [self delegate];
    /* Accept Option+Shift+F directly; AppKit menus require Command for key
       equivalents, but the editor shortcut is Shift+Alt+F. */
    if ([event keyCode] == 3 &&
        ([event modifierFlags] & (NSShiftKeyMask | NSAlternateKeyMask)) ==
            (NSShiftKeyMask | NSAlternateKeyMask) &&
        delegate && [delegate respondsToSelector:@selector(formatDocument:)]) {
        [delegate performSelector:@selector(formatDocument:) withObject:nil];
        return;
    }
    if (delegate && [delegate respondsToSelector:
            @selector(editorTextView:handleKeyEvent:)]) {
        if ([(id<AQXEditorActionDelegate>)delegate editorTextView:self
                                                  handleKeyEvent:event])
            return;
    }
    if ([event keyCode] == 48 &&
        ([event modifierFlags] & NSShiftKeyMask) &&
        !([event modifierFlags] &
          (NSCommandKeyMask | NSAlternateKeyMask | NSControlKeyMask))) {
        /* Puma's NSTextView does not route Shift+Tab to insertBacktab:. */
        [self insertBacktab:nil];
        return;
    }
    if ([event keyCode] == 53) { /* Escape */
        [self clearSnippetStops];
    }
    [super keyDown:event];
}

- (void)mouseDown:(NSEvent *)event
{
    if (snippetStops) [self clearSnippetStops];
    [super mouseDown:event];
}

/* --------------------------- syntax highlighting ------------------------ */

static BOOL aqx_cmd_char(unichar c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '@';
}

static BOOL aqx_word_equals(const unichar *buf, unsigned int start, unsigned int len,
                            const char *lit)
{
    unsigned int i;
    for (i = 0; i < len; i++)
        if (buf[start + i] != (unichar)(unsigned char)lit[i]) return NO;
    return YES;
}

static void aqx_mark_category(unsigned char *cats, unsigned int visStart,
                              unsigned int visEnd, unsigned int start,
                              unsigned int end, unsigned char cat)
{
    unsigned int i, s, e;
    if (end <= visStart || start >= visEnd) return;
    s = start < visStart ? visStart : start;
    e = end > visEnd ? visEnd : end;
    for (i = s; i < e; i++)
        cats[i - visStart] = cat;
}

- (int)lineNumberForLocation:(unsigned int)location
{
    NSString *str = [self string];
    unsigned int len = [str length], i;
    int line = 1;
    if (location > len) location = len;
    if (lineCacheValid && lineCacheLocation > len)
        lineCacheValid = NO;
    if (lineCacheValid) {
        if (location >= lineCacheLocation) {
            line = lineCacheLine;
            for (i = lineCacheLocation; i < location; i++)
                if ([str characterAtIndex:i] == '\n') line++;
            lineCacheLocation = location;
            lineCacheLine = line;
            return line;
        } else {
            line = lineCacheLine;
            for (i = location; i < lineCacheLocation; i++)
                if ([str characterAtIndex:i] == '\n') line--;
            lineCacheLocation = location;
            lineCacheLine = line;
            return line;
        }
    }
    for (i = 0; i < location; i++)
        if ([str characterAtIndex:i] == '\n') line++;
    lineCacheValid = YES;
    lineCacheLocation = location;
    lineCacheLine = line;
    return line;
}

- (void)refreshSyntaxHighlighting
{
    NSLayoutManager *lm = [self layoutManager];
    NSTextContainer *tc = [self textContainer];
    NSString *str = [self string];
    unsigned int len, visStart, visEnd, i, pos, scanEnd, visLen;
    NSRange glyphRange, charRange;
    NSRect visible;
    unsigned char *cats;
    unichar *buf;
    int state = 0; /* 0 normal, 1 inline math, 2 display math, 3 comment */
    NSDictionary *cmdAttrs, *envAttrs, *commentAttrs, *mathAttrs, *braceAttrs;
    NSDictionary *byCat[7];

    if (!lm || !tc || !str) return;
    len = [str length];
    if (len == 0) return;

    visible = [self visibleRect];
    glyphRange = [lm glyphRangeForBoundingRect:visible inTextContainer:tc];
    if ([lm numberOfGlyphs] > 0 && glyphRange.length > 0)
        charRange = [lm characterRangeForGlyphRange:glyphRange
                                   actualGlyphRange:NULL];
    else
        charRange = NSMakeRange(0, 0);
    if (charRange.location > len) charRange.location = len;
    if (charRange.location + charRange.length > len)
        charRange.length = len - charRange.location;

    visStart = charRange.location;
    visEnd = charRange.location + charRange.length;
    if (visEnd == 0) {
        /* At least highlight the first line when empty layout hasn't run. */
        visEnd = 0;
        while (visEnd < len && [str characterAtIndex:visEnd] != '\n') visEnd++;
        if (visEnd < len) visEnd++;
    }
    while (visStart > 0 && [str characterAtIndex:visStart - 1] != '\n') visStart--;
    while (visEnd < len && [str characterAtIndex:visEnd] != '\n') visEnd++;
    if (visEnd < len) visEnd++;
    if (visEnd <= visStart) return;

    [lm removeTemporaryAttribute:NSForegroundColorAttributeName
              forCharacterRange:NSMakeRange(visStart, visEnd - visStart)];

    {
        static NSDictionary *s_cmd = nil, *s_env = nil, *s_comment = nil;
        static NSDictionary *s_math = nil, *s_brace = nil;
        if (!s_cmd) {
            s_cmd = [[NSDictionary alloc] initWithObjectsAndKeys:
                [NSColor colorWithCalibratedRed:0.05f green:0.20f blue:0.60f alpha:1.0f],
                NSForegroundColorAttributeName, nil];
            s_env = [[NSDictionary alloc] initWithObjectsAndKeys:
                [NSColor colorWithCalibratedRed:0.05f green:0.45f blue:0.20f alpha:1.0f],
                NSForegroundColorAttributeName, nil];
            s_comment = [[NSDictionary alloc] initWithObjectsAndKeys:
                [NSColor colorWithCalibratedRed:0.45f green:0.48f blue:0.45f alpha:1.0f],
                NSForegroundColorAttributeName, nil];
            s_math = [[NSDictionary alloc] initWithObjectsAndKeys:
                [NSColor colorWithCalibratedRed:0.42f green:0.18f blue:0.55f alpha:1.0f],
                NSForegroundColorAttributeName, nil];
            s_brace = [[NSDictionary alloc] initWithObjectsAndKeys:
                [NSColor colorWithCalibratedRed:0.55f green:0.30f blue:0.05f alpha:1.0f],
                NSForegroundColorAttributeName, nil];
        }
        cmdAttrs = s_cmd;
        envAttrs = s_env;
        commentAttrs = s_comment;
        mathAttrs = s_math;
        braceAttrs = s_brace;
    }
    for (i = 0; i < 7; i++) byCat[i] = nil;
    byCat[1] = cmdAttrs;
    byCat[2] = envAttrs;
    byCat[4] = commentAttrs;
    byCat[5] = mathAttrs;
    byCat[6] = braceAttrs;

    visLen = visEnd - visStart;
    cats = (unsigned char *)calloc(visLen ? visLen : 1, 1);
    if (!cats) return;
    scanEnd = visEnd;
    buf = (unichar *)malloc((scanEnd ? scanEnd : 1) * sizeof(unichar));
    if (!buf) { free(cats); return; }
    [str getCharacters:buf range:NSMakeRange(0, scanEnd)];

    pos = 0;
    while (pos < scanEnd) {
        unichar c = buf[pos];
        if (state == 3) { /* comment */
            if (c == '\n') state = 0;
            else aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 4);
            pos++;
            continue;
        }
        if (c == '\n') { pos++; continue; }
        if (c == '%') {
            state = 3;
            aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 4);
            pos++;
            continue;
        }
        if (state == 1) { /* inline math */
            if (c == '$') {
                state = 0;
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 5);
                pos++;
            } else if (c == '\\' && pos + 1 < scanEnd) {
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 2, 5);
                pos += 2;
            } else {
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 5);
                pos++;
            }
            continue;
        }
        if (state == 2) { /* display math $$ ... $$ */
            if (c == '$' && pos + 1 < scanEnd && buf[pos + 1] == '$') {
                state = 0;
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 2, 5);
                pos += 2;
            } else if (c == '\\' && pos + 1 < scanEnd) {
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 2, 5);
                pos += 2;
            } else {
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 5);
                pos++;
            }
            continue;
        }
        if (c == '$') {
            if (pos + 1 < scanEnd && buf[pos + 1] == '$') {
                state = 2;
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 2, 5);
                pos += 2;
            } else {
                state = 1;
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 5);
                pos++;
            }
            continue;
        }
        if (c == '\\') {
            if (pos + 1 >= scanEnd) {
                aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 1);
                pos++;
                continue;
            }
            if (aqx_cmd_char(buf[pos + 1])) {
                unsigned int j = pos + 1, wlen;
                while (j < scanEnd && aqx_cmd_char(buf[j])) j++;
                wlen = j - (pos + 1);
                aqx_mark_category(cats, visStart, visEnd, pos, j, 1);
                if ((wlen == 5 && aqx_word_equals(buf, pos + 1, 5, "begin")) ||
                    (wlen == 3 && aqx_word_equals(buf, pos + 1, 3, "end"))) {
                    if (j < scanEnd && buf[j] == '{') {
                        unsigned int k = j + 1;
                        while (k < scanEnd && buf[k] != '}' && buf[k] != '\n')
                            k++;
                        aqx_mark_category(cats, visStart, visEnd, j, j + 1, 6);
                        if (k > j + 1)
                            aqx_mark_category(cats, visStart, visEnd, j + 1, k, 2);
                        if (k < scanEnd && buf[k] == '}') {
                            aqx_mark_category(cats, visStart, visEnd, k, k + 1, 6);
                            pos = k + 1;
                        } else {
                            pos = k;
                        }
                        continue;
                    }
                }
                pos = j;
                continue;
            }
            /* escaped single character */
            aqx_mark_category(cats, visStart, visEnd, pos,
                              (pos + 2 < scanEnd) ? pos + 2 : scanEnd, 1);
            pos += 2;
            continue;
        }
        if (c == '{' || c == '}') {
            aqx_mark_category(cats, visStart, visEnd, pos, pos + 1, 6);
            pos++;
            continue;
        }
        pos++;
    }
    free(buf);

    /* Emit attribute runs for visible text */
    i = 0;
    while (i < visLen) {
        unsigned char cat = cats[i];
        unsigned int j;
        if (cat == 0 || !byCat[cat]) { i++; continue; }
        j = i + 1;
        while (j < visLen && cats[j] == cat) j++;
        [lm addTemporaryAttributes:byCat[cat]
                forCharacterRange:NSMakeRange(visStart + i, j - i)];
        i = j;
    }
    free(cats);
}

- (void)refreshCurrentLineHighlight
{
    NSLayoutManager *lm = [self layoutManager];
    NSString *str = [self string];
    unsigned int len, ls, le;
    NSRange sel;
    if (!lm || !str) return;
    len = [str length];
    if (!currentLineBg) {
        currentLineBg = [[NSDictionary alloc] initWithObjectsAndKeys:
            [NSColor colorWithCalibratedRed:0.965f green:0.965f
                                      blue:0.905f alpha:1.0f],
            NSBackgroundColorAttributeName, nil];
    }

    sel = [self selectedRange];
    ls = sel.location;
    if (ls > len) ls = len;
    le = ls;
    while (ls > 0 && [str characterAtIndex:ls - 1] != '\n') ls--;
    while (le < len && [str characterAtIndex:le] != '\n') le++;
    if (le < len) le++;
    if (le <= ls) return;

    /* Fast path for typing at end of the current line / backspace at end:
       only extend or trim the highlighted temporary-attribute range. */
    if (lastCurrentLineRange.length > 0 &&
        lastCurrentLineRange.location == ls) {
        unsigned int oldLen = lastCurrentLineRange.length;
        unsigned int newLen = le - ls;
        unsigned int oldEnd = ls + oldLen;
        if (newLen == oldLen) {
            return;
        }
        if (newLen > oldLen && sel.length == 0 && sel.location == le - 1) {
            [lm addTemporaryAttributes:currentLineBg
                    forCharacterRange:NSMakeRange(oldEnd, newLen - oldLen)];
            lastCurrentLineRange = NSMakeRange(ls, newLen);
            return;
        }
        if (newLen < oldLen && sel.length == 0 && sel.location == le &&
            oldEnd > le) {
            [lm removeTemporaryAttribute:NSBackgroundColorAttributeName
                       forCharacterRange:NSMakeRange(le, oldEnd - le)];
            lastCurrentLineRange = NSMakeRange(ls, newLen);
            return;
        }
    }

    if (lastCurrentLineRange.length > 0) {
        NSRange old = lastCurrentLineRange;
        if (old.location > len) old.location = len;
        if (old.location + old.length > len)
            old.length = len - old.location;
        if (old.length > 0)
            [lm removeTemporaryAttribute:NSBackgroundColorAttributeName
                       forCharacterRange:old];
        lastCurrentLineRange = NSMakeRange(0, 0);
    }
    [lm addTemporaryAttributes:currentLineBg
             forCharacterRange:NSMakeRange(ls, le - ls)];
    lastCurrentLineRange = NSMakeRange(ls, le - ls);
}

@end
