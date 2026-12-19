/*
 * puma-viewer-test.m — minimal Cocoa + CoreGraphics PDF viewer test for
 * Mac OS X 10.1 (Puma), built with the stock Apple GCC 2.95 Objective-C
 * compiler (/usr/bin/cc).  No SDL, no MuPDF.
 *
 * Usage: PumaViewerTest [file.pdf]
 * Logs drawing events to /tmp/puma-viewer-test.log and quits after 4 s.
 */
#import <Cocoa/Cocoa.h>
#include <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <string.h>

static FILE *g_log;

@interface PageView : NSView {
  CGPDFDocumentRef doc;
  int page;
  float zoom;
}
- (id)initWithFrame:(NSRect)frame path:(const char *)path;
@end

@implementation PageView

- (id)initWithFrame:(NSRect)frame path:(const char *)path
{
  self = [super initWithFrame:frame];
  if (self) {
    CFURLRef url;
    page = 1;
    zoom = 0.72f;
    url = CFURLCreateFromFileSystemRepresentation(
        NULL, (const UInt8 *)path, (CFIndex)strlen(path), 0);
    doc = url ? CGPDFDocumentCreateWithURL(url) : NULL;
    if (url) CFRelease(url);
    if (g_log) {
      fprintf(g_log, "view init path=%s doc=%p pages=%d\n", path, (void *)doc,
              doc ? CGPDFDocumentGetNumberOfPages(doc) : 0);
      fflush(g_log);
    }
  }
  return self;
}

- (void)dealloc
{
  if (doc) CGPDFDocumentRelease(doc);
  [super dealloc];
}

- (void)drawRect:(NSRect)r
{
  NSRect b = [self bounds];
  CGContextRef cg = (CGContextRef)[[NSGraphicsContext currentContext] graphicsPort];
  CGRect box, dst;
  float w, h;
  static int draws = 0;

  if (g_log && draws < 8) {
    fprintf(g_log, "drawRect %d bounds=%.0fx%.0f cg=%p\n", draws,
            b.size.width, b.size.height, (void *)cg);
    fflush(g_log);
  }
  draws++;

  if (!cg) return;
  CGContextSaveGState(cg);
  CGContextSetRGBFillColor(cg, 1, 1, 1, 1);
  CGContextFillRect(cg, CGRectMake(0, 0, b.size.width, b.size.height));
  if (doc) {
    box = CGPDFDocumentGetMediaBox(doc, page);
    w = box.size.width * zoom;
    h = box.size.height * zoom;
    dst = CGRectMake((b.size.width - w) / 2.0f,
                     (b.size.height - h) / 2.0f, w, h);
    CGContextSetInterpolationQuality(cg, kCGInterpolationHigh);
    CGContextDrawPDFDocument(cg, dst, doc, page);
  }
  CGContextRestoreGState(cg);
}

@end

@interface AppController : NSObject {
  NSWindow *window;
  PageView *view;
}
- (void)setWindow:(NSWindow *)w view:(PageView *)v;
- (void)snapshot:(NSTimer *)t;
- (void)capture:(NSTimer *)t;
- (void)quit:(NSTimer *)t;
@end

static void capture_screen(void)
{
  CGDirectDisplayID displays[8];
  CGDisplayCount count = 0;
  CGDirectDisplayID d;
  size_t w, h, bpr, bpp;
  unsigned char *base, *p;
  FILE *f;
  size_t x, y;
  unsigned char rgb[3];
  CGError err;

  err = CGGetActiveDisplayList(8, displays, &count);
  if (err != kCGErrorSuccess || count == 0) {
    if (g_log) {
      fprintf(g_log, "capture: no displays err=%d count=%d\n", (int)err,
              (int)count);
      fflush(g_log);
    }
    return;
  }
  d = displays[0];
  w = CGDisplayPixelsWide(d);
  h = CGDisplayPixelsHigh(d);
  bpr = CGDisplayBytesPerRow(d);
  bpp = CGDisplayBitsPerPixel(d);
  base = (unsigned char *)CGDisplayBaseAddress(d);
  if (g_log) {
    fprintf(g_log, "capture: display=%u %ux%u bpr=%u bpp=%u base=%p\n",
            (unsigned)d, (unsigned)w, (unsigned)h, (unsigned)bpr,
            (unsigned)bpp, (void *)base);
    fflush(g_log);
  }
  if (!base || bpp != 32) return;
  f = fopen("/tmp/puma-screen.ppm", "wb");
  if (!f) return;
  fprintf(f, "P6\n%u %u\n255\n", (unsigned)w, (unsigned)h);
  for (y = 0; y < h; y++) {
    p = base + y * bpr;
    for (x = 0; x < w; x++, p += 4) {
      rgb[0] = p[1];
      rgb[1] = p[2];
      rgb[2] = p[3];
      fwrite(rgb, 1, 3, f);
    }
  }
  fclose(f);
  if (g_log) {
    fprintf(g_log, "capture: wrote /tmp/puma-screen.ppm\n");
    fflush(g_log);
  }
}

@implementation AppController

- (void)setWindow:(NSWindow *)w view:(PageView *)v
{
  window = w;
  view = v;
}

- (void)snapshot:(NSTimer *)t
{
  if (g_log) {
    fprintf(g_log, "snapshot tick window=%p visible=%d\n", (void *)window,
            window ? (int)[window isVisible] : 0);
    fflush(g_log);
  }
  if (window) [window display];
}

- (void)capture:(NSTimer *)t
{
  if (window) [window display];
  capture_screen();
}

- (void)quit:(NSTimer *)t
{
  if (g_log) {
    fprintf(g_log, "quit tick\n");
    fflush(g_log);
  }
  [NSApp terminate:nil];
}

@end

int main(int argc, char **argv)
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  NSApplication *app = [NSApplication sharedApplication];
  AppController *ctrl = [[AppController alloc] init];
  PageView *view;
  NSWindow *window;
  const char *path = "/tmp/simple14.pdf";
  int i;

  /* LaunchServices passes -psn_0_xxxxx as argv[1] on old Mac OS X. */
  for (i = 1; i < argc; i++) {
    if (argv[i][0] != '-') {
      path = argv[i];
      break;
    }
  }

  g_log = fopen("/tmp/puma-viewer-test.log", "w");
  if (g_log) {
    fprintf(g_log, "start app=%p\n", (void *)app);
    fflush(g_log);
  }

  window = [[NSWindow alloc]
      initWithContentRect:NSMakeRect(80, 60, 460, 650)
                styleMask:(NSTitledWindowMask | NSClosableWindowMask |
                           NSMiniaturizableWindowMask)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  [window setTitle:@"AquaTeX PDF Viewer Test"];
  view = [[PageView alloc] initWithFrame:NSMakeRect(0, 0, 460, 650) path:path];
  [window setContentView:view];
  [window makeKeyAndOrderFront:nil];
  [app activateIgnoringOtherApps:YES];

  [ctrl setWindow:window view:view];
  [NSTimer scheduledTimerWithTimeInterval:1.5 target:ctrl
                                 selector:@selector(snapshot:)
                                 userInfo:nil repeats:NO];
  [NSTimer scheduledTimerWithTimeInterval:2.5 target:ctrl
                                 selector:@selector(capture:)
                                 userInfo:nil repeats:NO];
  [NSTimer scheduledTimerWithTimeInterval:4.5 target:ctrl
                                 selector:@selector(quit:)
                                 userInfo:nil repeats:NO];
  [app run];
  [pool release];
  return 0;
}
