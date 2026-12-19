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
#import "AQXCompat.h"
#include "aqx_compile.h"
#include "aqx_xdv.h"
#include <stdlib.h>
#include <string.h>

#define AQX_DEBOUNCE_SECONDS 0.35

@interface AQXCompileJob : NSObject
{
@public
    NSString *path;
    NSData *source;
    NSString *engine;
    NSString *texmf;
}
- (id)initWithPath:(NSString *)p source:(NSData *)s
             engine:(NSString *)e texmf:(NSString *)t;
@end

@implementation AQXCompileJob
- (id)initWithPath:(NSString *)p source:(NSData *)s
             engine:(NSString *)e texmf:(NSString *)t
{
    self = [super init];
    if (self) {
        path = [p copy];
        source = [s copy];
        engine = [e copy];
        texmf = [t copy];
    }
    return self;
}
- (void)dealloc
{
    [path release];
    [source release];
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
    NSString *message;
    NSString *log;
}
@end

@implementation AQXCompileOutcome
- (void)dealloc
{
    [xdv release];
    [message release];
    [log release];
    [super dealloc];
}
@end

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

@interface AQXMainWindowController (Private)
- (void)buildContent;
- (void)layoutViews;
- (void)updateTitle;
- (void)setStatus:(NSString *)s;
- (void)scheduleCompile;
- (void)requestCompile;
- (void)compileThread:(AQXCompileJob *)job;
- (void)compileFinished:(AQXCompileOutcome *)outcome;
- (void)debounceFired:(NSTimer *)timer;
- (BOOL)writeToPath:(NSString *)path;
- (void)loadPath:(NSString *)path;
@end

@implementation AQXMainWindowController

- (id)initWithEnginePath:(NSString *)engine texmfRoot:(NSString *)texmf
{
    self = [super init];
    if (!self) return nil;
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
    [self layoutViews];
    return self;
}

- (void)dealloc
{
    if (debounceTimer) [debounceTimer invalidate];
    if (window) [window setDelegate:nil];
    [window release];
    [textView release];
    [editorScroll release];
    [previewView release];
    [splitView release];
    [statusField release];
    [filePath release];
    [enginePath release];
    [texmfRoot release];
    [statusText release];
    [super dealloc];
}

- (void)buildContent
{
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 980, 680)];
    NSFont *font;
    [window setContentView:content];
    [content release];

    splitView = [[NSSplitView alloc] initWithFrame:NSMakeRect(0, 22, 980, 658)];
    [splitView setVertical:YES];
    [splitView setIsPaneSplitter:YES];

    editorScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 390, 658)];
    [editorScroll setHasVerticalScroller:YES];
    [editorScroll setHasHorizontalScroller:NO];
    [editorScroll setBorderType:NSNoBorder];
    [editorScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    textView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 390, 658)];
    font = [NSFont userFixedPitchFontOfSize:11.0f];
    if (font) [textView setFont:font];
    [textView setEditable:YES];
    [textView setSelectable:YES];
    [textView setRichText:NO];
    [textView setImportsGraphics:NO];
    [textView setAllowsUndo:YES];
    [textView setVerticallyResizable:YES];
    [textView setHorizontallyResizable:NO];
    [textView setMinSize:NSMakeSize(0, 0)];
    [textView setMaxSize:NSMakeSize(1000000.0f, 1000000.0f)];
    [[textView textContainer] setWidthTracksTextView:YES];
    [textView setDelegate:self];
    [editorScroll setDocumentView:textView];

    previewView = [[AQXPreviewView alloc] initWithFrame:NSMakeRect(391, 0, 589, 658)];
    [previewView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

    [splitView addSubview:editorScroll];
    [splitView addSubview:previewView];
    [splitView adjustSubviews];
    [content addSubview:splitView];

    statusField = [[NSTextField alloc] initWithFrame:NSMakeRect(8, 1, 964, 20)];
    [statusField setEditable:NO];
    [statusField setSelectable:NO];
    [statusField setBordered:NO];
    [statusField setDrawsBackground:NO];
    [statusField setFont:[NSFont systemFontOfSize:11.0f]];
    [statusField setStringValue:@"Ready"];
    [content addSubview:statusField];
}

- (void)layoutViews
{
    NSView *content;
    NSRect b;
    float statusH = 22.0f;
    if (!window) return;
    content = [window contentView];
    b = [content bounds];
    [splitView setFrame:NSMakeRect(0, statusH, b.size.width,
                                   b.size.height - statusH)];
    [splitView adjustSubviews];
    [statusField setFrame:NSMakeRect(8, 1, b.size.width - 16, statusH - 3)];
}

- (void)windowDidResize:(NSNotification *)notification
{
    (void)notification;
    [self layoutViews];
}

- (void)shutdown
{
    if (debounceTimer) {
        [debounceTimer invalidate];
        debounceTimer = nil;
    }
    aqx_compile_shutdown();
}

- (void)windowWillClose:(NSNotification *)notification
{
    (void)notification;
    [self shutdown];
}

- (void)showWindow
{
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeFirstResponder:textView];
}

- (void)updateTitle
{
    NSString *name = [filePath lastPathComponent];
    if (!name || ![name length]) name = @"Untitled.tex";
    [window setTitle:[NSString stringWithFormat:@"AquaTeX - %@", name]];
    if (!untitled) [window setRepresentedFilename:filePath];
    [window setDocumentEdited:dirty];
}

- (void)setStatus:(NSString *)s
{
    if (!s) s = @"";
    [statusText release];
    statusText = [s copy];
    [statusField setStringValue:statusText];
}

- (void)scheduleCompile
{
    if (debounceTimer) [debounceTimer invalidate];
    debounceTimer = [NSTimer scheduledTimerWithTimeInterval:AQX_DEBOUNCE_SECONDS
                                                    target:self
                                                  selector:@selector(debounceFired:)
                                                  userInfo:nil
                                                   repeats:NO];
}

- (void)debounceFired:(NSTimer *)timer
{
    (void)timer;
    debounceTimer = nil;
    [self requestCompile];
}

- (void)compileDocument:(id)sender
{
    (void)sender;
    if (debounceTimer) {
        [debounceTimer invalidate];
        debounceTimer = nil;
    }
    [self requestCompile];
}

- (void)requestCompile
{
    AQXCompileJob *job;
    NSData *source;
    if (compiling) {
        needsRecompile = YES;
        return;
    }
    if (!filePath || ![filePath length]) return;
    source = [[textView string] dataUsingEncoding:NSUTF8StringEncoding];
    if (!source) source = [NSData data];
    job = [[AQXCompileJob alloc] initWithPath:filePath source:source
                                       engine:enginePath texmf:texmfRoot];
    compiling = YES;
    needsRecompile = NO;
    [self setStatus:@"Compiling..."];
    [job retain];
    [NSThread detachNewThreadSelector:@selector(compileThread:)
                             toTarget:self
                           withObject:job];
    [job release];
}

- (void)compileThread:(AQXCompileJob *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    aqx_compile_result r;
    AQXCompileOutcome *out = [[AQXCompileOutcome alloc] init];
    const char *cgPath = [job->path UTF8String];
    int rc = aqx_compile([job->engine UTF8String], cgPath, cgPath,
                         (const unsigned char *)[job->source bytes],
                         (size_t)[job->source length],
                         [job->texmf UTF8String], &r);
    out->exitCode = r.exit_code;
    if (rc == 0 && r.ok && r.xdv && r.xdv_len > 0) {
        out->ok = YES;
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
    aqx_compile_result_free(&r);

    [self performSelectorOnMainThread:@selector(compileFinished:)
                           withObject:out
                        waitUntilDone:NO];
    [out release];
    [pool release];
    [job release];
}

- (void)compileFinished:(AQXCompileOutcome *)outcome
{
    compiling = NO;
    if (outcome->ok) {
        aqx_xdv *doc = aqx_xdv_open((const unsigned char *)[outcome->xdv bytes],
                                    (size_t)[outcome->xdv length],
                                    [texmfRoot UTF8String]);
        if (doc) {
            [previewView setDocument:doc];
            {
                int count = [previewView pageCount];
                if (count > 0)
                    [self setStatus:[NSString stringWithFormat:
                        @"Preview ready - page 1 of %d", count]];
                else
                    [self setStatus:@"Compiled, but the document has no pages"]; 
            }
        } else {
            [self setStatus:@"Could not parse generated XDV"];
        }
    } else {
        NSString *m = outcome->message ? outcome->message : @"Compile failed";
        [self setStatus:m];
    }
    if (needsRecompile) {
        needsRecompile = NO;
        [self requestCompile];
    }
}

- (void)textDidChange:(NSNotification *)notification
{
    (void)notification;
    if (loading) return;
    dirty = YES;
    [self updateTitle];
    [self scheduleCompile];
}

- (void)loadPath:(NSString *)path
{
    NSString *contents;
    loading = YES;
    contents = [NSString stringWithContentsOfFile:path];
    if (!contents) {
        loading = NO;
        NSRunAlertPanel(@"AquaTeX", @"Could not read %@", @"OK", nil, nil, path);
        return;
    }
    [textView setString:contents];
    [textView setSelectedRange:NSMakeRange(0, 0)];
    [textView scrollRangeToVisible:NSMakeRange(0, 0)];
    [filePath release];
    filePath = [path copy];
    untitled = NO;
    dirty = NO;
    loading = NO;
    [self updateTitle];
    [self scheduleCompile];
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
    NSString *dir;
    (void)sender;
    loading = YES;
    [textView setString:@""];
    loading = NO;
    dir = [[NSFileManager defaultManager] currentDirectoryPath];
    [filePath release];
    filePath = [[dir stringByAppendingPathComponent:@"Untitled.tex"] retain];
    untitled = YES;
    dirty = NO;
    [self updateTitle];
    [self setStatus:@"New document"];
    [window makeFirstResponder:textView];
}

- (void)openDocument:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    NSArray *types;
    int rc;
    (void)sender;
    types = [NSArray arrayWithObjects:@"tex", @"ltx", @"TeX", nil];
    rc = [panel runModalForDirectory:nil file:nil types:types];
    if (rc == NSOKButton) {
        NSString *p = [panel filename];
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
    int rc;
    (void)sender;
    if (filePath && ![filePath isEqualToString:@""]) {
        dir = [filePath stringByDeletingLastPathComponent];
        name = [filePath lastPathComponent];
    }
    [panel setRequiredFileType:@"tex"];
    rc = [panel runModalForDirectory:dir file:name];
    if (rc == NSOKButton) {
        NSString *p = [panel filename];
        if (p && [self writeToPath:p]) {
            [self setStatus:@"Saved"];
            [self scheduleCompile];
        }
    }
}

- (void)nextPage:(id)sender
{
    (void)sender;
    [previewView nextPage];
    if ([previewView pageCount] > 0)
        [self setStatus:[NSString stringWithFormat:@"Preview - page %d of %d",
                         [previewView pageNumber], [previewView pageCount]]];
}

- (void)previousPage:(id)sender
{
    (void)sender;
    [previewView previousPage];
    if ([previewView pageCount] > 0)
        [self setStatus:[NSString stringWithFormat:@"Preview - page %d of %d",
                         [previewView pageNumber], [previewView pageCount]]];
}

- (void)zoomIn:(id)sender { (void)sender; [previewView zoomIn]; }
- (void)zoomOut:(id)sender { (void)sender; [previewView zoomOut]; }
- (void)zoomToFit:(id)sender { (void)sender; [previewView zoomToFit]; }

@end
