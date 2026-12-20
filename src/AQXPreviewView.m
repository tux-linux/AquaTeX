/*
 * AQXPreviewView.m -- native AppKit page preview backed by aqx_xdv.
 *
 * XDV parsing and page rasterization run on a dedicated worker thread.  The
 * main thread only updates lightweight view state and draws the latest
 * completed bitmap, so typing remains responsive even during expensive
 * viewport updates or cold font loading.
 */
#import "AQXPreviewView.h"
#import "AQXCompat.h"
#include <CoreGraphics/CGContext.h>
#include <CoreFoundation/CFBase.h>
#include <string.h>
#include <sys/time.h>
#include <sys/resource.h>

@interface AQXPreviewResult : NSObject
{
@public
    unsigned long serial;
    unsigned long long docGeneration;
    BOOL ok;
    int pageCount;
    int pageIndex;
    float pageWidth;
    float pageHeight;
    float panX;
    float panY;
    NSRect pageRect;
    NSRect imageRect;
    aqx_page_bitmap bitmap;
}
@end

@implementation AQXPreviewResult
- (void)dealloc
{
    aqx_page_bitmap_free(&bitmap);
    [super dealloc];
}
@end

@interface AQXPreviewView (Private)
- (void)workerMain:(id)unused;
- (void)workerResultReady:(AQXPreviewResult *)res;
- (void)scheduleRender;
- (void)stopWorker;
- (void)stopWorkerLocked;
- (void)applyResult:(AQXPreviewResult *)res;
- (void)releaseImage;
@end

@implementation AQXPreviewView

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        memset(&bitmap, 0, sizeof(bitmap));
        image = NULL;
        pageIndex = 0;
        pageCount = 0;
        pageWidth = 0.0f;
        pageHeight = 0.0f;
        zoom = 1.0f;
        fitToWindow = YES;
        panX = panY = 0.0f;
        imageRect = NSZeroRect;
        pageRect = NSZeroRect;
        dragPoint = NSZeroPoint;
        dragging = NO;
        hasDocument = NO;
        stopping = NO;
        delegate = nil;
        hasPendingTarget = NO;
        pendingPage = -1;
        pendingTarget = NSZeroPoint;
        markerPage = -1;
        markerPoint = NSZeroPoint;
        markerVisible = NO;

        workerLock = [[NSConditionLock alloc] initWithCondition:0];
        workerDoneLock = [[NSConditionLock alloc] initWithCondition:0];
        workerStarted = NO;
        stopRequested = NO;
        sharedXdv = nil;
        sharedTexmfRoot = nil;
        sharedSerial = 0;
        latestSerial = 0;
        sharedDocGeneration = 0;
        pendingNotifyGeneration = 0;
        sharedPageIndex = 0;
        sharedZoom = 1.0f;
        sharedFit = YES;
        sharedPanX = sharedPanY = 0.0f;
        sharedBoundsW = sharedBoundsH = 0.0f;

        workerStarted = YES;
        [NSThread detachNewThreadSelector:@selector(workerMain:)
                                 toTarget:self
                               withObject:nil];
    }
    return self;
}

- (void)dealloc
{
    [self stopWorker];
    [sharedXdv release];
    [sharedTexmfRoot release];
    [workerLock release];
    [workerDoneLock release];
    [self releaseImage];
    [super dealloc];
}

- (void)setDelegate:(id)newDelegate
{
    delegate = newDelegate;
}

- (id)delegate
{
    return delegate;
}

- (void)releaseImage
{
    if (image) {
        CGImageRelease((CGImageRef)image);
        image = NULL;
    }
    aqx_page_bitmap_free(&bitmap);
    imageRect = NSZeroRect;
}

- (void)stopWorkerLocked
{
    if (!workerStarted) return;
    stopping = YES;
    [workerLock lock];
    stopRequested = YES;
    [workerLock unlockWithCondition:1];
    [workerDoneLock lockWhenCondition:1];
    [workerDoneLock unlock];
    workerStarted = NO;
}

- (void)stopWorker
{
    [self stopWorkerLocked];
}

- (void)shutdown
{
    [self stopWorker];
}

- (void)scheduleRender
{
    NSSize b;
    if (!hasDocument || stopping) return;
    b = [self bounds].size;
    [workerLock lock];
    sharedSerial++;
    latestSerial = sharedSerial;
    sharedPageIndex = pageIndex;
    sharedZoom = zoom;
    sharedFit = fitToWindow;
    sharedPanX = panX;
    sharedPanY = panY;
    sharedBoundsW = (float)b.width;
    sharedBoundsH = (float)b.height;
    [workerLock unlockWithCondition:1];
}

- (void)invalidateRender
{
    [self scheduleRender];
    [self setNeedsDisplay:YES];
}

- (void)setFrameSize:(NSSize)newSize
{
    NSSize oldSize = [self frame].size;
    [super setFrameSize:newSize];
    if (oldSize.width != newSize.width || oldSize.height != newSize.height)
        [self invalidateRender];
}

- (void)setFrame:(NSRect)frame
{
    NSRect oldFrame = [self frame];
    [super setFrame:frame];
    if (oldFrame.size.width != frame.size.width ||
        oldFrame.size.height != frame.size.height)
        [self invalidateRender];
}

- (float)fitZoom
{
    NSRect b = [self bounds];
    float fw, fh;
    if (pageWidth <= 0.0f || pageHeight <= 0.0f) return 1.0f;
    fw = (b.size.width - 24.0f) / pageWidth;
    fh = (b.size.height - 24.0f) / pageHeight;
    if (fw > fh) fw = fh;
    if (fw < 0.1f) fw = 0.1f;
    return fw;
}

- (BOOL)loadXdv:(const unsigned char *)bytes length:(size_t)len
        texmfRoot:(const char *)root
{
    NSData *data;
    NSString *rootStr;

    if (!bytes || len == 0) return NO;
    data = [[NSData alloc] initWithBytes:bytes length:len];
    if (!data) return NO;
    if (root && *root)
        rootStr = [[NSString alloc] initWithUTF8String:root];
    else
        rootStr = [[NSString alloc] init];
    if (!rootStr) rootStr = [[NSString alloc] init];

    [workerLock lock];
    [sharedXdv release];
    sharedXdv = data; /* retains the alloc'd object */
    [sharedTexmfRoot release];
    sharedTexmfRoot = rootStr;
    sharedDocGeneration++;
    pendingNotifyGeneration = sharedDocGeneration;
    sharedPageIndex = 0;
    sharedZoom = 1.0f;
    sharedFit = YES;
    sharedPanX = 0.0f;
    sharedPanY = 0.0f;
    sharedBoundsW = (float)[self bounds].size.width;
    sharedBoundsH = (float)[self bounds].size.height;
    sharedSerial++;
    latestSerial = sharedSerial;
    [workerLock unlockWithCondition:1];

    pageIndex = 0;
    zoom = 1.0f;
    fitToWindow = YES;
    panX = panY = 0.0f;
    hasDocument = YES;
    return YES;
}

- (int)pageCount
{
    return pageCount;
}

- (int)pageNumber
{
    return pageIndex + 1;
}

- (void)setPageIndex:(int)i
{
    int n = [self pageCount];
    if (n <= 0) return;
    if (i < 0) i = 0;
    if (i >= n) i = n - 1;
    if (i == pageIndex) return;
    pageIndex = i;
    panX = panY = 0.0f;
    [self invalidateRender];
}

- (void)nextPage
{
    [self setPageIndex:pageIndex + 1];
}

- (void)previousPage
{
    [self setPageIndex:pageIndex - 1];
}

/* Point is in page points with a top-left origin (SyncTeX convention). */
- (void)showPage:(int)page atPagePoint:(NSPoint)pt
{
    if (page < 0) page = 0;
    pendingPage = page;
    pendingTarget = pt;
    hasPendingTarget = YES;
    markerPage = page;
    markerPoint = pt;
    markerVisible = YES;
    if (pageCount > 0) {
        int p = page < pageCount ? page : pageCount - 1;
        if (p != pageIndex) {
            pageIndex = p;
            panX = panY = 0.0f;
        }
    }
    [self invalidateRender];
}

- (void)zoomIn
{
    float cur = fitToWindow ? [self fitZoom] : zoom;
    zoom = cur * 1.25f;
    fitToWindow = NO;
    panX = panY = 0.0f;
    [self invalidateRender];
}

- (void)zoomOut
{
    float cur = fitToWindow ? [self fitZoom] : zoom;
    zoom = cur / 1.25f;
    if (zoom < 0.15f) zoom = 0.15f;
    fitToWindow = NO;
    panX = panY = 0.0f;
    [self invalidateRender];
}

- (void)zoomToFit
{
    fitToWindow = YES;
    panX = panY = 0.0f;
    [self invalidateRender];
}

- (void)applyResult:(AQXPreviewResult *)res
{
    CGColorSpaceRef cs;
    CGDataProviderRef provider;
    size_t nbytes;

    if (image) {
        CGImageRelease((CGImageRef)image);
        image = NULL;
    }
    aqx_page_bitmap_free(&bitmap);
    imageRect = NSZeroRect;
    pageRect = NSZeroRect;

    pageCount = res->pageCount;
    pageIndex = res->pageIndex;
    pageWidth = res->pageWidth;
    pageHeight = res->pageHeight;
    panX = res->panX;
    panY = res->panY;
    if (res->ok && res->pageCount > 0) {
        pageRect = res->pageRect;
        if (res->bitmap.pixels) {
            bitmap = res->bitmap;
            res->bitmap.pixels = NULL;
            res->bitmap.width = 0;
            res->bitmap.height = 0;
            nbytes = (size_t)bitmap.width * (size_t)bitmap.height * 4;
            cs = CGColorSpaceCreateDeviceRGB();
            provider = CGDataProviderCreateWithData(NULL, bitmap.pixels,
                                                    nbytes, NULL);
            if (cs && provider) {
                image = (void *)CGImageCreate((size_t)bitmap.width,
                                              (size_t)bitmap.height,
                                              8, 32,
                                              (size_t)bitmap.width * 4, cs,
                                              kCGImageAlphaNoneSkipLast,
                                              provider, NULL,
                                              0, kCGRenderingIntentDefault);
            }
            if (provider) CGDataProviderRelease(provider);
            if (cs) CGColorSpaceRelease(cs);
            imageRect = res->imageRect;
        }
    }
    if (hasPendingTarget && res->ok) {
        int want = pendingPage;
        if (want >= res->pageCount) want = res->pageCount - 1;
        if (want < 0) want = 0;
        if (want != res->pageIndex) {
            /* Stale page count when the target was requested: retry. */
            pageIndex = want;
            panX = panY = 0.0f;
            [self invalidateRender];
        } else if (pageRect.size.width > 0.0f && pageRect.size.height > 0.0f) {
            NSRect b = [self bounds];
            float vx, vy, ux, uy, nx, ny, limx, limy;
            vx = pageRect.origin.x +
                 (pageWidth > 0.0f ? pendingTarget.x / pageWidth : 0.0f) *
                     pageRect.size.width;
            vy = pageRect.origin.y + pageRect.size.height -
                 (pageHeight > 0.0f ? pendingTarget.y / pageHeight : 0.0f) *
                     pageRect.size.height;
            /* pageRect already includes the current pan: undo, then recenter. */
            ux = vx - panX;
            uy = vy - panY;
            nx = b.size.width * 0.5f - ux;
            ny = b.size.height * 0.5f - uy;
            limx = (pageRect.size.width - b.size.width) * 0.5f;
            limy = (pageRect.size.height - b.size.height) * 0.5f;
            if (limx < 0.0f) limx = 0.0f;
            if (limy < 0.0f) limy = 0.0f;
            if (nx < -limx) nx = -limx;
            if (nx > limx) nx = limx;
            if (ny < -limy) ny = -limy;
            if (ny > limy) ny = limy;
            hasPendingTarget = NO;
            if (nx != panX || ny != panY) {
                panX = nx;
                panY = ny;
                [self scheduleRender];
            }
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)workerResultReady:(AQXPreviewResult *)res
{
    id d;
    BOOL notify = NO;

    if (stopping) return;
    if (res->serial != latestSerial) return;
    if (res->ok) [self applyResult:res];
    if (res->docGeneration == pendingNotifyGeneration) {
        pendingNotifyGeneration = 0;
        notify = YES;
    }
    if (notify) {
        d = delegate;
        if (d && [d respondsToSelector:
                @selector(previewViewDidLoadPageCount:error:)]) {
            if (res->ok)
                [(id<AQXPreviewViewDelegate>)d
                    previewViewDidLoadPageCount:res->pageCount error:nil];
            else
                [(id<AQXPreviewViewDelegate>)d
                    previewViewDidLoadPageCount:0
                    error:@"Could not parse generated XDV"];
        }
    }
}

- (void)workerMain:(id)unused
{
    NSAutoreleasePool *outer = [[NSAutoreleasePool alloc] init];
    aqx_xdv *doc = NULL;
    unsigned long long loadedGen = 0;
    BOOL hasLoaded = NO;

    (void)unused;
    setpriority(PRIO_PROCESS, 0, 10);

    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        unsigned long serial;
        unsigned long long gen;
        NSData *data;
        NSString *root;
        int reqPage;
        float reqZoom, reqPanX, reqPanY, bw, bh;
        BOOL reqFit, stop, skip;
        AQXPreviewResult *res;

        [workerLock lockWhenCondition:1];
        stop = stopRequested;
        if (stop) {
            [workerLock unlockWithCondition:0];
            [pool release];
            break;
        }
        serial = sharedSerial;
        gen = sharedDocGeneration;
        data = [sharedXdv retain];
        root = [sharedTexmfRoot retain];
        reqPage = sharedPageIndex;
        reqZoom = sharedZoom;
        reqFit = sharedFit;
        reqPanX = sharedPanX;
        reqPanY = sharedPanY;
        bw = sharedBoundsW;
        bh = sharedBoundsH;
        [workerLock unlockWithCondition:0];

        if (!hasLoaded || gen != loadedGen) {
            const unsigned char *bytes;
            size_t len;
            bytes = data ? (const unsigned char *)[data bytes] : NULL;
            len = data ? (size_t)[data length] : 0;
            if (doc) {
                if (!bytes || len == 0 || !aqx_xdv_reopen(doc, bytes, len)) {
                    aqx_xdv_close(doc);
                    doc = NULL;
                }
            }
            if (!doc && bytes && len > 0)
                doc = aqx_xdv_open(bytes, len, root ? [root UTF8String] : "");
            loadedGen = gen;
            hasLoaded = YES;
        }

        if (!doc) {
            [workerLock lock];
            skip = (sharedSerial != serial || stopRequested);
            [workerLock unlock];
            if (!skip) {
                res = [[AQXPreviewResult alloc] init];
                res->serial = serial;
                res->docGeneration = gen;
                res->ok = NO;
                [self performSelectorOnMainThread:
                        @selector(workerResultReady:)
                                       withObject:res
                                    waitUntilDone:NO];
                [res release];
            }
            [data release];
            [root release];
            [pool release];
            continue;
        }

        [workerLock lock];
        skip = (sharedSerial != serial || stopRequested);
        [workerLock unlock];
        if (skip) {
            [data release];
            [root release];
            [pool release];
            continue;
        }

        res = [[AQXPreviewResult alloc] init];
        res->serial = serial;
        res->docGeneration = gen;
        res->ok = YES;
        res->pageCount = aqx_xdv_page_count(doc);

        if (res->pageCount > 0) {
            int page = reqPage;
            float pwpt, phpt;
            if (page < 0) page = 0;
            if (page >= res->pageCount) page = res->pageCount - 1;
            res->pageIndex = page;
            if (aqx_xdv_page_size(doc, page, &pwpt, &phpt, NULL) &&
                pwpt > 0.0f && phpt > 0.0f) {
                float bW = bw, bH = bh;
                float dz, pw, ph, cx, cy, x, y;
                float pan_x = reqPanX, pan_y = reqPanY;
                float vx0, vy0, vx1, vy1;
                float px0, py0, px1, py1;
                int ix0, iy0, ix1, iy1;

                if (bW < 1.0f) bW = 1.0f;
                if (bH < 1.0f) bH = 1.0f;
                res->pageWidth = pwpt;
                res->pageHeight = phpt;
                if (reqFit) {
                    float fw = (bW - 24.0f) / pwpt;
                    float fh = (bH - 24.0f) / phpt;
                    dz = fw < fh ? fw : fh;
                    if (dz < 0.1f) dz = 0.1f;
                } else {
                    dz = reqZoom;
                    if (dz < 0.05f) dz = 0.05f;
                }
                pw = pwpt * dz;
                ph = phpt * dz;
                if (pw <= bW) {
                    pan_x = 0.0f;
                } else {
                    float lim = (pw - bW) * 0.5f;
                    if (pan_x < -lim) pan_x = -lim;
                    if (pan_x > lim) pan_x = lim;
                }
                if (ph <= bH) {
                    pan_y = 0.0f;
                } else {
                    float lim = (ph - bH) * 0.5f;
                    if (pan_y < -lim) pan_y = -lim;
                    if (pan_y > lim) pan_y = lim;
                }
                res->panX = pan_x;
                res->panY = pan_y;
                cx = (bW - pw) * 0.5f;
                cy = (bH - ph) * 0.5f;
                x = cx + pan_x;
                y = cy + pan_y;
                x = (float)(int)(x >= 0.0f ? x + 0.5f : x - 0.5f);
                y = (float)(int)(y >= 0.0f ? y + 0.5f : y - 0.5f);
                res->pageRect = NSMakeRect(x, y, pw, ph);

                vx0 = x;
                vy0 = y;
                vx1 = x + pw;
                vy1 = y + ph;
                if (vx0 < 0.0f) vx0 = 0.0f;
                if (vy0 < 0.0f) vy0 = 0.0f;
                if (vx1 > bW) vx1 = bW;
                if (vy1 > bH) vy1 = bH;
                if (vx1 > vx0 && vy1 > vy0) {
                    ix0 = (int)vx0;
                    iy0 = (int)vy0;
                    ix1 = (int)(vx1 + 0.999f);
                    iy1 = (int)(vy1 + 0.999f);
                    if (ix0 < 0) ix0 = 0;
                    if (iy0 < 0) iy0 = 0;
                    if (ix1 > (int)bW) ix1 = (int)bW;
                    if (iy1 > (int)bH) iy1 = (int)bH;
                    if (ix1 > ix0 && iy1 > iy0) {
                        px0 = (ix0 - x) / dz;
                        px1 = (ix1 - x) / dz;
                        py0 = (y + ph - iy1) / dz;
                        py1 = (y + ph - iy0) / dz;
                        if (px0 < 0.0f) px0 = 0.0f;
                        if (py0 < 0.0f) py0 = 0.0f;
                        if (px1 > pwpt) px1 = pwpt;
                        if (py1 > phpt) py1 = phpt;
                        if (px1 > px0 && py1 > py0 &&
                            aqx_xdv_render_page_region(doc, page, dz,
                                                       px0, py0, px1, py1,
                                                       &res->bitmap)) {
                            res->imageRect = NSMakeRect((float)ix0, (float)iy0,
                                (float)res->bitmap.width,
                                (float)res->bitmap.height);
                        }
                    }
                }
            }
        }

        [self performSelectorOnMainThread:@selector(workerResultReady:)
                               withObject:res
                            waitUntilDone:NO];
        [res release];
        [data release];
        [root release];
        [pool release];
    }

    if (doc) aqx_xdv_close(doc);
    [workerDoneLock lock];
    [workerDoneLock unlockWithCondition:1];
    [outer release];
}

- (void)drawRect:(NSRect)dirty
{
    CGContextRef cg;
    NSRect b = [self bounds];
    (void)dirty;

    cg = (CGContextRef)[[NSGraphicsContext currentContext] graphicsPort];
    if (!cg) return;

    CGContextSaveGState(cg);
    CGContextSetRGBFillColor(cg, 0.76f, 0.78f, 0.80f, 1.0f);
    CGContextFillRect(cg, CGRectMake(0, 0, b.size.width, b.size.height));

    if (pageWidth > 0.0f && pageHeight > 0.0f &&
        pageRect.size.width > 0.0f && pageRect.size.height > 0.0f) {
        /* subtle page border/shadow, then white paper and the cropped image */
        CGContextSetRGBFillColor(cg, 0.25f, 0.25f, 0.27f, 0.45f);
        CGContextFillRect(cg, CGRectMake(pageRect.origin.x + 3.0f,
                                         pageRect.origin.y - 3.0f,
                                         pageRect.size.width,
                                         pageRect.size.height));
        CGContextSetRGBFillColor(cg, 1.0f, 1.0f, 1.0f, 1.0f);
        CGContextFillRect(cg, CGRectMake(pageRect.origin.x, pageRect.origin.y,
                                         pageRect.size.width,
                                         pageRect.size.height));
        if (image) {
            CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
            CGContextDrawImage(cg, CGRectMake(imageRect.origin.x,
                                              imageRect.origin.y,
                                              imageRect.size.width,
                                              imageRect.size.height),
                               (CGImageRef)image);
        }
        if (markerVisible && markerPage == pageIndex &&
            pageWidth > 0.0f && pageHeight > 0.0f) {
            float my;
            my = pageRect.origin.y + pageRect.size.height -
                 (markerPoint.y / pageHeight) * pageRect.size.height;
            /* Small triangle in the left margin, pointing at the target
               line, so it never covers the typeset text. */
            CGContextSetRGBFillColor(cg, 0.85f, 0.10f, 0.10f, 0.85f);
            CGContextMoveToPoint(cg, pageRect.origin.x - 10.0f, my - 4.0f);
            CGContextAddLineToPoint(cg, pageRect.origin.x - 10.0f, my + 4.0f);
            CGContextAddLineToPoint(cg, pageRect.origin.x - 3.0f, my);
            CGContextClosePath(cg);
            CGContextFillPath(cg);
        }
    }
    CGContextRestoreGState(cg);
}

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent
{
    (void)theEvent;
    return YES;
}

- (void)mouseDown:(NSEvent *)theEvent
{
    dragPoint = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    dragging = YES;
}

- (void)mouseDragged:(NSEvent *)theEvent
{
    NSPoint p;
    if (!dragging) return;
    p = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    panX += p.x - dragPoint.x;
    panY += p.y - dragPoint.y;
    dragPoint = p;
    [self invalidateRender];
}

- (void)mouseUp:(NSEvent *)theEvent
{
    (void)theEvent;
    dragging = NO;
}

- (void)scrollWheel:(NSEvent *)theEvent
{
    float dx = [theEvent deltaX];
    float dy = [theEvent deltaY];
    if (dx == 0.0f && dy == 0.0f) return;
    panX -= dx * 12.0f;
    panY -= dy * 12.0f;
    [self invalidateRender];
}

@end
