/*
 * AQXMainWindowController.m -- AquaTeX editor + live preview window.
 *
 * The window has a native AppKit text editor on the left and the CoreGraphics
 * page preview on the right.  Edits are debounced and compiled on a detached
 * worker thread through the TeXpresso engine protocol; the unsaved editor
 * buffer is served to the engine in memory.
 */
#import "AQXMainWindowController.h"
#import "AQXPreviewView.h"
#import "AQXEditorTextView.h"
#import "AQXCompletionController.h"
#import "AQXLineNumberRuler.h"
#import "AQXErrorPanel.h"
#import "AQXPreferencesController.h"
#import "AQXPackagePanel.h"
#import "AQXCompat.h"
#import "AQXDebug.h"
#include "aqx_compile.h"
#include "aqx_sync.h"
#include "aqx_xdv.h"
#include "aqx_format.h"
#include "aqx_log.h"
#include "aqx_policy.h"
#include "aqx_cache.h"
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>

#define AQX_DEBOUNCE_SECONDS 0.05
#define AQX_TYPING_DEBOUNCE_SECONDS 0.35
#define AQX_TYPING_GAP_SECONDS 0.40

static NSString *aqx_format_state_path(void)
{
    return [@"~/Library/Application Support/AquaTeX/format-state"
                stringByExpandingTildeInPath];
}

float aqx_preview_text_thickness(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    id obj = [d objectForKey:@"AQXTextThickness"];
    if (obj) {
        float t = [d floatForKey:@"AQXTextThickness"];
        if (t < 0.0f) t = 0.0f;
        if (t > 2.0f) t = 2.0f;
        return t;
    }
    {
        const char *s = getenv("TEXT_THICKNESS");
        if (s && *s) {
            char *end = NULL;
            float t = strtof(s, &end);
            if (end != s && t >= 0.0f && t <= 2.0f) return t;
        }
    }
    return 0.0f;
}

/* Look for a missing .sty/.cls name in a TeX transcript. */
static BOOL aqx_detect_missing_tex_file(const char *text, char *out, size_t outsz)
{
    static const char *const markers[] = {
        "File `", "File '", "I can't find file `", "I can't find file '",
        "LaTeX Error: File `", "LaTeX Error: File '", NULL
    };
    int m;
    if (!text || !out || outsz < 8) return NO;
    for (m = 0; markers[m]; m++) {
        const char *p = text;
        size_t mlen = strlen(markers[m]);
        while ((p = strstr(p, markers[m])) != NULL) {
            size_t n = 0;
            const char *q = p + mlen;
            while (q[n] && q[n] != '\'' && q[n] != '`' && q[n] != '\n' &&
                   q[n] != '\r' && q[n] != ' ' && q[n] != ')' && n + 1 < outsz)
            {
                out[n] = q[n];
                n++;
            }
            out[n] = 0;
            {
                size_t len = strlen(out);
                if (len > 5 &&
                    (strcmp(out + len - 4, ".sty") == 0 ||
                     strcmp(out + len - 4, ".cls") == 0))
                {
                    /* Keep only the basename. */
                    char *slash = strrchr(out, '/');
                    if (slash && slash[1]) memmove(out, slash + 1, strlen(slash));
                    return YES;
                }
            }
            p += mlen;
        }
    }
    return NO;
}

/* Puma has no public resize cursors, so draw crisp up/down and left/right
   resize arrows ourselves. */
static NSCursor *aqx_resize_cursor(BOOL upDown)
{
    static NSCursor *vert = nil;
    static NSCursor *horiz = nil;
    NSCursor **slot = upDown ? &vert : &horiz;
    NSImage *img;
    NSBezierPath *p;
    NSPoint pts[12];
    int i;
    SEL nativeSel;
    if (*slot) return *slot;
    /* Prefer AppKit's built-in Puma resize cursors (the same ones
       NSSplitView uses) when available; otherwise draw a fallback. */
    nativeSel = upDown ? NSSelectorFromString(@"_verticalResizeCursor")
                       : NSSelectorFromString(@"_horizontalResizeCursor");
    if ([NSCursor respondsToSelector:nativeSel]) {
        *slot = [[NSCursor performSelector:nativeSel] retain];
        if (*slot) return *slot;
    }
    img = [[NSImage alloc] initWithSize:NSMakeSize(16.0f, 16.0f)];
    if (!img) return [NSCursor arrowCursor];
    [img lockFocus];
    if (upDown) {
        pts[0] = NSMakePoint(8.0f, 1.0f);  pts[1] = NSMakePoint(13.0f, 6.0f);
        pts[2] = NSMakePoint(10.0f, 6.0f); pts[3] = NSMakePoint(10.0f, 10.0f);
        pts[4] = NSMakePoint(13.0f, 10.0f); pts[5] = NSMakePoint(8.0f, 15.0f);
        pts[6] = NSMakePoint(3.0f, 10.0f); pts[7] = NSMakePoint(6.0f, 10.0f);
        pts[8] = NSMakePoint(6.0f, 6.0f); pts[9] = NSMakePoint(3.0f, 6.0f);
        pts[10] = pts[0]; pts[11] = pts[1];
    } else {
        pts[0] = NSMakePoint(1.0f, 8.0f);  pts[1] = NSMakePoint(6.0f, 13.0f);
        pts[2] = NSMakePoint(6.0f, 10.0f); pts[3] = NSMakePoint(10.0f, 10.0f);
        pts[4] = NSMakePoint(10.0f, 13.0f); pts[5] = NSMakePoint(15.0f, 8.0f);
        pts[6] = NSMakePoint(10.0f, 3.0f); pts[7] = NSMakePoint(10.0f, 6.0f);
        pts[8] = NSMakePoint(6.0f, 6.0f); pts[9] = NSMakePoint(6.0f, 3.0f);
        pts[10] = pts[0]; pts[11] = pts[1];
    }
    p = [NSBezierPath bezierPath];
    [p moveToPoint:pts[0]];
    for (i = 1; i < 10; i++) [p lineToPoint:pts[i]];
    [p closePath];
    [[NSColor whiteColor] set];
    [p setLineWidth:3.2f];
    [p stroke];
    [[NSColor colorWithCalibratedWhite:0.05f alpha:1.0f] set];
    [p fill];
    [p setLineWidth:1.0f];
    [p stroke];
    [img unlockFocus];
    *slot = [[NSCursor alloc] initWithImage:img hotSpot:NSMakePoint(8.0f, 8.0f)];
    if (!*slot) *slot = [NSCursor arrowCursor];
    return *slot;
}

/* Center splitter: pinstriped draggable bar like the panel divider; the
   SyncTeX marker lives in the fixed gutter at the right edge of the window. */
@interface AQXSplitView : NSSplitView
@end
@implementation AQXSplitView
- (float)dividerThickness
{
    return 6.0f;
}
- (NSRect)dividerHitRect
{
    NSArray *subs = [self subviews];
    NSRect a;
    if ([subs count] < 2) return NSZeroRect;
    a = [[subs objectAtIndex:0] frame];
    return NSMakeRect(NSMaxX(a), 0.0f, [self dividerThickness],
                      [self bounds].size.height);
}
- (void)resetCursorRects
{
    [super resetCursorRects];
    [self addCursorRect:[self dividerHitRect]
                 cursor:aqx_resize_cursor(NO)];
}
- (void)drawDividerInRect:(NSRect)rect
{
    float cy = rect.origin.y + rect.size.height * 0.5f;
    NSDrawWindowBackground(rect);
    [[NSColor colorWithCalibratedWhite:0.86f alpha:1.0f] set];
    NSRectFill(NSMakeRect(rect.origin.x + 1.0f, rect.origin.y, 1.0f,
                          rect.size.height));
    [[NSColor colorWithCalibratedWhite:0.52f alpha:1.0f] set];
    NSRectFill(NSMakeRect(rect.origin.x, rect.origin.y, 1.0f,
                          rect.size.height));
    NSRectFill(NSMakeRect(rect.origin.x + rect.size.width - 1.0f,
                          rect.origin.y, 1.0f, rect.size.height));
    [[NSColor colorWithCalibratedWhite:0.66f alpha:1.0f] set];
    NSRectFill(NSMakeRect(rect.origin.x + 2.0f, cy - 18.0f, 1.0f, 36.0f));
    NSRectFill(NSMakeRect(rect.origin.x + 4.0f, cy - 18.0f, 1.0f, 36.0f));
}
@end

/* Fixed 12 px light-gray gutter on the right edge of the window.  It carries
   the red-orange SyncTeX marker pointing left at the page. */
@interface AQXMarkerGutterView : NSView
{
    float markerY;
    BOOL markerVisible;
}
- (void)setMarkerVisible:(BOOL)visible y:(float)y;
@end
@implementation AQXMarkerGutterView
- (BOOL)isOpaque
{
    return YES;
}
- (void)setMarkerVisible:(BOOL)visible y:(float)y
{
    if (visible == markerVisible && (!visible || fabs(y - markerY) < 0.5f))
        return;
    markerVisible = visible;
    markerY = y;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty
{
    NSRect rect = [self bounds];
    NSColor *base = [NSColor colorWithCalibratedWhite:0.77f alpha:1.0f];
    NSColor *edge = [NSColor colorWithCalibratedWhite:0.58f alpha:1.0f];
    NSColor *shine = [NSColor colorWithCalibratedWhite:0.88f alpha:1.0f];
    float cy;
    (void)dirty;
    [base set];
    NSRectFill(rect);
    [shine set];
    NSRectFill(NSMakeRect(rect.origin.x + rect.size.width * 0.35f,
                          rect.origin.y, 1.0f, rect.size.height));
    [edge set];
    NSRectFill(NSMakeRect(rect.origin.x, rect.origin.y, 1.0f,
                          rect.size.height));
    NSRectFill(NSMakeRect(rect.origin.x + rect.size.width - 1.0f,
                          rect.origin.y, 1.0f, rect.size.height));
    if (!markerVisible) return;
    cy = markerY;
    if (cy < rect.origin.y + 6.0f) cy = rect.origin.y + 6.0f;
    if (cy > rect.origin.y + rect.size.height - 6.0f)
        cy = rect.origin.y + rect.size.height - 6.0f;
    {
        NSBezierPath *tri = [NSBezierPath bezierPath];
        [tri moveToPoint:NSMakePoint(rect.origin.x + 1.0f, cy)];
        [tri lineToPoint:NSMakePoint(rect.origin.x + rect.size.width - 1.0f,
                                     cy - 6.0f)];
        [tri lineToPoint:NSMakePoint(rect.origin.x + rect.size.width - 1.0f,
                                     cy + 6.0f)];
        [tri closePath];
        [[NSColor colorWithCalibratedRed:0.88f green:0.10f blue:0.05f
                                   alpha:1.0f] set];
        [tri fill];
        [[NSColor colorWithCalibratedWhite:1.0f alpha:0.95f] set];
        [tri setLineWidth:1.2f];
        [tri stroke];
    }
}
@end

@interface NSObject (AQXPanelDividerTarget)
- (void)panelDividerDragDelta:(float)dy;
- (void)panelDividerDragEnded;
@end

/* Draggable splitter above the docked errors/log panel. */
@interface AQXPanelDividerView : NSView
{
    id target; /* not retained */
}
- (void)setTarget:(id)t;
@end
@implementation AQXPanelDividerView
- (void)setTarget:(id)t
{
    target = t;
}
- (void)resetCursorRects
{
    [super resetCursorRects];
    [self addCursorRect:[self bounds] cursor:aqx_resize_cursor(YES)];
}
- (void)setFrame:(NSRect)frameRect
{
    [super setFrame:frameRect];
    if ([self window])
        [[self window] invalidateCursorRectsForView:self];
    /* Tiger may not repaint a view exposed from zero height when the panel
       is first shown; explicitly mark the divider dirty. */
    [self setNeedsDisplay:YES];
}
- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    if ([self window])
        [[self window] invalidateCursorRectsForView:self];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
    (void)event;
    return YES;
}
- (void)mouseDown:(NSEvent *)event
{
    NSPoint last = [event locationInWindow];
    for (;;) {
        NSEvent *ev = [[self window]
            nextEventMatchingMask:(NSLeftMouseDraggedMask | NSLeftMouseUpMask)
                        untilDate:[NSDate distantFuture]
                           inMode:NSEventTrackingRunLoopMode
                          dequeue:YES];
        if (!ev) break;
        {
            NSPoint p = [ev locationInWindow];
            float dy = p.y - last.y;
            last = p;
            if (fabs(dy) > 0.01f && target &&
                [target respondsToSelector:@selector(panelDividerDragDelta:)])
                [target panelDividerDragDelta:dy];
        }
        if ([ev type] == NSLeftMouseUp) break;
    }
    if (target && [target respondsToSelector:@selector(panelDividerDragEnded)])
        [target performSelector:@selector(panelDividerDragEnded)];
}
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    float cx = b.size.width * 0.5f;
    (void)dirty;
    NSDrawWindowBackground(b);
    [[NSColor colorWithCalibratedWhite:0.86f alpha:1.0f] set];
    NSRectFill(NSMakeRect(0.0f, b.size.height - 2.0f, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.52f alpha:1.0f] set];
    NSRectFill(NSMakeRect(0.0f, b.size.height - 1.0f, b.size.width, 1.0f));
    NSRectFill(NSMakeRect(0.0f, 0.0f, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.66f alpha:1.0f] set];
    NSRectFill(NSMakeRect(cx - 18.0f, 2.0f, 36.0f, 1.0f));
    NSRectFill(NSMakeRect(cx - 18.0f, 4.0f, 36.0f, 1.0f));
}
@end

@interface AQXCompileJob : NSObject
{
@public
    NSString *path;
    NSString *sourceText;
    NSString *engine;
    NSString *texmf;
    unsigned long editSerial;
    BOOL wantSync;
}
- (id)initWithPath:(NSString *)p sourceText:(NSString *)s
             engine:(NSString *)e texmf:(NSString *)t;
@end

@implementation AQXCompileJob
- (id)initWithPath:(NSString *)p sourceText:(NSString *)s
             engine:(NSString *)e texmf:(NSString *)t
{
    self = [super init];
    if (self) {
        path = [p copy];
        sourceText = [s copy];
        engine = [e copy];
        texmf = [t copy];
    }
    return self;
}
- (void)dealloc
{
    [path release];
    [sourceText release];
    [engine release];
    [texmf release];
    [super dealloc];
}
@end

@interface AQXCompileOutcome : NSObject
{
@public
    BOOL ok;
    int exitCode;
    NSData *xdv;
    aqx_sync *sync;
    float texScale;
    unsigned long editSerial;
    NSArray *errors;
    NSString *message;
    NSString *log;
}
@end

@implementation AQXCompileOutcome
- (void)dealloc
{
    [xdv release];
    if (sync) aqx_sync_free(sync);
    [errors release];
    [message release];
    [log release];
    [super dealloc];
}
@end

@interface AQXSyncOutcome : NSObject
{
@public
    aqx_sync *sync;
}
@end
@implementation AQXSyncOutcome
- (void)dealloc
{
    if (sync) aqx_sync_free(sync);
    [super dealloc];
}
@end

/* Bottom status strip: a light gradient with a top separator, so the status
   text does not float on the window's pinstripes. */
@interface AQXStatusBarView : NSView
@end
@implementation AQXStatusBarView
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    int h = (int)b.size.height, y;
    (void)dirty;
    for (y = 0; y < h; y++) {
        float t = (h > 1) ? ((float)y / (float)(h - 1)) : 0.0f;
        float v = 0.84f + 0.10f * t;
        [[NSColor colorWithCalibratedRed:v green:v blue:(v - 0.015f) alpha:1.0f] set];
        NSRectFill(NSMakeRect(0.0f, (float)y, b.size.width, 1.0f));
    }
    [[NSColor colorWithCalibratedWhite:0.55f alpha:1.0f] set];
    NSRectFill(NSMakeRect(0.0f, b.size.height - 1.0f, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.98f alpha:1.0f] set];
    if (b.size.height >= 2.0f)
        NSRectFill(NSMakeRect(0.0f, b.size.height - 2.0f, b.size.width, 1.0f));
    [[NSColor colorWithCalibratedWhite:0.62f alpha:1.0f] set];
    NSRectFill(NSMakeRect(0.0f, 0.0f, b.size.width, 1.0f));
}
@end

static double aqx_now_seconds(void)
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}

static NSString *aqx_read_text_file(NSString *path)
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *s = nil;
    if (data) {
        s = [[[NSString alloc] initWithData:data
                                   encoding:NSUTF8StringEncoding] autorelease];
    }
    if (!s) s = [NSString stringWithContentsOfFile:path];
    return s;
}

static NSString *aqx_short_error(const char *log, size_t len, int exitCode)
{
    const char *p, *end, *line, *best = NULL;
    size_t bestLen = 0;
    if (log && len > 0) {
        p = log;
        end = log + len;
        while (p < end) {
            const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
            size_t n = nl ? (size_t)(nl - p) : (size_t)(end - p);
            line = p;
            while (n > 0 && (line[n - 1] == '\r' || line[n - 1] == ' ' ||
                             line[n - 1] == '\t'))
                n--;
            if (n > 0) {
                if ((n >= 1 && line[0] == '!') ||
                    (n >= 12 && memcmp(line, "Fatal error", 11) == 0) ||
                    (n >= 8 && memcmp(line, "! LaTeX", 7) == 0)) {
                    best = line;
                    bestLen = n;
                    break;
                }
                best = line;
                bestLen = n;
            }
            if (!nl) break;
            p = nl + 1;
        }
    }
    if (best && bestLen > 0) {
        char buf[256];
        size_t n = bestLen;
        if (n > sizeof(buf) - 1) n = sizeof(buf) - 1;
        memcpy(buf, best, n);
        buf[n] = 0;
        return [NSString stringWithUTF8String:buf];
    }
    return [NSString stringWithFormat:@"Compile failed (exit %d)", exitCode];
}

/* Fit a status message into the single-line status field.  If the full text
   is wider than the frame, trim from the end and mark the cut with "...".
   The untruncated message stays in statusText for comparisons and tooltip. */
static NSString *aqx_fit_status_text(NSString *text, NSFont *font,
                                     float maxWidth)
{
    NSString *ellipsis = @"...";
    NSDictionary *attrs;
    NSSize sz;
    unsigned int len, lo, hi;
    if (!text) return @"";
    if (!font) font = [NSFont systemFontOfSize:11.0f];
    if (maxWidth < 1.0f) maxWidth = 1.0f;
    attrs = [NSDictionary dictionaryWithObject:font
                                        forKey:NSFontAttributeName];
    sz = [text sizeWithAttributes:attrs];
    if (sz.width <= maxWidth) return text;
    sz = [ellipsis sizeWithAttributes:attrs];
    if (sz.width > maxWidth) return @"";
    len = (unsigned int)[text length];
    lo = 0;
    hi = len;
    while (lo < hi) {
        unsigned int mid = lo + (hi - lo + 1) / 2;
        NSString *cand = [[text substringToIndex:mid]
            stringByAppendingString:ellipsis];
        if ([cand sizeWithAttributes:attrs].width <= maxWidth)
            lo = mid;
        else
            hi = mid - 1;
    }
    return [[text substringToIndex:lo] stringByAppendingString:ellipsis];
}

@interface AQXMainWindowController (Private)
- (void)buildContent;
- (void)layoutViews;
- (void)applyEditorWrapConfiguration;
- (void)syncEditorWidth;
- (void)updateEditorScrollerVisibility;
- (BOOL)editorNeedsVerticalScroller;
- (void)stopFormatWaitTimer;
- (void)formatWaitTick:(NSTimer *)timer;
- (void)updateTitle;
- (void)setStatus:(NSString *)s;
- (void)updateStatusFieldText;
- (void)scheduleCompile;
- (void)requestCompile;
- (void)compileWorkerMain:(id)unused;
- (void)runCompileJob:(AQXCompileJob *)job;
- (void)compileFinished:(AQXCompileOutcome *)outcome;
- (void)synctexReady:(AQXSyncOutcome *)outcome;
- (void)previewViewDidLoadPageCount:(int)count error:(NSString *)error;
- (void)debounceFired:(NSTimer *)timer;
- (void)highlightTimerFired:(NSTimer *)timer;
- (void)scheduleHighlight;
- (BOOL)writeToPath:(NSString *)path;
- (void)loadPath:(NSString *)path;
- (void)refreshEditorDecorations;
- (void)updateCurrentLine;
- (void)syncPreviewToCaret;
- (void)scheduleSyncPreview;
- (void)syncTimerFired:(NSTimer *)timer;
- (void)setErrors:(NSArray *)errors;
- (void)statusMessageClicked:(id)sender;
- (void)updateStatusTooltip;
- (void)setErrorPanelVisible:(BOOL)visible;
- (void)clearErrors;
- (void)selectLine:(int)line;
- (void)cycleErrorBy:(int)delta;
- (void)applyFormattedString:(NSString *)formatted fromString:(NSString *)src;
- (void)buildToolbar;
- (void)updateToolbarState;
- (void)updatePageControls;
- (void)updateCompileIndicator;
- (void)layoutStatusBarItems;
- (void)panelDividerDragDelta:(float)dy;
- (void)panelDividerDragEnded;
- (void)noteRecentFile:(NSString *)path;
- (void)pageFieldAction:(id)sender;
- (void)pagePrevClicked:(id)sender;
- (void)pageNextClicked:(id)sender;
- (void)showErrors:(id)sender;
- (void)showBuildLog:(id)sender;
- (void)toggleLivePreview:(id)sender;
- (void)splitViewDidResizeSubviews:(NSNotification *)notification;
- (float)splitView:(NSSplitView *)sender constrainMinCoordinate:(float)proposedMin ofSubviewAt:(int)offset;
- (float)splitView:(NSSplitView *)sender constrainMaxCoordinate:(float)proposedMax ofSubviewAt:(int)offset;
- (void)zoomMenuClicked:(id)sender;
- (void)zoomMenuItemSelected:(id)sender;
- (void)openPanelDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
            contextInfo:(void *)contextInfo;
- (void)savePanelDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
            contextInfo:(void *)contextInfo;
- (void)syncEditorToPage:(int)page;
- (void)moveCaretToLine:(int)line;
@end

static void aqx_line_col_for_location(NSString *str, unsigned int loc,
                                      int *outLine, int *outCol)
{
    unsigned int i, n = [str length];
    int line = 0, col = 0;
    if (loc > n) loc = n;
    for (i = 0; i < loc; i++) {
        if ([str characterAtIndex:i] == (unichar)'\n') {
            line++;
            col = 0;
        } else {
            col++;
        }
    }
    if (outLine) *outLine = line;
    if (outCol) *outCol = col;
}

static unsigned int aqx_location_for_line_col(NSString *str, int wantLine,
                                             int wantCol)
{
    unsigned int i = 0, n = [str length];
    int line = 0, col = 0;
    while (i < n && line < wantLine) {
        if ([str characterAtIndex:i] == (unichar)'\n') line++;
        i++;
    }
    while (i < n && col < wantCol &&
           [str characterAtIndex:i] != (unichar)'\n') {
        i++;
        col++;
    }
    return i;
}

static NSString *aqx_find_latexindent(void)
{
    const char *env = getenv("AQX_LATEXINDENT");
    const char *cands[6];
    int i;
    if (env && *env) {
        NSString *p = [[NSString stringWithUTF8String:env]
                          stringByExpandingTildeInPath];
        if (p && access([p UTF8String], X_OK) == 0) return p;
    }
    cands[0] = "/Library/TeX/texbin/latexindent";
    cands[1] = "/usr/local/bin/latexindent";
    cands[2] = "/opt/homebrew/bin/latexindent";
    cands[3] = "/usr/texbin/latexindent";
    cands[4] = "/usr/bin/latexindent";
    cands[5] = NULL;
    for (i = 0; cands[i]; i++)
        if (access(cands[i], X_OK) == 0)
            return [NSString stringWithUTF8String:cands[i]];
    return nil;
}

static NSString *aqx_run_latexindent(NSString *tool, NSString *source)
{
    NSString *tmp;
    NSData *in;
    NSPipe *outPipe, *errPipe;
    NSTask *task;
    NSData *outData = nil;
    NSString *result = nil;
    int status = -1;

    tmp = [NSString stringWithFormat:@"/tmp/aqx-format-%d.tex",
                                      (int)getpid()];
    in = [source dataUsingEncoding:NSUTF8StringEncoding];
    if (!in || ![in writeToFile:tmp atomically:YES]) return nil;
    outPipe = [NSPipe pipe];
    errPipe = [NSPipe pipe];
    task = [[NSTask alloc] init];
    [task setLaunchPath:tool];
    [task setArguments:[NSArray arrayWithObjects:@"-s", tmp, nil]];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];
    [task launch];
    outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
    (void)[[errPipe fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    status = [task terminationStatus];
    [task release];
    [[NSFileManager defaultManager] removeFileAtPath:tmp handler:nil];
    if (status == 0 && outData && [outData length] > 0) {
        result = [[NSString alloc] initWithData:outData
                                       encoding:NSUTF8StringEncoding];
        result = [result autorelease];
    }
    return result;
}

static NSArray *aqx_errors_from_log(NSString *log, NSString *fallback)
{
    NSMutableArray *arr = [NSMutableArray array];
    if (log && [log length] > 0) {
        const char *s = [log UTF8String];
        aqx_error_list list;
        if (s && aqx_parse_tex_log(s, strlen(s), &list) == 0) {
            int i;
            for (i = 0; i < list.count; i++) {
                NSString *msg = list.items[i].message ?
                    [NSString stringWithUTF8String:list.items[i].message] : @"";
                if (!msg) msg = @"";
                {
                    NSString *file = list.items[i].file ?
                        [NSString stringWithUTF8String:list.items[i].file] : @"";
                    NSString *display;
                    if (!file) file = @"";
                    if (list.items[i].line > 0)
                        display = [NSString stringWithFormat:@"Line %d: %@",
                                                        list.items[i].line, msg];
                    else
                        display = msg;
                    [arr addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        display, @"display",
                        [NSNumber numberWithInt:list.items[i].line], @"line",
                        file, @"file",
                        msg, @"message", nil]];
                }
            }
            aqx_error_list_free(&list);
        }
    }
    if ([arr count] == 0 && fallback && [fallback length] > 0) {
        [arr addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            fallback, @"display",
            [NSNumber numberWithInt:0], @"line",
            @"", @"file",
            fallback, @"message", nil]];
    }
    return arr;
}


static NSImage *aqx_toolbar_icon(int kind, BOOL active)
{
    NSImage *img;
    NSBezierPath *b;
    NSGraphicsContext *ctx;
    NSRect orb = NSMakeRect(2.0f, 2.0f, 28.0f, 28.0f);
    float top[3], bot[3];
    int i, n = 22;
    switch (kind) {
        case 0:
        case 1:
        case 2:
            top[0] = 0.70f; top[1] = 0.81f; top[2] = 0.92f;
            bot[0] = 0.17f; bot[1] = 0.32f; bot[2] = 0.50f;
            break;
        case 3:
            if (active) {
                top[0] = 0.96f; top[1] = 0.73f; top[2] = 0.64f;
                bot[0] = 0.62f; bot[1] = 0.16f; bot[2] = 0.13f;
            } else {
                top[0] = 0.79f; top[1] = 0.81f; top[2] = 0.83f;
                bot[0] = 0.43f; bot[1] = 0.45f; bot[2] = 0.48f;
            }
            break;
        case 4:
            if (active) {
                top[0] = 0.75f; top[1] = 0.89f; top[2] = 0.76f;
                bot[0] = 0.19f; bot[1] = 0.43f; bot[2] = 0.27f;
            } else {
                top[0] = 0.72f; top[1] = 0.80f; top[2] = 0.75f;
                bot[0] = 0.28f; bot[1] = 0.40f; bot[2] = 0.36f;
            }
            break;
        case 6:
            top[0] = 0.98f; top[1] = 0.88f; top[2] = 0.62f;
            bot[0] = 0.62f; bot[1] = 0.38f; bot[2] = 0.08f;
            break;
        case 7:
            if (active) {
                top[0] = 0.68f; top[1] = 0.90f; top[2] = 0.96f;
                bot[0] = 0.10f; bot[1] = 0.43f; bot[2] = 0.60f;
            } else {
                top[0] = 0.78f; top[1] = 0.81f; top[2] = 0.84f;
                bot[0] = 0.40f; bot[1] = 0.43f; bot[2] = 0.47f;
            }
            break;
        default:
            top[0] = 0.70f; top[1] = 0.86f; top[2] = 0.87f;
            bot[0] = 0.17f; bot[1] = 0.41f; bot[2] = 0.47f;
            break;
    }
    img = [[NSImage alloc] initWithSize:NSMakeSize(34.0f, 34.0f)];
    if (!img) return nil;
    [img lockFocus];
    {
        CGContextRef cg = (CGContextRef)[[NSGraphicsContext currentContext]
                                            graphicsPort];
        if (cg) {
            CGContextSaveGState(cg);
            CGContextScaleCTM(cg, 34.0f / 32.0f, 34.0f / 32.0f);
        }
    }
    ctx = [NSGraphicsContext currentContext];
    [ctx saveGraphicsState];
    b = [NSBezierPath bezierPathWithOvalInRect:orb];
    [b addClip];
    for (i = 0; i < n; i++) {
        float t = (float)i / (float)(n - 1);
        float r = top[0] * (1.0f - t) + bot[0] * t;
        float g = top[1] * (1.0f - t) + bot[1] * t;
        float bl = top[2] * (1.0f - t) + bot[2] * t;
        [[NSColor colorWithCalibratedRed:r green:g blue:bl alpha:1.0f] set];
        NSRectFill(NSMakeRect(2.0f, 2.0f + 28.0f * (float)i / (float)n,
                              28.0f, 28.0f / (float)n + 0.7f));
    }
    [[NSColor colorWithCalibratedWhite:0.0f alpha:0.14f] set];
    NSRectFill(NSMakeRect(2.0f, 2.0f, 28.0f, 4.5f));
    [[NSColor colorWithCalibratedWhite:1.0f alpha:0.24f] set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(6.0f, 16.0f, 20.0f, 10.0f)]
        fill];
    [ctx restoreGraphicsState];

    /* Aqua-style rim */
    [[NSColor colorWithCalibratedWhite:0.05f alpha:0.35f] set];
    b = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(orb, 0.5f, 0.5f)];
    [b setLineWidth:1.0f];
    [b stroke];
    [[NSColor colorWithCalibratedWhite:1.0f alpha:0.55f] set];
    b = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(orb, 1.7f, 1.7f)];
    [b setLineWidth:0.8f];
    [b stroke];

    /* White symbols */
    [[NSColor colorWithCalibratedWhite:1.0f alpha:0.96f] set];
    switch (kind) {
        case 0: /* circular arrow, rotated 90 degrees left (tip top-left) */
        {
            b = [NSBezierPath bezierPath];
            [b appendBezierPathWithArcWithCenter:NSMakePoint(16.0f, 16.0f)
                                          radius:8.2f
                                      startAngle:220.0f
                                        endAngle:490.0f
                                       clockwise:NO];
            [b setLineWidth:3.1f];
            [b stroke];
            b = [NSBezierPath bezierPath];
            [b moveToPoint:NSMakePoint(8.3f, 20.2f)];
            [b lineToPoint:NSMakePoint(13.92f, 20.65f)];
            [b lineToPoint:NSMakePoint(9.68f, 25.71f)];
            [b closePath];
            [b fill];
            break;
        }
        case 1:
        case 2:
        {
            BOOL left = (kind == 1);
            b = [NSBezierPath bezierPath];
            if (left) {
                [b moveToPoint:NSMakePoint(5.2f, 16.0f)];
                [b lineToPoint:NSMakePoint(14.8f, 25.6f)];
                [b lineToPoint:NSMakePoint(14.8f, 20.0f)];
                [b lineToPoint:NSMakePoint(25.2f, 20.0f)];
                [b lineToPoint:NSMakePoint(25.2f, 12.0f)];
                [b lineToPoint:NSMakePoint(14.8f, 12.0f)];
                [b lineToPoint:NSMakePoint(14.8f, 6.4f)];
            } else {
                [b moveToPoint:NSMakePoint(26.8f, 16.0f)];
                [b lineToPoint:NSMakePoint(17.2f, 25.6f)];
                [b lineToPoint:NSMakePoint(17.2f, 20.0f)];
                [b lineToPoint:NSMakePoint(6.8f, 20.0f)];
                [b lineToPoint:NSMakePoint(6.8f, 12.0f)];
                [b lineToPoint:NSMakePoint(17.2f, 12.0f)];
                [b lineToPoint:NSMakePoint(17.2f, 6.4f)];
            }
            [b closePath];
            [b fill];
            break;
        }
        case 3: /* target */
        {
            b = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(8.0f, 8.0f, 16.0f, 16.0f)];
            [b setLineWidth:2.6f];
            [b stroke];
            b = [NSBezierPath bezierPath];
            [b moveToPoint:NSMakePoint(16.0f, 2.5f)];
            [b lineToPoint:NSMakePoint(16.0f, 9.0f)];
            [b moveToPoint:NSMakePoint(16.0f, 23.0f)];
            [b lineToPoint:NSMakePoint(16.0f, 29.5f)];
            [b moveToPoint:NSMakePoint(2.5f, 16.0f)];
            [b lineToPoint:NSMakePoint(9.0f, 16.0f)];
            [b moveToPoint:NSMakePoint(23.0f, 16.0f)];
            [b lineToPoint:NSMakePoint(29.5f, 16.0f)];
            [b setLineWidth:2.2f];
            [b stroke];
            b = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(13.0f, 13.0f, 6.0f, 6.0f)];
            [b fill];
            break;
        }
        case 4: /* crop corners */
        {
            float m = 8.8f, len = 5.2f, far = 23.2f;
            b = [NSBezierPath bezierPath];
            [b moveToPoint:NSMakePoint(m, m + len)];
            [b lineToPoint:NSMakePoint(m, m)];
            [b lineToPoint:NSMakePoint(m + len, m)];
            [b moveToPoint:NSMakePoint(far - len, m)];
            [b lineToPoint:NSMakePoint(far, m)];
            [b lineToPoint:NSMakePoint(far, m + len)];
            [b moveToPoint:NSMakePoint(m, far - len)];
            [b lineToPoint:NSMakePoint(m, far)];
            [b lineToPoint:NSMakePoint(m + len, far)];
            [b moveToPoint:NSMakePoint(far - len, far)];
            [b lineToPoint:NSMakePoint(far, far)];
            [b lineToPoint:NSMakePoint(far, far - len)];
            [b setLineWidth:2.3f];
            [b stroke];
            break;
        }
        case 5: /* magnifier */
        {
            b = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7.5f, 11.0f, 12.0f, 12.0f)];
            [b setLineWidth:2.8f];
            [b stroke];
            b = [NSBezierPath bezierPath];
            [b moveToPoint:NSMakePoint(18.5f, 12.0f)];
            [b lineToPoint:NSMakePoint(25.0f, 5.5f)];
            [b setLineWidth:3.6f];
            [b stroke];
            break;
        }
        case 6: /* toolbox with handle and latch (AppKit y grows upward) */
        {
            b = [NSBezierPath bezierPathWithRect:NSMakeRect(8.5f, 9.0f, 15.0f, 10.5f)];
            [b setLineWidth:2.1f];
            [b stroke];
            b = [NSBezierPath bezierPath];
            [b moveToPoint:NSMakePoint(12.0f, 19.5f)];
            [b lineToPoint:NSMakePoint(12.0f, 21.6f)];
            [b curveToPoint:NSMakePoint(13.8f, 23.0f)
               controlPoint1:NSMakePoint(12.0f, 22.6f)
               controlPoint2:NSMakePoint(12.6f, 23.0f)];
            [b lineToPoint:NSMakePoint(18.2f, 23.0f)];
            [b curveToPoint:NSMakePoint(20.0f, 21.6f)
               controlPoint1:NSMakePoint(19.4f, 23.0f)
               controlPoint2:NSMakePoint(20.0f, 22.6f)];
            [b lineToPoint:NSMakePoint(20.0f, 19.5f)];
            [b setLineWidth:2.0f];
            [b stroke];
            b = [NSBezierPath bezierPath];
            [b moveToPoint:NSMakePoint(8.5f, 13.8f)];
            [b lineToPoint:NSMakePoint(23.5f, 13.8f)];
            [b setLineWidth:1.7f];
            [b stroke];
            b = [NSBezierPath bezierPathWithRect:NSMakeRect(14.6f, 12.5f, 2.8f, 3.4f)];
            [b fill];
            break;
        }
        case 7: /* live preview: pause bars when running, play when paused */
        {
            if (active) {
                b = [NSBezierPath bezierPathWithRect:NSMakeRect(11.5f, 9.5f, 3.4f, 13.0f)];
                [b fill];
                b = [NSBezierPath bezierPathWithRect:NSMakeRect(17.1f, 9.5f, 3.4f, 13.0f)];
                [b fill];
            } else {
                b = [NSBezierPath bezierPath];
                [b moveToPoint:NSMakePoint(12.5f, 9.5f)];
                [b lineToPoint:NSMakePoint(23.0f, 16.0f)];
                [b lineToPoint:NSMakePoint(12.5f, 22.5f)];
                [b closePath];
                [b fill];
            }
            break;
        }
        default:
            break;
    }
    {
        CGContextRef cg = (CGContextRef)[[NSGraphicsContext currentContext]
                                            graphicsPort];
        if (cg) CGContextRestoreGState(cg);
    }
    [img unlockFocus];
    return [img autorelease];
}

/* Arrow image for the native Aqua page buttons. */
static NSImage *aqx_page_arrow_image(BOOL left)
{
    /* Keep the triangle's optical (area) centre on the image centre, not
       just its bounding box, so the head looks centred in the button. */
    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(11.0f, 11.0f)];
    NSBezierPath *tri;
    if (!img) return nil;
    [img lockFocus];
    tri = [NSBezierPath bezierPath];
    if (left) {
        [tri moveToPoint:NSMakePoint(1.5f, 5.5f)];
        [tri lineToPoint:NSMakePoint(7.5f, 10.5f)];
        [tri lineToPoint:NSMakePoint(7.5f, 0.5f)];
    } else {
        [tri moveToPoint:NSMakePoint(9.5f, 5.5f)];
        [tri lineToPoint:NSMakePoint(3.5f, 10.5f)];
        [tri lineToPoint:NSMakePoint(3.5f, 0.5f)];
    }
    [tri closePath];
    [[NSColor colorWithCalibratedWhite:0.16f alpha:1.0f] set];
    [tri fill];
    [img unlockFocus];
    return [img autorelease];
}

/* Status text field that turns clicks into a callback (used to open the
   errors panel when TeX errors are active). */
@interface AQXStatusField : NSTextField
{
    id clickTarget;
    SEL clickAction;
}
- (void)setClickTarget:(id)t action:(SEL)a;
@end
@implementation AQXStatusField
- (void)setClickTarget:(id)t action:(SEL)a
{
    clickTarget = t;
    clickAction = a;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
    (void)event;
    return YES;
}
- (void)mouseDown:(NSEvent *)event
{
    (void)event;
    if (clickTarget && clickAction &&
        [clickTarget respondsToSelector:clickAction])
        [clickTarget performSelector:clickAction withObject:self];
}
@end

/* Glossy Aqua status orb: red while compiling/pending, yellow when the
   preview is shown with TeX errors or packages/catalog are busy, green when
   completely clean. */
@interface AQXStatusIndicatorView : NSView
{
    int state; /* 0 green, 1 red, 2 yellow */
}
- (void)setState:(int)s;
@end
@implementation AQXStatusIndicatorView
- (void)setState:(int)s
{
    if (state == s) return;
    state = s;
    [self setNeedsDisplay:YES];
}
- (BOOL)isOpaque { return NO; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    float w = b.size.width, h = b.size.height;
    NSRect orb = NSMakeRect(1.0f, 1.0f, w - 2.0f, h - 2.0f);
    NSBezierPath *clip = [NSBezierPath bezierPathWithOvalInRect:orb];
    float base[3], light[3], dark[3];
    int i, rows;
    (void)dirty;
    if (state == 1) {
        base[0] = 0.90f; base[1] = 0.12f; base[2] = 0.08f;
        light[0] = 1.00f; light[1] = 0.56f; light[2] = 0.48f;
        dark[0] = 0.48f; dark[1] = 0.02f; dark[2] = 0.02f;
    } else if (state == 2) {
        base[0] = 0.95f; base[1] = 0.72f; base[2] = 0.10f;
        light[0] = 1.00f; light[1] = 0.94f; light[2] = 0.56f;
        dark[0] = 0.58f; dark[1] = 0.35f; dark[2] = 0.02f;
    } else {
        base[0] = 0.10f; base[1] = 0.68f; base[2] = 0.20f;
        light[0] = 0.42f; light[1] = 0.92f; light[2] = 0.50f;
        dark[0] = 0.02f; dark[1] = 0.40f; dark[2] = 0.09f;
    }
    /* Soft contact shadow underneath the sphere. */
    [[NSColor colorWithCalibratedWhite:0.0f alpha:0.22f] set];
    [[NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(1.2f, 0.2f, w - 2.4f, h - 2.4f)] fill];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    rows = (int)(orb.size.height + 0.5f);
    for (i = 0; i < rows; i++) {
        float t = (rows > 1) ? (float)i / (float)(rows - 1) : 0.0f;
        float r, g, bl, u;
        if (t < 0.55f) {
            u = t / 0.55f;
            r = dark[0] + (base[0] - dark[0]) * u;
            g = dark[1] + (base[1] - dark[1]) * u;
            bl = dark[2] + (base[2] - dark[2]) * u;
        } else {
            u = (t - 0.55f) / 0.45f;
            r = base[0] + (light[0] - base[0]) * u;
            g = base[1] + (light[1] - base[1]) * u;
            bl = base[2] + (light[2] - base[2]) * u;
        }
        [[NSColor colorWithCalibratedRed:r green:g blue:bl alpha:1.0f] set];
        NSRectFill(NSMakeRect(orb.origin.x,
                              orb.origin.y + (float)i, orb.size.width,
                              1.2f));
    }
    /* Caustic bounce at the bottom and broad upper gloss. */
    [[NSColor colorWithCalibratedRed:light[0] green:light[1]
                                blue:light[2] alpha:0.42f] set];
    [[NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(2.4f, 1.6f, w - 4.8f, h * 0.28f)] fill];
    [[NSColor colorWithCalibratedWhite:1.0f alpha:0.42f] set];
    [[NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(2.2f, h * 0.50f, w - 4.4f, h * 0.38f)] fill];
    [[NSColor colorWithCalibratedWhite:1.0f alpha:0.72f] set];
    [[NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(3.4f, h * 0.64f, w * 0.34f, h * 0.18f)] fill];
    [NSGraphicsContext restoreGraphicsState];
    /* Dark outer rim and thin inner highlight. */
    {
        NSBezierPath *rim;
        rim = [NSBezierPath bezierPathWithOvalInRect:
                  NSInsetRect(orb, 0.25f, 0.25f)];
        [[NSColor colorWithCalibratedWhite:0.0f alpha:0.46f] set];
        [rim setLineWidth:0.8f];
        [rim stroke];
        rim = [NSBezierPath bezierPathWithOvalInRect:
                  NSInsetRect(orb, 1.1f, 1.1f)];
        [[NSColor colorWithCalibratedWhite:1.0f alpha:0.34f] set];
        [rim setLineWidth:0.6f];
        [rim stroke];
    }
}
@end

/* Fixed-width toolbar item view: centered Aqua icon with caption below,
   so item centers are evenly spaced regardless of label length. */
@interface AQXToolbarButton : NSView
{
    NSImage *image;
    id target;
    SEL action;
    BOOL pressed;
    BOOL menuOnDown;
    BOOL enabled;
}
- (id)initWithImage:(NSImage *)img target:(id)t action:(SEL)a
         menuOnDown:(BOOL)menu;
- (void)setImage:(NSImage *)img;
- (NSImage *)image;
- (void)setEnabled:(BOOL)flag;
- (BOOL)isEnabled;
@end
@implementation AQXToolbarButton
- (id)initWithImage:(NSImage *)img target:(id)t action:(SEL)a
         menuOnDown:(BOOL)menu
{
    self = [super initWithFrame:NSMakeRect(0.0f, 0.0f, 76.0f, 34.0f)];
    if (self) {
        image = [img retain];
        target = t;
        action = a;
        menuOnDown = menu;
        enabled = YES;
    }
    return self;
}
- (void)dealloc
{
    [image release];
    [super dealloc];
}
- (void)setImage:(NSImage *)img
{
    if (image == img) return;
    [image release];
    image = [img retain];
    [self setNeedsDisplay:YES];
}
- (NSImage *)image { return image; }
- (void)setEnabled:(BOOL)flag
{
    if (enabled == flag) return;
    enabled = flag;
    if (!enabled) pressed = NO;
    [self setNeedsDisplay:YES];
}
- (BOOL)isEnabled { return enabled; }
- (BOOL)isOpaque { return NO; }
- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    NSSize is;
    (void)dirty;
    if (image) {
        is = [image size];
        [image drawInRect:NSMakeRect((b.size.width - is.width) * 0.5f,
                                     (b.size.height - is.height) * 0.5f,
                                     is.width, is.height)
                 fromRect:NSZeroRect
                operation:NSCompositeSourceOver
                 fraction:(!enabled ? 0.28f : (pressed ? 0.50f : 1.0f))];
    }
}
- (void)mouseDown:(NSEvent *)event
{
    if (!enabled) return;
    pressed = YES;
    [self setNeedsDisplay:YES];
    [self display];
    /* Popup menus also open on mouse-up so a normal click-and-release
       leaves the menu visible instead of dismissing it immediately. */
    while (1) {
        NSEvent *ev = [[self window]
            nextEventMatchingMask:(NSLeftMouseUpMask | NSLeftMouseDraggedMask)
                        untilDate:[NSDate distantFuture]
                           inMode:NSEventTrackingRunLoopMode
                          dequeue:YES];
        if (!ev) break;
        if ([ev type] == NSLeftMouseDragged) continue;
        {
            NSPoint p = [self convertPoint:[ev locationInWindow] fromView:nil];
            BOOL inside = NSPointInRect(p, [self bounds]);
            pressed = NO;
            [self setNeedsDisplay:YES];
            [self display];
            if (inside && target && action &&
                [target respondsToSelector:action])
                [target performSelector:action withObject:self];
        }
        break;
    }
    if (pressed) {
        pressed = NO;
        [self setNeedsDisplay:YES];
        [self display];
    }
    (void)event;
    (void)menuOnDown;
}
@end

@implementation AQXMainWindowController

- (id)initWithEnginePath:(NSString *)engine texmfRoot:(NSString *)texmf
{
    self = [super init];
    if (!self) return nil;
    previewTextThickness = aqx_preview_text_thickness();
    aqx_xdv_set_text_thickness(previewTextThickness);
    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        id v = [ud objectForKey:@"AQXWrapLines"];
        id iw = [ud objectForKey:@"AQXIndentWidth"];
        id fn = [ud objectForKey:@"AQXFontName"];
        float fs = [ud floatForKey:@"AQXFontSize"];
        int ls = [ud integerForKey:@"AQXLineSpacing"];
        wrapLines = (v == nil) ? YES : [ud boolForKey:@"AQXWrapLines"];
        indentWidth = (iw == nil) ? 4 : [ud integerForKey:@"AQXIndentWidth"];
        if (indentWidth != 2 && indentWidth != 4 && indentWidth != 8) indentWidth = 4;
        editorFontName = [(fn ? (NSString *)fn : @"Monaco") copy];
        editorFontSize = (fs >= 9.0f && fs <= 72.0f) ? fs : 11.0f;
        editorLineSpacing = (ls >= 0 && ls <= 24) ? (float)ls : 0.0f;
        {
            id d = [ud objectForKey:@"AQXIdleDebounceSeconds"];
            float v = d ? [ud floatForKey:@"AQXIdleDebounceSeconds"] :
                          (float)AQX_DEBOUNCE_SECONDS;
            if (v < 0.0f || v > 5.0f) v = (float)AQX_DEBOUNCE_SECONDS;
            idleDebounceSeconds = v;
            d = [ud objectForKey:@"AQXTypingDebounceSeconds"];
            v = d ? [ud floatForKey:@"AQXTypingDebounceSeconds"] :
                    (float)AQX_TYPING_DEBOUNCE_SECONDS;
            if (v < 0.0f || v > 5.0f) v = (float)AQX_TYPING_DEBOUNCE_SECONDS;
            typingDebounceSeconds = v;
        }
        {
            id sv = [ud objectForKey:@"AQXSyncTeXEnabled"];
            synctexEnabled = (sv == nil) ? YES : [ud boolForKey:@"AQXSyncTeXEnabled"];
        }
        {
            id lv = [ud objectForKey:@"AQXLivePreviewEnabled"];
            livePreviewEnabled = (lv == nil) ? YES : [ud boolForKey:@"AQXLivePreviewEnabled"];
        }
        {
            id cv = [ud objectForKey:@"AQXCompletionDelaySeconds"];
            float v = cv ? [ud floatForKey:@"AQXCompletionDelaySeconds"] : 0.12f;
            if (v < 0.0f || v > 5.0f) v = 0.12f;
            completionDelaySeconds = v;
            cv = [ud objectForKey:@"AQXErrorPanelHeight"];
            v = cv ? [ud floatForKey:@"AQXErrorPanelHeight"] : 200.0f;
            if (v < 110.0f || v > 600.0f) v = 200.0f;
            errorPanelHeight = v;
        }
    }
    texLog = [@"" retain];
    enginePath = [engine copy];
    texmfRoot = [texmf copy];
    window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(80, 60, 980, 680)
                  styleMask:(NSTitledWindowMask | NSClosableWindowMask |
                             NSMiniaturizableWindowMask | NSResizableWindowMask)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [window setTitle:@"AquaTeX"];
    [window setDelegate:self];
    [self buildContent];
    completion = [[AQXCompletionController alloc] initWithTextView:textView
                                                             window:window];
    [completion setCompletionDelay:completionDelaySeconds];
    errorPanel = [[AQXErrorPanel alloc] initWithTarget:self
                                            jumpAction:@selector(jumpToLineNumber:)];
    [errorPanel setFrame:NSMakeRect(0, 0, 980, errorPanelHeight)];
    packagePanel = [[AQXPackagePanel alloc] initWithFrame:NSMakeRect(0, 0, 980, 160)
                                                    target:self
                                                 texmfRoot:texmfRoot];
    [errorPanel setPackagesView:packagePanel];
    [[window contentView] addSubview:errorPanel];
    panelDivider = [[AQXPanelDividerView alloc]
        initWithFrame:NSMakeRect(0, 0, 980, 0)];
    [(AQXPanelDividerView *)panelDivider setTarget:self];
    [[window contentView] addSubview:panelDivider];
    [self layoutViews];
    compileLock = [[NSConditionLock alloc] initWithCondition:0];
    compileDoneLock = [[NSConditionLock alloc] initWithCondition:0];
    compileJob = nil;
    compileStop = NO;
    compileWorkerStarted = YES;
    [NSThread detachNewThreadSelector:@selector(compileWorkerMain:)
                             toTarget:self
                           withObject:nil];
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (debounceTimer) [debounceTimer invalidate];
    if (highlightTimer) [highlightTimer invalidate];
    if (formatWaitTimer) [formatWaitTimer invalidate];
    [formatWaitReason release];
    if (window) [window setDelegate:nil];
    [completion release];
    [errorPanel release];
    [packagePanel release];
    [prefsController release];
    [texErrors release];
    [texLog release];
    [window release];
    [lineRuler release];
    [textView release];
    [editorScroll release];
    if (previewView) {
        [previewView setDelegate:nil];
        [previewView shutdown];
    }
    [previewView release];
    [splitView release];
    [statusField release];
    [compileIndicator release];
    [markerGutter release];
    [panelDivider release];
    [pageField release];
    [pageTotalLabel release];
    [pagePrevButton release];
    [pageNextButton release];
    [statusBar release];
    [filePath release];
    [enginePath release];
    [texmfRoot release];
    [statusText release];
    [editorFontName release];
    if (compileJob) { [compileJob release]; compileJob = nil; }
    [toolbar release];
    [compileLock release];
    [compileDoneLock release];
    [super dealloc];
}

- (void)buildContent
{
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 980, 680)];
    NSFont *font;
    [window setContentView:content];
    [content release];

    splitView = [[AQXSplitView alloc] initWithFrame:NSMakeRect(0, 22, 980, 658)];
    [splitView setVertical:YES];
    [splitView setIsPaneSplitter:YES];
    [splitView setDelegate:self];

    editorScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 390, 658)];
    [editorScroll setHasVerticalScroller:YES];
    editorScrollerShown = YES;
    [editorScroll setHasHorizontalScroller:NO];
    [editorScroll setBorderType:NSNoBorder];
    [editorScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    textView = [[AQXEditorTextView alloc] initWithFrame:NSMakeRect(0, 0, 390, 658)];
    font = [NSFont fontWithName:editorFontName size:editorFontSize];
    if (!font) font = [NSFont userFixedPitchFontOfSize:editorFontSize];
    if (!font) font = [NSFont userFixedPitchFontOfSize:11.0f];
    if (font) [textView setEditorFont:font];
    [textView setEditable:YES];
    [textView setSelectable:YES];
    [textView setRichText:NO];
    [textView setImportsGraphics:NO];
    [textView setAllowsUndo:YES];
    [textView setContinuousSpellCheckingEnabled:NO];
    [textView setSmartInsertDeleteEnabled:NO];
    [textView setVerticallyResizable:YES];
    [textView setHorizontallyResizable:NO];
    [textView setMinSize:NSMakeSize(0, 0)];
    [textView setMaxSize:NSMakeSize(1000000.0f, 1000000.0f)];
    [[textView textContainer] setWidthTracksTextView:YES];
    [editorScroll setDocumentView:textView];
    [textView setDelegate:self];
    [textView setIndentWidth:indentWidth];
    [textView setEditorLineSpacing:editorLineSpacing];
    [self applyEditorWrapConfiguration];

    lineRuler = [[AQXLineNumberRulerView alloc] initWithTextView:textView
                                                      scrollView:editorScroll];
    [editorScroll setHasVerticalRuler:YES];
    [editorScroll setRulersVisible:YES];
    [editorScroll setVerticalRulerView:lineRuler];
    [[editorScroll contentView] setPostsBoundsChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(editorBoundsDidChange:)
               name:NSViewBoundsDidChangeNotification
             object:[editorScroll contentView]];

    previewView = [[AQXPreviewView alloc] initWithFrame:NSMakeRect(391, 0, 589, 658)];
    [previewView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [previewView setDelegate:self];
    [previewView setCropToContent:
        [[NSUserDefaults standardUserDefaults] boolForKey:@"AQXPreviewCropToContent"]];
    {
        id fw = [[NSUserDefaults standardUserDefaults]
                    objectForKey:@"AQXPreviewCropFitWidth"];
        [previewView setCropFitWidth:(fw == nil ? YES : [fw boolValue])];
    }

    [splitView addSubview:editorScroll];
    [splitView addSubview:previewView];
    [splitView adjustSubviews];
    [content addSubview:splitView];
    markerGutter = [[AQXMarkerGutterView alloc]
        initWithFrame:NSMakeRect(968, 22, 12, 658)];
    [content addSubview:markerGutter];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(splitViewDidResizeSubviews:)
               name:NSSplitViewDidResizeSubviewsNotification
             object:splitView];

    statusBar = [[AQXStatusBarView alloc] initWithFrame:NSMakeRect(0, 0, 980, 22)];
    [statusBar setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    statusField = [[AQXStatusField alloc] initWithFrame:NSMakeRect(10, 3, 960, 16)];
    [(AQXStatusField *)statusField setClickTarget:self
                                           action:@selector(statusMessageClicked:)];
    [statusField setEditable:NO];
    [statusField setSelectable:NO];
    [statusField setBordered:NO];
    [statusField setDrawsBackground:NO];
    [[statusField cell] setWraps:NO];
    if ([[statusField cell] respondsToSelector:@selector(setLineBreakMode:)])
        [[statusField cell] setLineBreakMode:NSLineBreakByClipping];
    [statusField setFont:[NSFont systemFontOfSize:11.0f]];
    [statusField setTextColor:[NSColor colorWithCalibratedWhite:0.12f alpha:1.0f]];
    [statusField setStringValue:@"Ready"];
    [statusBar addSubview:statusField];
    compileIndicator = [[AQXStatusIndicatorView alloc]
        initWithFrame:NSMakeRect(9, 4, 14, 14)];
    [statusBar addSubview:compileIndicator];

    pagePrevButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 24, 22)];
    [pagePrevButton setBezelStyle:NSRegularSquareBezelStyle];
    [pagePrevButton setButtonType:NSMomentaryPushInButton];
    [pagePrevButton setBordered:YES];
    [pagePrevButton setTitle:@""];
    [pagePrevButton setImage:aqx_page_arrow_image(YES)];
    [pagePrevButton setImagePosition:NSImageOnly];
    [pagePrevButton setTarget:self];
    [pagePrevButton setAction:@selector(pagePrevClicked:)];
    [pagePrevButton setToolTip:@"Previous page"];
    [statusBar addSubview:pagePrevButton];

    pageField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 40, 22)];
    [pageField setEditable:YES];
    [pageField setSelectable:YES];
    [pageField setBordered:YES];
    [pageField setBezeled:YES];
    [pageField setDrawsBackground:YES];
    [pageField setBackgroundColor:[NSColor whiteColor]];
    [pageField setAlignment:NSCenterTextAlignment];
    [pageField setFont:[NSFont systemFontOfSize:11.0f]];
    [pageField setTarget:self];
    [pageField setAction:@selector(pageFieldAction:)];
    [statusBar addSubview:pageField];

    pageNextButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 24, 22)];
    [pageNextButton setBezelStyle:NSRegularSquareBezelStyle];
    [pageNextButton setButtonType:NSMomentaryPushInButton];
    [pageNextButton setBordered:YES];
    [pageNextButton setTitle:@""];
    [pageNextButton setImage:aqx_page_arrow_image(NO)];
    [pageNextButton setImagePosition:NSImageOnly];
    [pageNextButton setTarget:self];
    [pageNextButton setAction:@selector(pageNextClicked:)];
    [pageNextButton setToolTip:@"Next page"];
    [statusBar addSubview:pageNextButton];

    pageTotalLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 3, 34, 16)];
    [pageTotalLabel setEditable:NO];
    [pageTotalLabel setSelectable:NO];
    [pageTotalLabel setBordered:NO];
    [pageTotalLabel setDrawsBackground:NO];
    [pageTotalLabel setFont:[NSFont systemFontOfSize:11.0f]];
    [pageTotalLabel setAlignment:NSRightTextAlignment];
    [pageTotalLabel setTextColor:[NSColor colorWithCalibratedWhite:0.12f
                                                             alpha:1.0f]];
    [pageTotalLabel setStringValue:@""];
    [statusBar addSubview:pageTotalLabel];

    [content addSubview:statusBar];
    [self buildToolbar];
    [self updatePageControls];
    [self updateCompileIndicator];
}

- (void)layoutViews
{
    NSView *content;
    NSRect b;
    float statusH = 22.0f;
    float panelH = errorPanelVisible ? 200.0f : 0.0f;
    float splitH;
    float gutterW = synctexEnabled ? 12.0f : 0.0f;
    float dividerH = errorPanelVisible ? 6.0f : 0.0f;
    if (!window) return;
    content = [window contentView];
    b = [content bounds];
    if (errorPanelVisible) {
        float maxH = b.size.height - statusH - dividerH - 140.0f;
        if (maxH < 110.0f) maxH = 110.0f;
        if (errorPanelHeight < 110.0f) errorPanelHeight = 110.0f;
        if (errorPanelHeight > maxH) errorPanelHeight = maxH;
        panelH = errorPanelHeight;
    }
    splitH = b.size.height - statusH - panelH - dividerH;
    if (splitH < 0.0f) splitH = 0.0f;
    [splitView setFrame:NSMakeRect(0, statusH + panelH + dividerH,
                                   b.size.width - gutterW, splitH)];
    [splitView adjustSubviews];
    if (markerGutter) {
        [markerGutter setFrame:NSMakeRect(b.size.width - gutterW,
                                          statusH + panelH + dividerH,
                                          gutterW, splitH)];
        [markerGutter setNeedsDisplay:YES];
    }
    [self syncEditorWidth];
    if (errorPanel)
        [errorPanel setFrame:NSMakeRect(0, statusH, b.size.width, panelH)];
    if (panelDivider) {
        [panelDivider setFrame:NSMakeRect(0, statusH + panelH,
                                          b.size.width, dividerH)];
        [panelDivider setNeedsDisplay:YES];
    }
    if (statusBar)
        [statusBar setFrame:NSMakeRect(0, 0, b.size.width, statusH)];
    [self layoutStatusBarItems];
    [self updateEditorScrollerVisibility];
}

- (void)layoutStatusBarItems
{
    NSRect b;
    NSString *lab;
    NSSize sz;
    float statusH = 22.0f;
    float right, labelW, labelX, gap, btnW, fieldW, nextX, fieldX, prevX;
    if (!statusBar) return;
    b = [statusBar bounds];
    statusH = b.size.height;
    right = b.size.width - 7.0f;
    lab = [pageTotalLabel stringValue];
    labelW = 10.0f;
    if (lab && [lab length]) {
        sz = [lab sizeWithAttributes:[NSDictionary dictionaryWithObject:
                [pageTotalLabel font] forKey:NSFontAttributeName]];
        labelW = (float)((int)(sz.width + 0.99f)) + 6.0f;
    }
    gap = 2.0f; btnW = 24.0f; fieldW = 40.0f;
    labelX = right - labelW;
    nextX = labelX - gap - btnW;
    fieldX = nextX - fieldW;
    prevX = fieldX - btnW;
    [pageTotalLabel setFrame:NSMakeRect(labelX, 3.0f, labelW,
                                        statusH - 6.0f)];
    [pageNextButton setFrame:NSMakeRect(nextX, 0.0f, btnW, statusH)];
    [pageField setFrame:NSMakeRect(fieldX, 0.0f, fieldW, statusH)];
    [pagePrevButton setFrame:NSMakeRect(prevX, 0.0f, btnW, statusH)];
    [statusField setFrame:NSMakeRect(28.0f, 3.0f,
                                     prevX - 36.0f, statusH - 6.0f)];
    if (statusText) {
        [self updateStatusFieldText];
        [self updateStatusTooltip];
    }
    /* Tiger does not reliably repaint the exposed strip when page controls
       change frames from the empty pre-preview layout to the final one;
       invalidate the whole bar and each control so no stale field/button
       pixels remain behind the arrows. */
    [statusBar setNeedsDisplay:YES];
    [pagePrevButton setNeedsDisplay:YES];
    [pageNextButton setNeedsDisplay:YES];
    [pageField setNeedsDisplay:YES];
    [pageTotalLabel setNeedsDisplay:YES];
}

- (void)panelDividerDragDelta:(float)dy
{
    NSRect cb;
    float maxH;
    if (!errorPanelVisible || !window) return;
    errorPanelHeight += dy;
    cb = [[window contentView] bounds];
    maxH = cb.size.height - 22.0f - 6.0f - 140.0f;
    if (maxH < 110.0f) maxH = 110.0f;
    if (errorPanelHeight < 110.0f) errorPanelHeight = 110.0f;
    if (errorPanelHeight > maxH) errorPanelHeight = maxH;
    [self layoutViews];
    [self refreshEditorDecorations];
}

- (void)panelDividerDragEnded
{
    [[NSUserDefaults standardUserDefaults] setFloat:errorPanelHeight
                                             forKey:@"AQXErrorPanelHeight"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)applyEditorWrapConfiguration
{
    if (!editorScroll || !textView) return;
    [editorScroll setHasHorizontalScroller:!wrapLines];
    [textView setVerticallyResizable:YES];
    [textView setMinSize:NSMakeSize(0.0f, 0.0f)];
    [textView setMaxSize:NSMakeSize(1000000.0f, 1000000.0f)];
    if (wrapLines) {
        [textView setHorizontallyResizable:NO];
        [[textView textContainer] setWidthTracksTextView:YES];
    } else {
        [[textView textContainer] setWidthTracksTextView:NO];
        [[textView textContainer] setContainerSize:NSMakeSize(1000000.0f,
                                                              1000000.0f)];
        [textView setHorizontallyResizable:YES];
    }
    [textView setEditorWrapsLines:wrapLines font:[textView font]];
    [self syncEditorWidth];
    [self updateEditorScrollerVisibility];
    [textView setNeedsDisplay:YES];
}

- (void)syncEditorWidth
{
    NSSize cs;
    NSRect frame;
    NSTextContainer *tc;
    if (!editorScroll || !textView) return;
    cs = [[editorScroll contentView] bounds].size;
    if (cs.width < 1.0f) cs.width = 390.0f;
    frame = [textView frame];
    tc = [textView textContainer];
    if (wrapLines) {
        float insetW = [textView textContainerInset].width;
        float cw = cs.width - 2.0f * insetW;
        if (cw < 1.0f) cw = 1.0f;
        [tc setWidthTracksTextView:YES];
        [tc setContainerSize:NSMakeSize(cw, 1000000.0f)];
        if (frame.size.width != cs.width) {
            frame.size.width = cs.width;
            [textView setFrameSize:frame.size];
        } else {
            [textView setNeedsDisplay:YES];
        }
    } else {
        if (frame.size.width < cs.width) {
            frame.size.width = cs.width;
            [textView setFrameSize:frame.size];
        }
    }
}

- (BOOL)editorNeedsVerticalScroller
{
    NSLayoutManager *lm;
    NSTextContainer *tc;
    NSRect used;
    float contentH, visH;
    if (!editorScroll || !textView) return NO;
    lm = [textView layoutManager];
    tc = [textView textContainer];
    if (!lm || !tc) return NO;
    [lm glyphRangeForTextContainer:tc];
    used = [lm usedRectForTextContainer:tc];
    contentH = used.size.height +
               2.0f * [textView textContainerInset].height + 2.0f;
    visH = [[editorScroll contentView] bounds].size.height;
    return contentH > visH + 0.5f;
}

- (void)updateEditorScrollerVisibility
{
    int guard;
    if (!editorScroll || !textView) return;
    for (guard = 0; guard < 2; guard++) {
        BOOL need = [self editorNeedsVerticalScroller];
        if (need == editorScrollerShown) break;
        editorScrollerShown = need;
        [editorScroll setHasVerticalScroller:need];
        [self syncEditorWidth];
    }
}

- (float)splitView:(NSSplitView *)sender
    constrainMinCoordinate:(float)proposedMin
               ofSubviewAt:(int)offset
{
    float minEditor = 210.0f;
    (void)sender;
    if (offset == 0 && proposedMin < minEditor) return minEditor;
    return proposedMin;
}

- (float)splitView:(NSSplitView *)sender
    constrainMaxCoordinate:(float)proposedMax
               ofSubviewAt:(int)offset
{
    float maxPos;
    (void)offset;
    maxPos = [sender bounds].size.width - [sender dividerThickness] - 160.0f;
    if (maxPos < 210.0f) maxPos = 210.0f;
    if (proposedMax > maxPos) return maxPos;
    return proposedMax;
}

- (void)splitViewDidResizeSubviews:(NSNotification *)notification
{
    (void)notification;
    if (inSplitResize) return;
    inSplitResize = YES;
    [self syncEditorWidth];
    [self updateEditorScrollerVisibility];
    if (lineRuler) [lineRuler setNeedsDisplay:YES];
    [self refreshEditorDecorations];
    inSplitResize = NO;
}

- (void)toggleWrapLines:(id)sender
{
    BOOL oldLoading = loading;
    (void)sender;
    wrapLines = !wrapLines;
    [[NSUserDefaults standardUserDefaults] setBool:wrapLines
                                             forKey:@"AQXWrapLines"];
    loading = YES;
    [self applyEditorWrapConfiguration];
    loading = oldLoading;
    [self refreshEditorDecorations];
    [self setStatus:wrapLines ? @"Line wrapping on" : @"Line wrapping off"];
}

- (void)setIndentWidthTo:(int)w
{
    BOOL oldLoading = loading;
    indentWidth = w;
    [[NSUserDefaults standardUserDefaults] setInteger:w forKey:@"AQXIndentWidth"];
    loading = YES;
    [textView setIndentWidth:w];
    [self applyEditorWrapConfiguration];
    loading = oldLoading;
    [self refreshEditorDecorations];
    [self setStatus:[NSString stringWithFormat:@"Indent width: %d spaces", w]];
}

- (void)setIndentWidth2:(id)sender { (void)sender; [self setIndentWidthTo:2]; }
- (void)setIndentWidth4:(id)sender { (void)sender; [self setIndentWidthTo:4]; }
- (void)setIndentWidth8:(id)sender { (void)sender; [self setIndentWidthTo:8]; }

- (void)applyPreferences
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *fname = [ud stringForKey:@"AQXFontName"];
    float fs = [ud floatForKey:@"AQXFontSize"];
    int ls = [ud integerForKey:@"AQXLineSpacing"];
    int iw = [ud integerForKey:@"AQXIndentWidth"];
    id wrapObj = [ud objectForKey:@"AQXWrapLines"];
    NSFont *font;
    BOOL oldLoading = loading;

    if (!fname || ![fname length]) fname = @"Monaco";
    if (fs < 9.0f || fs > 72.0f) fs = 11.0f;
    if (ls < 0) ls = 0; if (ls > 24) ls = 24;
    if (iw != 2 && iw != 4 && iw != 8) iw = 4;

    [editorFontName release];
    editorFontName = [fname copy];
    editorFontSize = fs;
    editorLineSpacing = (float)ls;
    indentWidth = iw;
    wrapLines = (wrapObj == nil) ? YES : [ud boolForKey:@"AQXWrapLines"];
    {
        id v = [ud objectForKey:@"AQXIdleDebounceSeconds"];
        float d = v ? [ud floatForKey:@"AQXIdleDebounceSeconds"] :
                      (float)AQX_DEBOUNCE_SECONDS;
        if (d < 0.0f || d > 5.0f) d = (float)AQX_DEBOUNCE_SECONDS;
        idleDebounceSeconds = d;
        v = [ud objectForKey:@"AQXTypingDebounceSeconds"];
        d = v ? [ud floatForKey:@"AQXTypingDebounceSeconds"] :
                (float)AQX_TYPING_DEBOUNCE_SECONDS;
        if (d < 0.0f || d > 5.0f) d = (float)AQX_TYPING_DEBOUNCE_SECONDS;
        typingDebounceSeconds = d;
        v = [ud objectForKey:@"AQXCompletionDelaySeconds"];
        d = v ? [ud floatForKey:@"AQXCompletionDelaySeconds"] : 0.12f;
        if (d < 0.0f || d > 5.0f) d = 0.12f;
        completionDelaySeconds = d;
    }
    if (completion) [completion setCompletionDelay:completionDelaySeconds];
    {
        float thickness = aqx_preview_text_thickness();
        aqx_xdv_set_text_thickness(thickness);
        if (thickness != previewTextThickness) {
            previewTextThickness = thickness;
            if (previewView) [previewView refreshRendering];
        }
    }

    font = [NSFont fontWithName:editorFontName size:editorFontSize];
    if (!font) font = [NSFont userFixedPitchFontOfSize:editorFontSize];
    if (!font) font = [NSFont userFixedPitchFontOfSize:11.0f];
    loading = YES;
    if (font) [textView setEditorFont:font];
    [textView setIndentWidth:indentWidth];
    [textView setEditorLineSpacing:editorLineSpacing];
    [self applyEditorWrapConfiguration];
    loading = oldLoading;
    [self refreshEditorDecorations];
    [self setStatus:@"Settings applied"];
}

- (void)preferencesCanceled
{
    [self applyPreferences];
    [self setStatus:@"Settings unchanged"];
}

- (int)installedPackageCount
{
    return packagePanel ? [packagePanel installedPackageCount] : 0;
}

- (BOOL)resetInstalledPackages
{
    if (!packagePanel || ![packagePanel resetInstalledPackages]) return NO;
    aqx_log("resetInstalledPackages ok");
    [self setStatus:@"Installed packages reset to default"];
    return YES;
}

- (void)showPreferences:(id)sender
{
    (void)sender;
    if (!prefsController)
        prefsController = [[AQXPreferencesController alloc] initWithController:self];
    [prefsController showPreferences:nil];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL a = [item action];
    if (a == @selector(toggleWrapLines:)) {
        [item setState:(wrapLines ? NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(setIndentWidth2:)) {
        [item setState:(indentWidth == 2 ? NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(setIndentWidth4:)) {
        [item setState:(indentWidth == 4 ? NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(setIndentWidth8:)) {
        [item setState:(indentWidth == 8 ? NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(toggleCropToContent:)) {
        [item setState:((previewView && [previewView cropToContent]) ?
                        NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(toggleSyncTeX:)) {
        [item setState:(synctexEnabled ? NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(toggleCropFitWidth:)) {
        [item setState:((previewView && [previewView cropFitWidth]) ?
                        NSOnState : NSOffState)];
        return YES;
    }
    if (a == @selector(toggleLivePreview:)) {
        [item setState:(livePreviewEnabled ? NSOnState : NSOffState)];
        return YES;
    }
    return YES;
}

- (void)windowDidResize:(NSNotification *)notification
{
    (void)notification;
    [self layoutViews];
    [self refreshEditorDecorations];
}

- (void)shutdown
{
    if (debounceTimer) {
        [debounceTimer invalidate];
        debounceTimer = nil;
    }
    if (highlightTimer) {
        [highlightTimer invalidate];
        highlightTimer = nil;
    }
    if (syncTimer) {
        [syncTimer invalidate];
        syncTimer = nil;
    }
    [self stopFormatWaitTimer];
    if (errorPanel) [errorPanel shutdownTerminal];
    if (completion) [completion closePopup];
    if (previewView) {
        [previewView setDelegate:nil];
        [previewView shutdown];
    }
    if (compileWorkerStarted) {
        [compileLock lock];
        compileStop = YES;
        [compileLock unlockWithCondition:1];
        /* Abort any in-flight engine so the worker returns promptly, then
           wait for it before freeing the cached compile session. */
        aqx_compile_abort_engines();
        [compileDoneLock lockWhenCondition:1];
        [compileDoneLock unlock];
        compileWorkerStarted = NO;
    }
    aqx_compile_shutdown();
}

- (BOOL)windowShouldClose:(NSWindow *)sender
{
    (void)sender;
    if (!dirty) return YES;
    if (closeSheetActive) return NO;
    closeSheetActive = YES;
    NSBeginAlertSheet(@"Save changes before closing?",
                      @"Save", @"Cancel", @"Don't Save",
                      window, self,
                      @selector(closeSheetDidEnd:returnCode:contextInfo:),
                      NULL, NULL,
                      @"The document has unsaved changes. Do you want to save them before closing?");
    return NO;
}

- (void)closeSheetDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
             contextInfo:(void *)contextInfo
{
    (void)sheet;
    (void)contextInfo;
    if (!closeSheetActive) return;
    closeSheetActive = NO;
    if (returnCode == NSAlertDefaultReturn) {
        [self saveDocument:nil];
        if (!dirty)
            [self performSelector:@selector(closeWindowAfterSheet)
                       withObject:nil afterDelay:0.0];
    } else if (returnCode == NSAlertOtherReturn) {
        /* Don't Save: close without prompting again. */
        dirty = NO;
        [self updateTitle];
        [self performSelector:@selector(closeWindowAfterSheet)
                   withObject:nil afterDelay:0.0];
    }
}

- (void)closeWindowAfterSheet
{
    if (window) [window performClose:nil];
}

- (void)windowWillClose:(NSNotification *)notification
{
    (void)notification;
    closeSheetActive = NO;
    [self shutdown];
}

- (void)showWindow
{
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeFirstResponder:textView];
}

- (NSWindow *)window
{
    return window;
}

- (BOOL)isDirty
{
    return dirty;
}

- (void)updateTitle
{
    NSString *name;
    if (untitled)
        name = @"Untitled.tex";
    else {
        name = [filePath lastPathComponent];
        if (!name || ![name length]) name = @"Untitled.tex";
    }
    [window setTitle:[NSString stringWithFormat:@"AquaTeX - %@", name]];
    if (!untitled) [window setRepresentedFilename:filePath];
    [window setDocumentEdited:dirty];
}

- (void)setStatus:(NSString *)s
{
    if (!s) s = @"";
    [statusText release];
    statusText = [s copy];
    [self updateStatusFieldText];
    [self updateStatusTooltip];
    [self updateCompileIndicator];
}

- (void)updateStatusFieldText
{
    NSString *display;
    float width;
    if (!statusField || !statusText) return;
    width = [statusField bounds].size.width - 4.0f;
    display = aqx_fit_status_text(statusText, [statusField font], width);
    if (!display) display = @"";
    if (![[statusField stringValue] isEqualToString:display])
        [statusField setStringValue:display];
}

- (void)updateStatusTooltip
{
    NSString *shown;
    BOOL truncated = NO;
    if (!statusField) return;
    shown = [statusField stringValue];
    if (statusText && shown && ![shown isEqualToString:statusText])
        truncated = YES;
    if (texErrors && [texErrors count] > 0) {
        if (truncated && [statusText length])
            [statusField setToolTip:[NSString stringWithFormat:
                @"%@\nClick to show TeX errors", statusText]];
        else
            [statusField setToolTip:@"Click to show TeX errors"];
    } else if (truncated) {
        [statusField setToolTip:statusText];
    } else {
        [statusField setToolTip:nil];
    }
}

- (void)statusMessageClicked:(id)sender
{
    (void)sender;
    if (!texErrors || [texErrors count] == 0 || !errorPanel) return;
    if (!errorPanelVisible || [errorPanel mode] != 0) {
        [self setErrorPanelVisible:YES];
        [errorPanel setErrors:texErrors];
        [errorPanel setLog:texLog];
        [errorPanel setMode:0];
    }
}

- (void)scheduleCompile
{
    /* A timer is already pending; debounceFired checks lastEditTime and
       reschedules for the remaining delay, avoiding per-keystroke timer churn.
       Follow-up compiles after a busy compile also schedule only the rest of
       the idle delay instead of waiting a fresh full interval. */
    double elapsed, delay, base;
    if (!livePreviewEnabled) {
        if (debounceTimer) {
            [debounceTimer invalidate];
            debounceTimer = nil;
        }
        if (!statusText ||
            ![statusText isEqualToString:
                @"Live preview paused - press Recompile"])
            [self setStatus:@"Live preview paused - press Recompile"];
        [self updateCompileIndicator];
        return;
    }
    if (debounceTimer) return;
    elapsed = aqx_now_seconds() - lastEditTime;
    base = (double)aqx_effective_compile_delay(typingBurst ? 1 : 0,
                                idleDebounceSeconds, typingDebounceSeconds,
                                (float)lastCompileDurationSeconds,
                                lastEditGapSeconds);
    delay = base - elapsed;
    if (delay < 0.01) delay = 0.01;
    debounceTimer = [NSTimer scheduledTimerWithTimeInterval:delay
                                                    target:self
                                                  selector:@selector(debounceFired:)
                                                  userInfo:nil
                                                   repeats:NO];
    [self updateCompileIndicator];
}

- (void)debounceFired:(NSTimer *)timer
{
    double elapsed, target, wait;
    (void)timer;
    debounceTimer = nil;
    if (!livePreviewEnabled) {
        [self updateCompileIndicator];
        return;
    }
    elapsed = aqx_now_seconds() - lastEditTime;
    target = (double)aqx_effective_compile_delay(typingBurst ? 1 : 0,
                                idleDebounceSeconds, typingDebounceSeconds,
                                (float)lastCompileDurationSeconds,
                                lastEditGapSeconds);
    if (elapsed < target - 0.005) {
        wait = target - elapsed;
        if (wait < 0.01) wait = 0.01;
        debounceTimer = [NSTimer scheduledTimerWithTimeInterval:wait
                                                         target:self
                                                       selector:@selector(debounceFired:)
                                                       userInfo:nil
                                                        repeats:NO];
        [self updateCompileIndicator];
        return;
    }
    [self requestCompile];
}

- (void)scheduleHighlight
{
    if (loading) return;
    if (!highlightTimer) {
        highlightTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                          target:self
                                                        selector:@selector(highlightTimerFired:)
                                                        userInfo:nil
                                                         repeats:NO];
    }
}

- (void)highlightTimerFired:(NSTimer *)timer
{
    (void)timer;
    highlightTimer = nil;
    if (!loading) {
        [self updateEditorScrollerVisibility];
        [self refreshEditorDecorations];
        if (pendingCaretScroll && textView) {
            pendingCaretScroll = NO;
            [textView scrollRangeToVisible:[textView selectedRange]];
        }
    }
}

- (void)compileDocument:(id)sender
{
    (void)sender;
    if (debounceTimer) {
        [debounceTimer invalidate];
        debounceTimer = nil;
    }
    typingBurst = NO;
    lastEditGapSeconds = 0.0f;
    lastEditTime = aqx_now_seconds();
    [self requestCompile];
}

- (void)requestCompile
{
    AQXCompileJob *job;
    NSString *source;
    aqx_log("requestCompile compiling=%d needs=%d editSerial=%lu",
            compiling, needsRecompile, editSerial);
    if (syncTimer) {
        [syncTimer invalidate];
        syncTimer = nil;
    }
    if (compiling) {
        needsRecompile = YES;
        return;
    }
    if (!filePath || ![filePath length]) return;
    source = [textView string];
    job = [[AQXCompileJob alloc] initWithPath:filePath sourceText:source
                                       engine:enginePath texmf:texmfRoot];
    job->editSerial = editSerial;
    job->wantSync = synctexEnabled;
    compiling = YES;
    needsRecompile = NO;
    awaitingPreviewStatus = NO;
    compileStartTime = aqx_now_seconds();
    [self stopFormatWaitTimer];
    {
        char reason[160];
        BOOL showFormatSheet = NO;
        if (!aqx_format_cache_prepare([enginePath UTF8String],
                                      [texmfRoot UTF8String],
                                      [aqx_format_state_path() UTF8String],
                                      reason, sizeof(reason))) {
            showFormatSheet = YES;
            aqx_compile_request_reload();
            formatWaitStart = aqx_now_seconds();
            [formatWaitReason release];
            formatWaitReason = [[NSString stringWithUTF8String:reason] copy];
            if (formatWaitReason &&
                [formatWaitReason rangeOfString:@"first run"].location != NSNotFound)
                [self setStatus:@"Building TeX format cache (first run; may take several minutes)..."];
            else
                [self setStatus:[NSString stringWithFormat:
                    @"Rebuilding TeX format cache (%@)...",
                    formatWaitReason ? formatWaitReason : @"changed"]];
            formatWaitTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                               target:self
                                                             selector:@selector(formatWaitTick:)
                                                             userInfo:nil
                                                              repeats:YES];
            [[NSRunLoop currentRunLoop] addTimer:formatWaitTimer
                                         forMode:NSModalPanelRunLoopMode];
            [[NSRunLoop currentRunLoop] addTimer:formatWaitTimer
                                         forMode:NSEventTrackingRunLoopMode];
        } else {
            [self setStatus:@"Compiling..."];
        }
        [compileLock lock];
        [compileJob release];
        compileJob = [job retain];
        [compileLock unlockWithCondition:1];
        [job release];
        [self updateCompileIndicator];
        (void)showFormatSheet;
    }
}

- (void)compileWorkerMain:(id)unused
{
    NSAutoreleasePool *outer = [[NSAutoreleasePool alloc] init];
    (void)unused;
    AQXLowerCurrentThreadPriority();
    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        AQXCompileJob *job;
        [compileLock lockWhenCondition:1];
        if (compileStop) {
            [compileLock unlockWithCondition:0];
            [pool release];
            break;
        }
        job = [compileJob retain];
        [compileJob release];
        compileJob = nil;
        [compileLock unlockWithCondition:0];
        [self runCompileJob:job];
        [job release];
        [pool release];
    }
    [compileDoneLock lock];
    [compileDoneLock unlockWithCondition:1];
    [outer release];
}

- (void)runCompileJob:(AQXCompileJob *)job
{
    aqx_compile_result r;
    AQXCompileOutcome *out = [[AQXCompileOutcome alloc] init];
    NSData *sourceData;
    const char *cgPath = [job->path UTF8String];
    int rc;

    BOOL compiledOk = NO;
    sourceData = [job->sourceText dataUsingEncoding:NSUTF8StringEncoding];
    if (!sourceData) sourceData = [NSData data];
    rc = aqx_compile_preview([job->engine UTF8String], cgPath, cgPath,
                         (const unsigned char *)[sourceData bytes],
                         (size_t)[sourceData length],
                         [job->texmf UTF8String], &r);
    out->exitCode = r.exit_code;
    out->texScale = r.tex_scale;
    out->editSerial = job->editSerial;
    if (rc == 0 && r.ok && r.xdv && r.xdv_len > 0) {
        out->ok = YES;
        compiledOk = YES;
        out->xdv = [[NSData alloc] initWithBytes:r.xdv length:r.xdv_len];
    } else {
        out->ok = NO;
        if (r.error) {
            out->message = [[NSString alloc] initWithUTF8String:r.error];
        } else {
            out->message = [aqx_short_error(r.log, r.log_len, r.exit_code) retain];
        }
    }
    if (r.log && r.log_len > 0) {
        out->log = [[NSString alloc] initWithUTF8String:r.log];
    }
    /* Parse the transcript here on the worker thread rather than in
       compileFinished so the main thread only swaps in the result. */
    out->errors = [aqx_errors_from_log(out->log,
                       out->ok ? nil : out->message) retain];
    aqx_compile_result_free(&r);

    /* Post the preview result first; serialize SyncTeX afterwards only when
       no newer edit arrived while compiling (otherwise the follow-up compile
       owns the session and will fetch it when the user pauses). */
    [self performSelectorOnMainThread:@selector(compileFinished:)
                           withObject:out
                        waitUntilDone:NO];
    [out release];

    if (job->wantSync && compiledOk && editSerial == job->editSerial) {
        aqx_compile_result sr;
        memset(&sr, 0, sizeof(sr));
        if (aqx_compile_fetch_synctex([job->engine UTF8String], cgPath, cgPath,
                                      [job->texmf UTF8String], &sr) == 0 &&
            sr.synctex && sr.synctex_len > 0) {
            AQXSyncOutcome *so = [[AQXSyncOutcome alloc] init];
            so->sync = aqx_sync_new(sr.synctex, sr.synctex_len, sr.tex_scale);
            if (so->sync)
                [self performSelectorOnMainThread:@selector(synctexReady:)
                                       withObject:so
                                    waitUntilDone:NO];
            [so release];
        }
        aqx_compile_result_free(&sr);
    }
}

- (void)stopFormatWaitTimer
{
    if (formatWaitTimer) {
        [formatWaitTimer invalidate];
        formatWaitTimer = nil;
    }
}

- (void)formatWaitTick:(NSTimer *)timer
{
    (void)timer;
    if (!compiling) {
        [self stopFormatWaitTimer];
        return;
    }
    if (formatWaitReason &&
        [formatWaitReason rangeOfString:@"first run"].location != NSNotFound) {
        [self setStatus:[NSString stringWithFormat:
            @"Building TeX format cache (first run; may take several minutes)... %.1f s",
            aqx_now_seconds() - formatWaitStart]];
    } else {
        [self setStatus:[NSString stringWithFormat:
            @"Rebuilding TeX format cache (%@)... %.1f s",
            formatWaitReason ? formatWaitReason : @"changed",
            aqx_now_seconds() - formatWaitStart]];
    }
}

- (void)previewViewDidChangePage:(AQXPreviewView *)view
{
    (void)view;
    [self updatePageControls];
}

- (void)updatePageControls
{
    int n, count;
    if (!pageField || !previewView) return;
    count = [previewView pageCount];
    n = [previewView pageNumber];
    if (count > 0) {
        [pageField setStringValue:[NSString stringWithFormat:@"%d", n]];
        [pageTotalLabel setStringValue:[NSString stringWithFormat:@"of %d",
                                                                   count]];
        [pageField setEnabled:YES];
        /* Keep both pager buttons enabled so Tiger does not render the
           disabled image-only buttons as invisible; setPageIndex clamps. */
        [pagePrevButton setEnabled:YES];
        [pageNextButton setEnabled:YES];
    } else {
        [pageField setStringValue:@""];
        [pageTotalLabel setStringValue:@""];
        [pageField setEnabled:NO];
        [pagePrevButton setEnabled:YES];
        [pageNextButton setEnabled:YES];
    }
    [self layoutStatusBarItems];
    [self updateToolbarState];
}

- (void)updateCompileIndicator
{
    BOOL busy;
    int state;
    if (!compileIndicator) return;
    busy = (compiling || needsRecompile || debounceTimer != nil ||
            awaitingPreviewStatus || loading);
    if (packagePanel && [packagePanel isBusy])
        state = 2; /* yellow while catalog loads or packages install/remove */
    else if (busy)
        state = 1;
    else if (texErrors && [texErrors count] > 0)
        state = 2;
    else
        state = 0;
    [(AQXStatusIndicatorView *)compileIndicator setState:state];
}

- (void)previewViewDidUpdateMarker:(AQXPreviewView *)view
{
    float y;
    if (!markerGutter) return;
    if (!synctexEnabled) {
        [(AQXMarkerGutterView *)markerGutter setMarkerVisible:NO y:0.0f];
        return;
    }
    if ([view getMarkerScreenY:&y]) {
        NSPoint pt = [view convertPoint:NSMakePoint(0.0f, y)
                                 toView:markerGutter];
        [(AQXMarkerGutterView *)markerGutter setMarkerVisible:YES y:pt.y];
    } else {
        [(AQXMarkerGutterView *)markerGutter setMarkerVisible:NO y:0.0f];
    }
}

- (void)previewViewDidLoadPageCount:(int)count error:(NSString *)error
{
    double secs;
    aqx_log("previewViewDidLoadPageCount count=%d awaiting=%d compiling=%d err=%s",
            count, awaitingPreviewStatus, compiling,
            (error ? [error UTF8String] : ""));
    if (!awaitingPreviewStatus || compiling) return;
    awaitingPreviewStatus = NO;
    if (error) {
        [self setStatus:@"Could not parse generated XDV"];
        return;
    }
    secs = aqx_now_seconds() - compileStartTime;
    if (secs < 0.0) secs = 0.0;
    if (count > 0 && texErrors && [texErrors count] > 0)
        [self setStatus:[NSString stringWithFormat:
            @"Preview ready (%.2f s, %d TeX errors)",
            secs, (int)[texErrors count]]];
    else if (count > 0)
        [self setStatus:[NSString stringWithFormat:
            @"Preview ready (%.2f s)", secs]];
    else
        [self setStatus:@"Compiled, but the document has no pages"];
}

- (void)compileFinished:(AQXCompileOutcome *)outcome
{
    double secs;
    aqx_log("compileFinished begin ok=%d errors=%d exit=%d editSerial=%lu current=%lu",
            outcome->ok,
            (outcome->errors ? (int)[outcome->errors count] : -1),
            outcome->exitCode, outcome->editSerial, editSerial);
    [self stopFormatWaitTimer];
    if (aqx_format_cache_files_exist()) {
        aqx_format_cache_commit([enginePath UTF8String],
                                [texmfRoot UTF8String],
                                [aqx_format_state_path() UTF8String]);
    }
    compiling = NO;
    lastCompileDurationSeconds = aqx_now_seconds() - compileStartTime;
    if (lastCompileDurationSeconds < 0.0) lastCompileDurationSeconds = 0.0;
    if (syncTimer) { [syncTimer invalidate]; syncTimer = nil; }
    if (syncState) {
        aqx_sync_free((aqx_sync *)syncState);
        syncState = NULL;
    }
    syncStateStale = YES;
    {
        BOOL stale = (livePreviewEnabled && outcome->editSerial != editSerial);
        if (stale) {
            /* Stale result while the user kept typing: do not flash an old
               preview/error list or redraw the preview under the keyboard. A
               follow-up compile for the latest edit is queued below. */
            awaitingPreviewStatus = NO;
            needsRecompile = YES;
            if (!statusText || ![statusText isEqualToString:@"Compiling..."])
                [self setStatus:@"Compiling..."];
        } else {
        [texLog release];
        texLog = [(outcome->log ? outcome->log : @"") copy];
        if (errorPanel) [errorPanel setLog:texLog];
        if (outcome->ok) {
            NSArray *errs = outcome->errors ? outcome->errors :
                                                [NSArray array];
            BOOL queued;
            int wantPage;
            if ([errs count] > 0)
                [self setErrors:errs];
            else
                [self clearErrors];
            wantPage = [previewView pageNumber] - 1;
            if (wantPage < 0) wantPage = 0;
            aqx_log("compileFinished loading xdv len=%lu",
                    (unsigned long)[outcome->xdv length]);
            queued = [previewView loadXdv:
                        (const unsigned char *)[outcome->xdv bytes]
                                    length:(size_t)[outcome->xdv length]
                                 texmfRoot:[texmfRoot UTF8String]
                                      page:wantPage
                                 hasTarget:NO
                                    target:NSZeroPoint];
            if (queued) {
                awaitingPreviewStatus = YES;
                if (!needsRecompile) [self setStatus:@"Rendering preview..."];
            } else {
                awaitingPreviewStatus = NO;
                [self setStatus:@"Could not parse generated XDV"];
            }
        } else {
            NSString *m = outcome->message ? outcome->message : @"Compile failed";
            NSArray *errs = outcome->errors ? outcome->errors : [NSArray array];
            awaitingPreviewStatus = NO;
            secs = aqx_now_seconds() - compileStartTime;
            if (secs < 0.0) secs = 0.0;
            [self setErrors:errs];
            if ([errs count] > 1)
                [self setStatus:[NSString stringWithFormat:@"%@ (%d errors, %.1f s)",
                                                           m, (int)[errs count], secs]];
            else
                [self setStatus:[NSString stringWithFormat:@"%@ (%.1f s)", m, secs]];
            if (!outcome->ok && packagePanel) {
                char missing[256];
                const char *logp = outcome->log ? [outcome->log UTF8String] : NULL;
                const char *msgp = outcome->message ? [outcome->message UTF8String] : NULL;
                if (aqx_detect_missing_tex_file(logp, missing, sizeof(missing)) ||
                    aqx_detect_missing_tex_file(msgp, missing, sizeof(missing))) {
                    [packagePanel handleMissingStyleFile:
                        [NSString stringWithUTF8String:missing]];
                }
            }
        }
        }
    }
    if (needsRecompile) {
        needsRecompile = NO;
        if (!livePreviewEnabled) {
            [self setStatus:@"Live preview paused - press Recompile"];
        } else {
            double target = (double)aqx_effective_compile_delay(
                typingBurst ? 1 : 0, idleDebounceSeconds, typingDebounceSeconds,
                (float)lastCompileDurationSeconds,
                lastEditGapSeconds);
            if (aqx_now_seconds() - lastEditTime < target - 0.005) {
                /* If the user is still typing, wait for the edit debounce
                   before starting the follow-up compile so a slow warm
                   compile cannot trigger back-to-back rebuilds under the
                   keyboard. */
                [self scheduleCompile];
            } else {
                [self requestCompile];
            }
        }
    } else if (pendingIndexPath) {
        NSString *p = pendingIndexPath;
        pendingIndexPath = nil;
        if (completion) [completion startProjectIndexForPath:p];
        [p release];
    }
    [self updateCompileIndicator];
}

- (void)synctexReady:(AQXSyncOutcome *)so
{
    if (!synctexEnabled) return;
    if (loading || compiling || needsRecompile || debounceTimer) return;
    if (syncTimer) {
        [syncTimer invalidate];
        syncTimer = nil;
    }
    if (syncState) {
        aqx_sync_free((aqx_sync *)syncState);
        syncState = NULL;
    }
    syncState = so->sync;
    so->sync = NULL;
    syncStateStale = NO;
    if (previewView && syncState) [self syncPreviewToCaret];
}

- (void)textDidChange:(NSNotification *)notification
{
    BOOL wasDirty;
    (void)notification;
    if (loading) return;
    editSerial++;
    aqx_log("textDidChange editSerial=%lu len=%lu",
            editSerial, (unsigned long)[[textView string] length]);
    wasDirty = dirty;
    dirty = YES;
    {
        double now = aqx_now_seconds();
        double gap = lastEditTime > 0.0 ? now - lastEditTime : 0.0;
        if (lastEditTime > 0.0 &&
            gap < (double)AQX_TYPING_SESSION_GAP_SECONDS) {
            typingBurst = YES;
            lastEditGapSeconds = (float)gap;
        } else {
            typingBurst = NO;
            lastEditGapSeconds = 0.0f;
        }
        lastEditTime = now;
    }
    if (!wasDirty) [self updateTitle];
    /* Selection notifications already update the current line/ruler.
       Defer syntax highlighting so fast typing does not run a full
       visible-range highlight on every keystroke. */
    pendingCaretScroll = YES;
    [self scheduleHighlight];
    if (completion) [completion textViewDidChange];
    [self scheduleCompile];
    [self updateCompileIndicator];
}

- (void)textViewDidChangeSelection:(NSNotification *)notification
{
    (void)notification;
    [self updateCurrentLine];
    [self scheduleSyncPreview];
    if (completion) [completion selectionDidChange];
}

- (void)editorBoundsDidChange:(NSNotification *)notification
{
    (void)notification;
    /* User scroll/resize invalidates any deferred caret-follow scroll. */
    pendingCaretScroll = NO;
    if (textView) [lineRuler setNeedsDisplay:YES];
    [self scheduleHighlight];
}

- (BOOL)editorTextView:(AQXEditorTextView *)tv handleKeyEvent:(NSEvent *)event
{
    (void)tv;
    if (completion) return [completion handleKeyEvent:event];
    return NO;
}

- (void)refreshEditorDecorations
{
    if (textView) [textView refreshSyntaxHighlighting];
    if (lineRuler) [lineRuler setNeedsDisplay:YES];
}

- (void)updateCurrentLine
{
    int line;
    if (!textView) return;
    line = [textView lineNumberForLocation:[textView selectedRange].location];
    if (lineRuler) [lineRuler setCurrentLine:line];
    [textView refreshCurrentLineHighlight];
}

- (void)scheduleSyncPreview
{
    if (!synctexEnabled) return;
    if (!syncState || syncStateStale || !previewView) return;
    /* While a compile (or the pending edit debounce) is under way the
       compile result will position the preview; do not render stale XDV. */
    if (compiling || needsRecompile || debounceTimer) return;
    if (syncTimer) [syncTimer invalidate];
    syncTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                target:self
                                              selector:@selector(syncTimerFired:)
                                              userInfo:nil
                                               repeats:NO];
}

- (void)syncTimerFired:(NSTimer *)timer
{
    (void)timer;
    syncTimer = nil;
    [self syncPreviewToCaret];
}

- (void)syncPreviewToCaret
{
    NSRange sel;
    int line, page;
    float x = 0.0f, y = 0.0f;
    NSString *name, *source;
    const char *src;
    size_t srcLen;
    if (!synctexEnabled) return;
    if (!syncState || syncStateStale || !previewView || !textView ||
        !filePath) return;
    if (loading) return;
    sel = [textView selectedRange];
    line = [textView lineNumberForLocation:sel.location];
    name = [filePath lastPathComponent];
    page = [previewView pageNumber] - 1;
    if (page < 0) page = 0;
    source = [textView string];
    src = source ? [source UTF8String] : NULL;
    srcLen = src ? strlen(src) : 0;
    if (aqx_sync_forward_source((aqx_sync *)syncState, [name UTF8String],
                                src, srcLen, line, page, &page, &x, &y)) {
        aqx_log("syncPreviewToCaret line=%d -> page=%d x=%.2f y=%.2f",
                line, page, x, y);
        [previewView showPage:page atPagePoint:NSMakePoint(x, y)];
    } else {
        aqx_log("syncPreviewToCaret line=%d no match", line);
    }
}

- (void)loadPath:(NSString *)path
{
    NSString *contents;
    [packagePanel resetForNewDocument];
    loading = YES;
    if (syncTimer) { [syncTimer invalidate]; syncTimer = nil; }
    if (syncState) {
        aqx_sync_free((aqx_sync *)syncState);
        syncState = NULL;
    }
    syncStateStale = YES;
    contents = aqx_read_text_file(path);
    if (!contents) {
        loading = NO;
        NSRunAlertPanel(@"AquaTeX", @"Could not read %@", @"OK", nil, nil, path);
        return;
    }
    [previewView resetViewState];
    [textView setString:contents];
    [textView setSelectedRange:NSMakeRange(0, 0)];
    [textView scrollRangeToVisible:NSMakeRange(0, 0)];
    [filePath release];
    filePath = [path copy];
    if (errorPanel)
        [errorPanel setTerminalWorkingDirectory:
            [path stringByDeletingLastPathComponent]];
    untitled = NO;
    dirty = NO;
    loading = NO;
    [self updateTitle];
    [self clearErrors];
    [lineRuler setCurrentLine:1];
    [self refreshEditorDecorations];
    [self updateEditorScrollerVisibility];
    [self noteRecentFile:path];
    lastCompileDurationSeconds = 0.0;
    lastEditGapSeconds = 0.0f;
    if (pendingIndexPath) [pendingIndexPath release];
    pendingIndexPath = [path copy];
    typingBurst = NO;
    lastEditTime = aqx_now_seconds();
    [self requestCompile];
}

- (void)openPath:(NSString *)path
{
    if (!path || ![path length]) return;
    path = [path stringByStandardizingPath];
    if (![path isAbsolutePath]) {
        path = [[[NSFileManager defaultManager] currentDirectoryPath]
                    stringByAppendingPathComponent:path];
    }
    [self loadPath:path];
}

- (void)newDocument:(id)sender
{
    NSString *tmp;
    (void)sender;
    loading = YES;
    [previewView resetViewState];
    if (syncState) {
        aqx_sync_free((aqx_sync *)syncState);
        syncState = NULL;
    }
    syncStateStale = YES;
    [textView setString:@""];
    loading = NO;
    /* The warm engine opens the root file on disk before the protocol read,
       so an untitled buffer needs a real placeholder file to point at. */
    tmp = [NSString stringWithFormat:@"/tmp/aqx-untitled-%d.tex", (int)getpid()];
    [[NSFileManager defaultManager] createFileAtPath:tmp
                                             contents:[NSData data]
                                           attributes:nil];
    [filePath release];
    filePath = [tmp retain];
    if (errorPanel)
        [errorPanel setTerminalWorkingDirectory:NSHomeDirectory()];
    untitled = YES;
    dirty = NO;
    [self updateTitle];
    [self clearErrors];
    [lineRuler setCurrentLine:1];
    [self refreshEditorDecorations];
    [self updateEditorScrollerVisibility];
    if (pendingIndexPath) [pendingIndexPath release];
    pendingIndexPath = [filePath copy];
    lastCompileDurationSeconds = 0.0;
    lastEditGapSeconds = 0.0f;
    [packagePanel resetForNewDocument];
    [self setStatus:@"New document"];
    [window makeFirstResponder:textView];
}

- (void)openDocument:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    NSArray *types;
    (void)sender;
    types = [NSArray arrayWithObjects:@"tex", @"ltx", @"TeX", nil];
    [panel beginSheetForDirectory:nil file:nil types:types
                   modalForWindow:window
                    modalDelegate:self
                   didEndSelector:@selector(openPanelDidEnd:returnCode:contextInfo:)
                      contextInfo:NULL];
}

- (void)openPanelDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
            contextInfo:(void *)contextInfo
{
    (void)contextInfo;
    if (returnCode == NSOKButton) {
        NSOpenPanel *panel = (NSOpenPanel *)sheet;
        NSArray *files = [panel filenames];
        NSString *p = nil;
        if (files && [files count] > 0) p = [files objectAtIndex:0];
        if (!p) p = [panel filename];
        if (p) [self openPath:p];
    }
}

- (BOOL)writeToPath:(NSString *)path
{
    NSData *data = [[textView string] dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) data = [NSData data];
    if (![data writeToFile:path atomically:YES]) {
        NSRunAlertPanel(@"AquaTeX", @"Could not write %@", @"OK", nil, nil, path);
        return NO;
    }
    [filePath release];
    filePath = [path copy];
    untitled = NO;
    dirty = NO;
    [self updateTitle];
    [self noteRecentFile:path];
    if (completion) [completion startProjectIndexForPath:path];
    return YES;
}

- (void)saveDocument:(id)sender
{
    (void)sender;
    if (untitled || !filePath || ![filePath length]) {
        [self saveDocumentAs:nil];
        return;
    }
    if ([self writeToPath:filePath])
        [self setStatus:@"Saved"];
}

- (void)saveDocumentAs:(id)sender
{
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSString *dir = nil, *name = @"Untitled.tex";
    (void)sender;
    if (!untitled && filePath && ![filePath isEqualToString:@""]) {
        dir = [filePath stringByDeletingLastPathComponent];
        name = [filePath lastPathComponent];
    }
    [panel setRequiredFileType:@"tex"];
    [panel beginSheetForDirectory:dir file:name
                   modalForWindow:window
                    modalDelegate:self
                   didEndSelector:@selector(savePanelDidEnd:returnCode:contextInfo:)
                      contextInfo:NULL];
}

- (void)savePanelDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
            contextInfo:(void *)contextInfo
{
    (void)contextInfo;
    if (returnCode == NSOKButton) {
        NSString *p = [(NSSavePanel *)sheet filename];
        if (p && [self writeToPath:p]) {
            [self setStatus:@"Saved"];
            lastEditTime = aqx_now_seconds();
            [self scheduleCompile];
        }
    }
}

- (NSArray *)recentFiles
{
    id arr = [[NSUserDefaults standardUserDefaults] objectForKey:@"AQXRecentFiles"];
    if ([arr isKindOfClass:[NSArray class]]) return arr;
    return [NSArray array];
}

- (void)noteRecentFile:(NSString *)path
{
    NSMutableArray *list;
    NSString *p;
    NSUserDefaults *d;
    if (!path || ![path length]) return;
    p = [path stringByStandardizingPath];
    if (!p) return;
    d = [NSUserDefaults standardUserDefaults];
    list = [NSMutableArray arrayWithArray:[self recentFiles]];
    {
        unsigned int i = 0;
        while (i < [list count]) {
            NSString *old = [list objectAtIndex:i];
            if ([old isEqualToString:p]) [list removeObjectAtIndex:i];
            else i++;
        }
    }
    [list insertObject:p atIndex:0];
    while ([list count] > 10) [list removeLastObject];
    [d setObject:list forKey:@"AQXRecentFiles"];
    [d synchronize];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"AQXRecentFilesChangedNotification"
                      object:self];
}

- (void)openRecentDocument:(id)sender
{
    int idx = [sender tag];
    NSArray *files = [self recentFiles];
    if (idx >= 0 && idx < (int)[files count]) {
        NSString *p = [files objectAtIndex:idx];
        if ([[NSFileManager defaultManager] fileExistsAtPath:p])
            [self openPath:p];
        else
            [self setStatus:@"Recent file no longer exists"];
    }
}

- (void)clearRecentDocuments:(id)sender
{
    NSUserDefaults *d;
    (void)sender;
    d = [NSUserDefaults standardUserDefaults];
    [d setObject:[NSArray array] forKey:@"AQXRecentFiles"];
    [d synchronize];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"AQXRecentFilesChangedNotification"
                      object:self];
}

- (void)moveCaretToLine:(int)line
{
    NSString *str;
    unsigned int n, i = 0;
    int cur = 1;
    if (!textView || line < 1) return;
    str = [textView string];
    n = [str length];
    while (i < n && cur < line) {
        if ([str characterAtIndex:i] == (unichar)'\n') cur++;
        i++;
    }
    if (cur < line) return;
    [textView setSelectedRange:NSMakeRange(i, 0)];
    [textView scrollRangeToVisible:NSMakeRange(i, 0)];
    [self updateCurrentLine];
}

- (void)syncEditorToPage:(int)page
{
    NSString *docName;
    int line = 0, col = 0;
    if (!textView || !previewView || !synctexEnabled || loading) return;
    if (!syncState || syncStateStale || !filePath) return;
    if (page < 0 || page >= [previewView pageCount]) return;
    docName = [filePath lastPathComponent];
    if (!docName) return;
    if (aqx_sync_page_first_line((aqx_sync *)syncState, page,
                                 [docName UTF8String], &line, &col) &&
        line > 0) {
        /* Prefer a source line that forward SyncTeX places on this page;
           fall through a few continuation lines if the topmost record
           belongs to a paragraph that started on the previous page. */
        int l, found = 0;
        for (l = line; l <= line + 64; l++) {
            int fpage = -1;
            float fx = 0.0f, fy = 0.0f;
            if (aqx_sync_forward((aqx_sync *)syncState,
                                 [docName UTF8String], l, page,
                                 &fpage, &fx, &fy) &&
                fpage == page) {
                line = l;
                found = 1;
                break;
            }
        }
        if (found) [self moveCaretToLine:line];
    }
}

- (void)nextPage:(id)sender
{
    (void)sender;
    [previewView nextPage];
    if ([previewView pageCount] > 0)
        [self syncEditorToPage:[previewView pageNumber] - 1];
    [self updatePageControls];
}

- (void)previousPage:(id)sender
{
    (void)sender;
    [previewView previousPage];
    if ([previewView pageCount] > 0)
        [self syncEditorToPage:[previewView pageNumber] - 1];
    [self updatePageControls];
}

- (void)pagePrevClicked:(id)sender
{
    [self previousPage:sender];
}

- (void)pageNextClicked:(id)sender
{
    [self nextPage:sender];
}

- (void)pageFieldAction:(id)sender
{
    int val, count;
    (void)sender;
    if (!previewView) return;
    count = [previewView pageCount];
    if (count <= 0) { [self updatePageControls]; return; }
    val = [pageField intValue];
    if (val < 1) val = 1;
    if (val > count) val = count;
    if (val - 1 != [previewView pageNumber] - 1) {
        [previewView setPageIndex:val - 1];
        [self syncEditorToPage:val - 1];
    }
    [self updatePageControls];
    if (textView && window) [window makeFirstResponder:textView];
}

- (void)zoomIn:(id)sender { (void)sender; [previewView zoomIn]; }
- (void)zoomOut:(id)sender { (void)sender; [previewView zoomOut]; }
- (void)zoomToFit:(id)sender { (void)sender; [previewView zoomToFit]; }

/* ----------------------------- error list ------------------------------ */

- (void)setErrors:(NSArray *)errors
{
    /* Repeated no-error compiles should not reload the error table or
       re-copy an empty array; AppKit table reloads are expensive on Puma. */
    aqx_log("setErrors count=%d old=%d",
            (errors ? (int)[errors count] : -1),
            (texErrors ? (int)[texErrors count] : -1));
    if ([texErrors count] == 0 && (!errors || [errors count] == 0)) {
        currentErrorIndex = 0;
        if (errorPanel) [errorPanel setErrors:texErrors];
        [self updateStatusTooltip];
        [self updateCompileIndicator];
        return;
    }
    [texErrors release];
    texErrors = errors ? [errors copy] : [[NSArray alloc] init];
    currentErrorIndex = ([texErrors count] > 0) ? -1 : 0;
    if (errorPanel) [errorPanel setErrors:texErrors];
    [self updateStatusTooltip];
    [self updateCompileIndicator];
}

- (void)clearErrors
{
    [self setErrors:nil];
}

- (void)setErrorPanelVisible:(BOOL)visible
{
    if (errorPanelVisible == visible) return;
    errorPanelVisible = visible;
    [self layoutViews];
    [self refreshEditorDecorations];
}

- (void)showErrors:(id)sender
{
    (void)sender;
    if (!errorPanel) return;
    if (errorPanelVisible && [errorPanel mode] == 0) {
        [self setErrorPanelVisible:NO];
        return;
    }
    [self setErrorPanelVisible:YES];
    [errorPanel setErrors:texErrors];
    [errorPanel setLog:texLog];
    [errorPanel setMode:0];
    if (!texErrors || [texErrors count] == 0)
        [self setStatus:@"No TeX errors"];
}

- (void)showBuildLog:(id)sender
{
    (void)sender;
    if (!errorPanel) return;
    if (errorPanelVisible && [errorPanel mode] == 1) {
        [self setErrorPanelVisible:NO];
        return;
    }
    [self setErrorPanelVisible:YES];
    [errorPanel setErrors:texErrors];
    [errorPanel setLog:texLog];
    [errorPanel setMode:1];
}

- (void)showPackages:(id)sender
{
    (void)sender;
    if (!errorPanel || !packagePanel) return;
    /* Toolbox closes the whole tool area from any tab (Errors, Build Log,
       Terminal or Packages); otherwise it opens/switches to Packages. */
    if (errorPanelVisible) {
        [self setErrorPanelVisible:NO];
        [packagePanel setPanelActive:NO];
        return;
    }
    [self setErrorPanelVisible:YES];
    [errorPanel setMode:3];
    [packagePanel setPanelActive:YES];
    [packagePanel activate];
}

- (void)packagePanelRequestsRecompile:(AQXPackagePanel *)panel
{
    (void)panel;
    aqx_compile_request_reload();
    if (filePath && [filePath length]) {
        lastEditTime = aqx_now_seconds();
        [self compileDocument:nil];
    }
}

- (void)packagePanelDidChangePackages:(AQXPackagePanel *)panel
{
    (void)panel;
    aqx_compile_request_reload();
}

- (void)packagePanelBusyChanged:(AQXPackagePanel *)panel
{
    (void)panel;
    [self updateCompileIndicator];
}

- (void)packagePanel:(AQXPackagePanel *)panel statusMessage:(NSString *)msg
{
    (void)panel;
    if (msg) [self setStatus:msg];
}

- (void)errorPanelDidSelectMode:(NSNumber *)mode
{
    if ([mode intValue] == 2) return;
    if ([mode intValue] == 3) {
        if (packagePanel) {
            [packagePanel setPanelActive:YES];
            [packagePanel activate];
        }
        return;
    }
    if (window && textView) [window makeFirstResponder:textView];
}

- (void)selectLine:(int)line
{
    NSString *str;
    unsigned int n, i = 0, start, end;
    int cur = 1;
    if (line < 1 || !textView) return;
    str = [textView string];
    n = [str length];
    while (i < n && cur < line) {
        if ([str characterAtIndex:i] == (unichar)'\n') cur++;
        i++;
    }
    if (cur < line) return;
    start = i;
    end = start;
    while (end < n && [str characterAtIndex:end] != (unichar)'\n') end++;
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:textView];
    [textView setSelectedRange:NSMakeRange(start, end - start)];
    [textView scrollRangeToVisible:NSMakeRange(start, end - start)];
    [self updateCurrentLine];
}

- (void)jumpToLineNumber:(NSNumber *)lineNum
{
    if (!lineNum) return;
    [self selectLine:[lineNum intValue]];
}

- (void)cycleErrorBy:(int)delta
{
    int n, idx, line;
    NSDictionary *item;
    if (!texErrors || [texErrors count] == 0) {
        [self setStatus:@"No TeX errors"];
        return;
    }
    n = (int)[texErrors count];
    idx = currentErrorIndex + delta;
    idx = ((idx % n) + n) % n;
    currentErrorIndex = idx;
    item = [texErrors objectAtIndex:idx];
    line = [[item objectForKey:@"line"] intValue];
    if (line > 0) [self selectLine:line];
    {
        NSString *display = [item objectForKey:@"display"];
        [self setStatus:display ? display : @""];
    }
}

- (void)nextError:(id)sender
{
    (void)sender;
    [self cycleErrorBy:1];
}

- (void)previousError:(id)sender
{
    (void)sender;
    [self cycleErrorBy:-1];
}

/* ----------------------------- formatting ------------------------------ */

- (void)applyFormattedString:(NSString *)formatted fromString:(NSString *)src
{
    NSRange sel = [textView selectedRange];
    int sl = 0, sc = 0, el = 0, ec = 0;
    unsigned int newStart, newEnd;
    NSRange newSel;

    aqx_line_col_for_location(src, sel.location, &sl, &sc);
    aqx_line_col_for_location(src, sel.location + sel.length, &el, &ec);
    newStart = aqx_location_for_line_col(formatted, sl, sc);
    newEnd = aqx_location_for_line_col(formatted, el, ec);
    if (newEnd < newStart) newEnd = newStart;
    newSel = NSMakeRange(newStart, newEnd - newStart);

    if (completion) [completion closePopup];
    [textView replaceRange:NSMakeRange(0, [src length])
                withString:formatted
                 selection:newSel];
    [self updateCurrentLine];
    [self refreshEditorDecorations];
    [self updateEditorScrollerVisibility];
    [self setStatus:@"Document formatted"];
}

- (void)formatDocument:(id)sender
{
    NSString *src = [textView string];
    NSString *formatted = nil;
    NSString *tool = aqx_find_latexindent();
    (void)sender;

    if (tool) formatted = aqx_run_latexindent(tool, src);
    if (!formatted) {
        NSData *utf8 = [src dataUsingEncoding:NSUTF8StringEncoding];
        char *out = NULL;
        size_t outLen = 0;
        int rc = aqx_format_latex(utf8 ? (const char *)[utf8 bytes] : "",
                                  utf8 ? (size_t)[utf8 length] : 0,
                                  indentWidth > 0 ? indentWidth : 4, &out, &outLen);
        if (rc == 0 && out) {
            NSData *outData = [NSData dataWithBytes:out length:outLen];
            formatted = [[[NSString alloc] initWithData:outData
                                               encoding:NSUTF8StringEncoding]
                            autorelease];
            free(out);
        }
    }
    if (!formatted) {
        [self setStatus:@"Format failed"];
        return;
    }
    if ([formatted isEqualToString:src]) {
        [self setStatus:@"Document already formatted"];
        return;
    }
    [self applyFormattedString:formatted fromString:src];
}

/* ------------------------------ toolbar -------------------------------- */

- (void)buildToolbar
{
    toolbar = [[NSToolbar alloc] initWithIdentifier:@"AQXMainToolbar"];
    [toolbar setDelegate:self];
    [toolbar setDisplayMode:NSToolbarDisplayModeIconAndLabel];
    [toolbar setAllowsUserCustomization:NO];
    [toolbar setAutosavesConfiguration:NO];
    [window setToolbar:toolbar];
    [self updateToolbarState];
}

- (void)updateToolbarState
{
    NSImage *img;
    if (prevToolbarItem) {
        int n = previewView ? [previewView pageNumber] : 0;
        int count = previewView ? [previewView pageCount] : 0;
        BOOL canPrev = (count > 0 && n > 1);
        [(AQXToolbarButton *)[prevToolbarItem view] setEnabled:canPrev];
        [prevToolbarItem setToolTip:@"Previous page (Command+[)"];
    }
    if (nextToolbarItem) {
        int n = previewView ? [previewView pageNumber] : 0;
        int count = previewView ? [previewView pageCount] : 0;
        BOOL canNext = (count > 0 && n < count);
        [(AQXToolbarButton *)[nextToolbarItem view] setEnabled:canNext];
        [nextToolbarItem setToolTip:@"Next page (Command+])"];
    }
    if (syncToolbarItem) {
        img = aqx_toolbar_icon(3, synctexEnabled);
        [syncToolbarItem setImage:img];
        [(AQXToolbarButton *)[syncToolbarItem view] setImage:img];
        [syncToolbarItem setToolTip:(synctexEnabled ?
            @"SyncTeX on (Command+Y to disable)" :
            @"SyncTeX off (Command+Y to enable)")];
    }
    if (cropToolbarItem) {
        BOOL crop = previewView && [previewView cropToContent];
        img = aqx_toolbar_icon(4, crop);
        [cropToolbarItem setImage:img];
        [(AQXToolbarButton *)[cropToolbarItem view] setImage:img];
        [cropToolbarItem setToolTip:(crop ?
            @"Cropped to content (click to fit page)" :
            @"Crop page to content")];
    }
    if (liveToolbarItem) {
        img = aqx_toolbar_icon(7, livePreviewEnabled);
        [liveToolbarItem setImage:img];
        [(AQXToolbarButton *)[liveToolbarItem view] setImage:img];
        [liveToolbarItem setToolTip:(livePreviewEnabled ?
            @"Live preview on (Command+Shift+P to pause)" :
            @"Live preview paused (Command+Shift+P to enable)")];
    }
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)tbar
{
    (void)tbar;
    return [NSArray arrayWithObjects:
        @"AQXRecompile", @"AQXPrev", @"AQXNext", @"AQXSync", @"AQXCrop",
        @"AQXZoom", @"AQXLog", @"AQXLive",
        NSToolbarFlexibleSpaceItemIdentifier, nil];
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)tbar
{
    (void)tbar;
    return [NSArray arrayWithObjects:
        @"AQXPrev", @"AQXNext", @"AQXCrop", @"AQXZoom",
        NSToolbarFlexibleSpaceItemIdentifier,
        @"AQXSync", @"AQXLive", @"AQXLog", @"AQXRecompile", nil];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)tbar
      itemForItemIdentifier:(NSString *)ident
  willBeInsertedIntoToolbar:(BOOL)flag
{
    NSToolbarItem *it;
    AQXToolbarButton *btn;
    NSImage *img;
    NSString *cap;
    NSString *tip;
    SEL sel;
    BOOL isMenu = NO;
    (void)tbar;
    (void)flag;
    it = [[[NSToolbarItem alloc] initWithItemIdentifier:ident] autorelease];
    [it setPaletteLabel:ident];
    [it setTarget:self];
    if ([ident isEqualToString:@"AQXRecompile"]) {
        img = aqx_toolbar_icon(0, NO);
        cap = @"Recompile"; tip = @"Recompile preview (Command+R)";
        sel = @selector(compileDocument:);
    } else if ([ident isEqualToString:@"AQXPrev"]) {
        img = aqx_toolbar_icon(1, NO);
        cap = @"Prev. Page"; tip = @"Previous page (Command+[)";
        sel = @selector(previousPage:);
    } else if ([ident isEqualToString:@"AQXNext"]) {
        img = aqx_toolbar_icon(2, NO);
        cap = @"Next Page"; tip = @"Next page (Command+])";
        sel = @selector(nextPage:);
    } else if ([ident isEqualToString:@"AQXSync"]) {
        img = aqx_toolbar_icon(3, synctexEnabled);
        cap = @"SyncTeX"; tip = @"Toggle SyncTeX (Command+Y)";
        sel = @selector(toggleSyncTeX:);
    } else if ([ident isEqualToString:@"AQXCrop"]) {
        img = aqx_toolbar_icon(4, previewView && [previewView cropToContent]);
        cap = @"Crop"; tip = @"Crop page to content (Command+Shift+C)";
        sel = @selector(toggleCropToContent:);
    } else if ([ident isEqualToString:@"AQXZoom"]) {
        img = aqx_toolbar_icon(5, YES);
        cap = @"Zoom"; tip = @"Zoom presets (Command+=, Command+-, Command+0)";
        sel = @selector(zoomMenuClicked:);
        isMenu = YES;
    } else if ([ident isEqualToString:@"AQXLog"]) {
        img = aqx_toolbar_icon(6, NO);
        cap = @"Toolbox"; tip = @"Packages and tools (Command+Shift+K)";
        sel = @selector(showPackages:);
    } else if ([ident isEqualToString:@"AQXLive"]) {
        img = aqx_toolbar_icon(7, livePreviewEnabled);
        cap = @"Live"; tip = @"Toggle live preview (Command+Shift+P)";
        sel = @selector(toggleLivePreview:);
    } else {
        return nil;
    }
    btn = [[[AQXToolbarButton alloc] initWithImage:img
                                            target:self action:sel
                                        menuOnDown:isMenu] autorelease];
    if ([btn respondsToSelector:@selector(setToolTip:)])
        [btn setToolTip:tip];
    [it setLabel:cap];
    [it setToolTip:tip];
    [it setView:btn];
    [it setMinSize:NSMakeSize(76.0f, 34.0f)];
    [it setMaxSize:NSMakeSize(76.0f, 34.0f)];
    if ([ident isEqualToString:@"AQXSync"])
        syncToolbarItem = it;
    else if ([ident isEqualToString:@"AQXCrop"])
        cropToolbarItem = it;
    else if ([ident isEqualToString:@"AQXLive"])
        liveToolbarItem = it;
    else if ([ident isEqualToString:@"AQXPrev"])
        prevToolbarItem = it;
    else if ([ident isEqualToString:@"AQXNext"])
        nextToolbarItem = it;
    return it;
}

- (BOOL)validateToolbarItem:(NSToolbarItem *)item
{
    (void)item;
    return YES;
}

- (void)zoomMenuClicked:(id)sender
{
    NSMenu *menu;
    NSMenuItem *mi;
    NSArray *titles;
    int tags[7];
    int i;
    NSView *view = nil;
    if ([sender isKindOfClass:[NSView class]]) view = (NSView *)sender;
    menu = [[NSMenu alloc] initWithTitle:@"Zoom"];
    titles = [NSArray arrayWithObjects:
        @"Fit", @"50%", @"75%", @"100%", @"125%", @"150%", @"200%", nil];
    tags[0] = 0; tags[1] = 50; tags[2] = 75; tags[3] = 100;
    tags[4] = 125; tags[5] = 150; tags[6] = 200;
    for (i = 0; i < (int)[titles count]; i++) {
        mi = [[NSMenuItem alloc] initWithTitle:[titles objectAtIndex:i]
                                       action:@selector(zoomMenuItemSelected:)
                                keyEquivalent:@""];
        [mi setTag:tags[i]];
        [mi setTarget:self];
        [menu addItem:mi];
        [mi release];
    }
    if (view)
        [NSMenu popUpContextMenu:menu withEvent:[NSApp currentEvent]
                          forView:view];
    [menu release];
}

- (void)zoomMenuItemSelected:(id)sender
{
    int tag = [sender tag];
    if (!previewView) return;
    if (tag == 0) {
        [previewView zoomToFit];
        [self setStatus:@"Zoom: fit page"];
    } else {
        [previewView setZoomFactor:(float)tag / 100.0f];
        [self setStatus:[NSString stringWithFormat:@"Zoom: %d%%", tag]];
    }
}

- (void)toggleCropToContent:(id)sender
{
    BOOL flag;
    (void)sender;
    if (!previewView) return;
    flag = ![previewView cropToContent];
    [previewView setCropToContent:flag];
    [[NSUserDefaults standardUserDefaults] setBool:flag
                                            forKey:@"AQXPreviewCropToContent"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self updateToolbarState];
    [self setStatus:flag ? @"Cropped to content" : @"Fit page"];
}

- (void)toggleCropFitWidth:(id)sender
{
    BOOL flag;
    (void)sender;
    if (!previewView) return;
    flag = ![previewView cropFitWidth];
    [previewView setCropFitWidth:flag];
    [[NSUserDefaults standardUserDefaults] setBool:flag
                                            forKey:@"AQXPreviewCropFitWidth"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self setStatus:(flag ? @"Cropped pages fit width" :
                            @"Cropped pages fit in view")];
}

- (void)toggleLivePreview:(id)sender
{
    (void)sender;
    livePreviewEnabled = !livePreviewEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:livePreviewEnabled
                                            forKey:@"AQXLivePreviewEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    if (!livePreviewEnabled) {
        if (debounceTimer) {
            [debounceTimer invalidate];
            debounceTimer = nil;
        }
        needsRecompile = NO;
        [self updateToolbarState];
        [self updateCompileIndicator];
        [self setStatus:@"Live preview paused - press Recompile"];
    } else {
        [self updateToolbarState];
        [self setStatus:@"Live preview on"];
        lastEditTime = aqx_now_seconds();
        [self scheduleCompile];
    }
}

- (void)toggleSyncTeX:(id)sender
{
    (void)sender;
    synctexEnabled = !synctexEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:synctexEnabled
                                            forKey:@"AQXSyncTeXEnabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    if (!synctexEnabled) {
        if (syncTimer) { [syncTimer invalidate]; syncTimer = nil; }
        if (syncState) {
            aqx_sync_free((aqx_sync *)syncState);
            syncState = NULL;
        }
        syncStateStale = YES;
        [previewView clearMarker];
    }
    [self layoutViews];
    [self updateToolbarState];
    [self setStatus:synctexEnabled ? @"SyncTeX on" : @"SyncTeX off"];
    if (synctexEnabled) [self compileDocument:nil];
}

@end
