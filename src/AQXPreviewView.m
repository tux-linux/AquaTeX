/*
 * AQXPreviewView.m -- native AppKit page preview backed by aqx_xdv.
 *
 * XDV parsing and page rasterization run on a dedicated worker thread.  The
 * main thread only updates lightweight view state and draws the latest
 * completed bitmap, so typing remains responsive even during expensive
 * viewport updates or cold font loading.
 */
#import "AQXPreviewView.h"
#import "AQXDebug.h"
#import "AQXCompat.h"
#include "aqx_policy.h"
#include <CoreGraphics/CGContext.h>
#include <CoreFoundation/CFBase.h>
#include <string.h>
#include <sys/time.h>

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
    BOOL hasTarget;
    NSPoint target;
    float boxX0, boxY0, boxX1, boxY1;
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
- (void)updateMarkerOverlay;
- (void)notifyPageChanged;
- (void)releaseImage;
- (NSSize)contentSize;
- (void)layoutScrollers;
- (void)updateScrollers;
- (void)scrollerChanged:(id)sender;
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
        cropToContent = NO;
        cropFitWidth = YES;
        viewBoxX0 = viewBoxY0 = viewBoxX1 = viewBoxY1 = 0.0f;
        panX = panY = 0.0f;
        panYLimit = 0.0f;
        imageRect = NSZeroRect;
        pageRect = NSZeroRect;
        dragPoint = NSZeroPoint;
        dragging = NO;
        hasDocument = NO;
        stopping = NO;
        delegate = nil;
        markerPage = -1;
        markerPoint = NSZeroPoint;
        markerVisible = NO;
        showHScroller = NO;
        showVScroller = NO;
        hScroller = [[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, 100, 15)];
        vScroller = [[NSScroller alloc] initWithFrame:NSMakeRect(0, 0, 15, 100)];
        [hScroller setTarget:self];
        [hScroller setAction:@selector(scrollerChanged:)];
        [hScroller setEnabled:YES];
        [vScroller setTarget:self];
        [vScroller setAction:@selector(scrollerChanged:)];
        [vScroller setEnabled:YES];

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
        sharedHasTarget = NO;
        sharedTarget = NSZeroPoint;
        sharedZoom = 1.0f;
        sharedFit = YES;
        sharedCrop = NO;
        sharedCropFitWidth = YES;
        sharedPanX = sharedPanY = 0.0f;
        sharedPanYLimit = 0.0f;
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
    [hScroller release];
    [vScroller release];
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

- (void)scheduleRenderTarget:(BOOL)hasTarget target:(NSPoint)pt
{
    NSSize b;
    if (!hasDocument || stopping) return;
    b = [self contentSize];
    [workerLock lock];
    sharedSerial++;
    latestSerial = sharedSerial;
    sharedPageIndex = pageIndex;
    sharedHasTarget = hasTarget;
    sharedTarget = pt;
    sharedZoom = zoom;
    sharedFit = fitToWindow;
    sharedCrop = cropToContent;
    sharedCropFitWidth = cropFitWidth;
    sharedPanX = panX;
    sharedPanY = panY;
    sharedPanYLimit = panYLimit;
    sharedBoundsW = (float)b.width;
    sharedBoundsH = (float)b.height;
    [workerLock unlockWithCondition:1];
}

- (void)scheduleRender
{
    [self scheduleRenderTarget:NO target:NSZeroPoint];
}

- (void)invalidateRender
{
    [self scheduleRender];
    [self setNeedsDisplay:YES];
}

- (NSSize)contentSize
{
    NSSize b = [self bounds].size;
    if (showVScroller && b.width > 15.0f) b.width -= 15.0f;
    if (showHScroller && b.height > 15.0f) b.height -= 15.0f;
    if (b.width < 1.0f) b.width = 1.0f;
    if (b.height < 1.0f) b.height = 1.0f;
    return b;
}

- (void)layoutScrollers
{
    NSRect b = [self bounds];
    float sw = 15.0f;
    NSRect hf, vf;
    if (showHScroller) {
        hf = NSMakeRect(0.0f, 0.0f,
                        b.size.width - (showVScroller ? sw : 0.0f), sw);
        [hScroller setFrame:hf];
        if (![hScroller superview]) [self addSubview:hScroller];
    } else if ([hScroller superview]) {
        [hScroller removeFromSuperview];
    }
    if (showVScroller) {
        vf = NSMakeRect(b.size.width - sw,
                        showHScroller ? sw : 0.0f,
                        sw,
                        b.size.height - (showHScroller ? sw : 0.0f));
        [vScroller setFrame:vf];
        if (![vScroller superview]) [self addSubview:vScroller];
    } else if ([vScroller superview]) {
        [vScroller removeFromSuperview];
    }
    [self setNeedsDisplay:YES];
}

- (void)updateScrollers
{
    NSSize b = [self bounds].size;
    NSSize cs;
    BOOL wantH = NO, wantV = NO;
    float pw = pageRect.size.width, ph = pageRect.size.height;
    float hval = 0.0f, vval = 0.0f;
    float hprop = 1.0f, vprop = 1.0f;
    if (!hasDocument || !image || pw <= 0.0f || ph <= 0.0f) {
        if (showHScroller || showVScroller) {
            showHScroller = NO;
            showVScroller = NO;
            [self layoutScrollers];
        }
        return;
    }
    if (!cropToContent) {
        float sw = 15.0f;
        if (ph > b.height + 0.5f) wantV = YES;
        if (pw > b.width - (wantV ? sw : 0.0f) + 0.5f) wantH = YES;
        if (wantH && ph > b.height - sw + 0.5f) wantV = YES;
    }
    (void)cs;
    if (wantH != showHScroller || wantV != showVScroller) {
        showHScroller = wantH;
        showVScroller = wantV;
        [self layoutScrollers];
        if (hasDocument) {
            [self scheduleRender];
            return;
        }
    }
    cs = [self contentSize];
    if (pw > cs.width + 0.5f) {
        float lim = (pw - cs.width) * 0.5f;
        hprop = cs.width / pw;
        hval = 1.0f - (panX + lim) / (2.0f * lim);
        if (hval < 0.0f) hval = 0.0f;
        if (hval > 1.0f) hval = 1.0f;
    }
    if (ph > cs.height + 0.5f) {
        float lim = (ph - cs.height) * 0.5f;
        vprop = cs.height / ph;
        vval = (panY + lim) / (2.0f * lim);
        if (vval < 0.0f) vval = 0.0f;
        if (vval > 1.0f) vval = 1.0f;
    }
    [hScroller setFloatValue:hval knobProportion:hprop];
    [vScroller setFloatValue:vval knobProportion:vprop];
    [hScroller setNeedsDisplay:YES];
    [vScroller setNeedsDisplay:YES];
}

- (void)scrollerChanged:(id)sender
{
    NSSize cs = [self contentSize];
    float val = [sender floatValue];
    if (sender == hScroller) {
        float lim = (pageRect.size.width - cs.width) * 0.5f;
        if (lim < 0.0f) lim = 0.0f;
        panX = lim - val * 2.0f * lim;
    } else if (sender == vScroller) {
        float lim = (pageRect.size.height - cs.height) * 0.5f;
        if (lim < 0.0f) lim = 0.0f;
        panY = val * 2.0f * lim - lim;
    }
    [self invalidateRender];
}

- (void)setFrameSize:(NSSize)newSize
{
    NSSize oldSize = [self frame].size;
    [super setFrameSize:newSize];
    if (oldSize.width != newSize.width || oldSize.height != newSize.height) {
        panX = panY = 0.0f;
        panYLimit = 0.0f;
        [self layoutScrollers];
        [self invalidateRender];
    }
}

- (void)setFrame:(NSRect)frame
{
    NSRect oldFrame = [self frame];
    [super setFrame:frame];
    if (oldFrame.size.width != frame.size.width ||
        oldFrame.size.height != frame.size.height) {
        panX = panY = 0.0f;
        panYLimit = 0.0f;
        [self layoutScrollers];
        [self invalidateRender];
    }
}

- (float)fitZoom
{
    NSSize b = [self contentSize];
    float fw, fh;
    if (pageWidth <= 0.0f || pageHeight <= 0.0f) return 1.0f;
    fw = (b.width - 24.0f) / pageWidth;
    fh = (b.height - 24.0f) / pageHeight;
    if (fw > fh) fw = fh;
    if (fw < 0.1f) fw = 0.1f;
    return fw;
}

- (BOOL)loadXdv:(const unsigned char *)bytes length:(size_t)len
        texmfRoot:(const char *)root
             page:(int)page
        hasTarget:(BOOL)hasTarget
           target:(NSPoint)pt
{
    NSData *data;
    NSString *rootStr;

    aqx_log("loadXdv entry len=%lu page=%d hasTarget=%d",
            (unsigned long)len, page, hasTarget);
    if (!bytes || len == 0) return NO;
    data = [[NSData alloc] initWithBytes:bytes length:len];
    if (!data) return NO;
    if (root && *root)
        rootStr = [[NSString alloc] initWithUTF8String:root];
    else
        rootStr = [[NSString alloc] init];
    if (!rootStr) rootStr = [[NSString alloc] init];

    if (!hasDocument) {
        pageIndex = 0;
        pageCount = 0;
        zoom = 1.0f;
        fitToWindow = YES;
        panX = panY = 0.0f;
        panYLimit = 0.0f;
        markerVisible = NO;
    }
    if (page >= 0) {
        if (page != pageIndex) {
            panX = panY = 0.0f;
            panYLimit = 0.0f;
        }
        pageIndex = page;
    }
    [workerLock lock];
    [sharedXdv release];
    sharedXdv = data; /* retains the alloc'd object */
    [sharedTexmfRoot release];
    sharedTexmfRoot = rootStr;
    sharedDocGeneration++;
    pendingNotifyGeneration = sharedDocGeneration;
    sharedPageIndex = pageIndex;
    sharedHasTarget = hasTarget;
    sharedTarget = pt;
    sharedZoom = zoom;
    sharedFit = fitToWindow;
    sharedCrop = cropToContent;
    sharedCropFitWidth = cropFitWidth;
    sharedPanX = panX;
    sharedPanY = panY;
    sharedPanYLimit = panYLimit;
    sharedBoundsW = (float)[self contentSize].width;
    sharedBoundsH = (float)[self contentSize].height;
    sharedSerial++;
    latestSerial = sharedSerial;
    [workerLock unlockWithCondition:1];

    hasDocument = YES;
    [self updateMarkerOverlay];
    return YES;
}

- (void)refreshRendering
{
    if (hasDocument) [self invalidateRender];
}

- (void)resetViewState
{
    [workerLock lock];
    sharedSerial++;
    latestSerial = sharedSerial;
    pendingNotifyGeneration = 0;
    sharedHasTarget = NO;
    [workerLock unlock];

    hasDocument = NO;
    pageIndex = 0;
    pageCount = 0;
    pageWidth = 0.0f;
    pageHeight = 0.0f;
    viewBoxX0 = viewBoxY0 = viewBoxX1 = viewBoxY1 = 0.0f;
    zoom = 1.0f;
    fitToWindow = YES;
    panX = panY = 0.0f;
    panYLimit = 0.0f;
    markerVisible = NO;
    markerPage = -1;
    pageRect = NSZeroRect;
    imageRect = NSZeroRect;
    [self releaseImage];
    showHScroller = NO;
    showVScroller = NO;
    [self layoutScrollers];
    [self updateMarkerOverlay];
    [self notifyPageChanged];
    [self setNeedsDisplay:YES];
}

- (BOOL)getMarkerScreenY:(float *)outY
{
    float frac, my, bh;
    if (!markerVisible || markerPage != pageIndex) return NO;
    if (pageRect.size.height <= 0.0f) return NO;
    if (viewBoxY1 <= viewBoxY0) return NO;
    frac = (markerPoint.y - viewBoxY0) / (viewBoxY1 - viewBoxY0);
    if (frac < 0.0f) frac = 0.0f;
    if (frac > 1.0f) frac = 1.0f;
    my = pageRect.origin.y + pageRect.size.height * (1.0f - frac);
    bh = [self contentSize].height;
    if (my < 0.0f) my = 0.0f;
    if (my > bh) my = bh;
    if (outY) *outY = my;
    return YES;
}

- (void)updateMarkerOverlay
{
    id d = delegate;
    if (d && [d respondsToSelector:@selector(previewViewDidUpdateMarker:)])
        [(id<AQXPreviewViewDelegate>)d previewViewDidUpdateMarker:self];
}

- (void)notifyPageChanged
{
    id d = delegate;
    if (d && [d respondsToSelector:@selector(previewViewDidChangePage:)])
        [(id<AQXPreviewViewDelegate>)d previewViewDidChangePage:self];
}

- (void)clearMarker
{
    markerVisible = NO;
    markerPage = -1;
    [self updateMarkerOverlay];
}

- (void)setCropToContent:(BOOL)flag
{
    if (cropToContent == flag) return;
    cropToContent = flag;
    if (flag) { fitToWindow = YES; zoom = 1.0f; }
    panX = panY = 0.0f;
    panYLimit = 0.0f;
    if (hasDocument) [self invalidateRender];
}

- (BOOL)cropToContent
{
    return cropToContent;
}

- (void)setCropFitWidth:(BOOL)flag
{
    if (cropFitWidth == flag) return;
    cropFitWidth = flag;
    panY = 0.0f;
    panYLimit = 0.0f;
    if (hasDocument) [self invalidateRender];
}

- (BOOL)cropFitWidth
{
    return cropFitWidth;
}

- (void)setZoomFactor:(float)z
{
    if (z < 0.05f) z = 0.05f;
    if (z > 10.0f) z = 10.0f;
    zoom = z;
    fitToWindow = NO;
    cropToContent = NO;
    panX = panY = 0.0f;
    panYLimit = 0.0f;
    if (hasDocument) [self invalidateRender];
}

- (int)pageCount
{
    return pageCount;
}

- (int)pageNumber
{
    return pageIndex + 1;
}

- (NSSize)pageSize
{
    return NSMakeSize(pageWidth, pageHeight);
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
    panYLimit = 0.0f;
    [self updateMarkerOverlay];
    [self notifyPageChanged];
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
    NSSize b = [self contentSize];
    BOOL needRender = NO;

    if (page < 0) page = 0;
    if (pageCount > 0 && page >= pageCount) page = pageCount - 1;
    markerPage = page;
    markerPoint = pt;
    markerVisible = YES;
    if (pageCount <= 0 || pageWidth <= 0.0f || pageHeight <= 0.0f ||
        pageRect.size.width <= 0.0f || pageRect.size.height <= 0.0f) {
        [self updateMarkerOverlay];
        [self setNeedsDisplay:YES];
        return;
    }
    if (page != pageIndex) {
        pageIndex = page;
        panX = 0.0f;
        panY = 0.0f;
        panYLimit = 0.0f;
        markerVisible = NO;
        [self updateMarkerOverlay];
        [self notifyPageChanged];
        [self displayIfNeeded];
        [self scheduleRenderTarget:YES target:pt];
        return;
    }
    {
        float fbx = (viewBoxX1 > viewBoxX0) ? (viewBoxX1 - viewBoxX0) : pageWidth;
        float fby = (viewBoxY1 > viewBoxY0) ? (viewBoxY1 - viewBoxY0) : pageHeight;
        float vx = pageRect.origin.x +
                   ((pt.x - viewBoxX0) / fbx) * pageRect.size.width;
        float vy = pageRect.origin.y + pageRect.size.height -
                   ((pt.y - viewBoxY0) / fby) * pageRect.size.height;
        float margin = 16.0f;
        if (vx < margin || vx > b.width - margin ||
            vy < margin || vy > b.height - margin) {
            float nx = panX + (b.width * 0.5f - vx);
            float ny = panY + (b.height * 0.5f - vy);
            float limx = (pageRect.size.width - b.width) * 0.5f;
            float limy = (pageRect.size.height - b.height) * 0.5f;
            if (limx < 0.0f) limx = 0.0f;
            if (limy < 0.0f) limy = 0.0f;
            if (nx < -limx) nx = -limx;
            if (nx > limx) nx = limx;
            if (ny < -limy) ny = -limy;
            if (ny > limy) ny = limy;
            if (nx != panX || ny != panY) {
                panX = nx;
                panY = ny;
                needRender = YES;
            }
        }
    }
    [self updateMarkerOverlay];
    if (needRender) {
        [self setNeedsDisplay:YES];
        [self scheduleRender];
    } else {
        /* Timer-driven sync updates must repaint now; otherwise AppKit
           waits for the next key/mouse event and the marker lags a line. */
        [self displayIfNeeded];
    }
}

- (void)zoomIn
{
    float cur = fitToWindow ? [self fitZoom] : zoom;
    zoom = cur * 1.25f;
    fitToWindow = NO;
    cropToContent = NO;
    panX = panY = 0.0f;
    panYLimit = 0.0f;
    [self invalidateRender];
}

- (void)zoomOut
{
    float cur = fitToWindow ? [self fitZoom] : zoom;
    zoom = cur / 1.25f;
    if (zoom < 0.15f) zoom = 0.15f;
    fitToWindow = NO;
    cropToContent = NO;
    panX = panY = 0.0f;
    panYLimit = 0.0f;
    [self invalidateRender];
}

- (void)zoomToFit
{
    fitToWindow = YES;
    cropToContent = NO;
    panX = panY = 0.0f;
    panYLimit = 0.0f;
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
    viewBoxX0 = res->boxX0;
    viewBoxY0 = res->boxY0;
    viewBoxX1 = res->boxX1;
    viewBoxY1 = res->boxY1;
    panX = res->panX;
    panY = res->panY;
    {
        float bh = [self contentSize].height;
        float h = (res->ok && res->pageCount > 0) ? res->pageRect.size.height
                                                 : 0.0f;
        panYLimit = (h > bh) ? (h - bh) * 0.5f : 0.0f;
    }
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
                                              kCGImageAlphaPremultipliedFirst,
                                              provider, NULL,
                                              0, kCGRenderingIntentDefault);
            }
            if (provider) CGDataProviderRelease(provider);
            if (cs) CGColorSpaceRelease(cs);
            imageRect = res->imageRect;
        }
        if (res->hasTarget) {
            markerPage = res->pageIndex;
            markerPoint = res->target;
            markerVisible = YES;
        }
    } else {
        markerVisible = NO;
    }
    [self updateScrollers];
    [self updateMarkerOverlay];
    [self notifyPageChanged];
    [self setNeedsDisplay:YES];
}

- (void)workerResultReady:(AQXPreviewResult *)res
{
    id d;
    BOOL notify = NO;

    aqx_log("workerResultReady serial=%lu/%lu ok=%d gen=%lu pages=%d bitmap=%dx%d",
            res->serial, latestSerial, res->ok,
            (unsigned long)res->docGeneration,
            res->pageCount, res->bitmap.width, res->bitmap.height);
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
    float cachedBox[4];
    int cachedBoxPage = -1;
    BOOL cachedBoxValid = NO;

    (void)unused;
    AQXLowerCurrentThreadPriority();

    for (;;) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        unsigned long serial;
        unsigned long long gen;
        NSData *data;
        NSString *root;
        int reqPage;
        float reqZoom, reqPanX, reqPanY, reqPanYLimit, bw, bh;
        BOOL reqFit, reqCrop, reqCropFitWidth, reqHasTarget, stop, skip;
        NSPoint reqTarget;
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
        reqHasTarget = sharedHasTarget;
        reqTarget = sharedTarget;
        reqZoom = sharedZoom;
        reqFit = sharedFit;
        reqCrop = sharedCrop;
        reqCropFitWidth = sharedCropFitWidth;
        reqPanX = sharedPanX;
        reqPanY = sharedPanY;
        reqPanYLimit = sharedPanYLimit;
        bw = sharedBoundsW;
        bh = sharedBoundsH;
        [workerLock unlockWithCondition:0];

        if (!hasLoaded || gen != loadedGen) {
            const unsigned char *bytes;
            size_t len;
            bytes = data ? (const unsigned char *)[data bytes] : NULL;
            len = data ? (size_t)[data length] : 0;
            aqx_log("worker load doc gen=%lu len=%lu", (unsigned long)gen,
                    (unsigned long)len);
            if (doc) {
                if (!bytes || len == 0 || !aqx_xdv_reopen(doc, bytes, len)) {
                    aqx_log("worker reopen failed");
                    aqx_xdv_close(doc);
                    doc = NULL;
                }
            }
            if (!doc && bytes && len > 0) {
                doc = aqx_xdv_open(bytes, len, root ? [root UTF8String] : "");
                aqx_log("worker aqx_xdv_open -> %p", doc);
            }
            loadedGen = gen;
            cachedBoxValid = NO;
            cachedBoxPage = -1;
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
                float bx0, by0, bx1, by1, ew, eh;

                if (bW < 1.0f) bW = 1.0f;
                if (bH < 1.0f) bH = 1.0f;
                bx0 = 0.0f; by0 = 0.0f; bx1 = pwpt; by1 = phpt;
                res->pageWidth = pwpt;
                res->pageHeight = phpt;
                if (reqCrop) {
                    if (!cachedBoxValid || cachedBoxPage != page) {
                        if (aqx_xdv_page_content_bbox(doc, page,
                                &cachedBox[0], &cachedBox[1],
                                &cachedBox[2], &cachedBox[3])) {
                            cachedBoxValid = YES;
                        } else {
                            cachedBoxValid = NO;
                        }
                        cachedBoxPage = page;
                    }
                    if (cachedBoxValid) {
                        float pad = 12.0f;
                        float cx0 = cachedBox[0] - pad;
                        float cy0 = cachedBox[1] - pad;
                        float cx1 = cachedBox[2] + pad;
                        float cy1 = cachedBox[3] + pad;
                        if (cx0 < 0.0f) cx0 = 0.0f;
                        if (cy0 < 0.0f) cy0 = 0.0f;
                        if (cx1 > pwpt) cx1 = pwpt;
                        if (cy1 > phpt) cy1 = phpt;
                        if (cx1 - cx0 > 1.0f && cy1 - cy0 > 1.0f) {
                            bx0 = cx0; by0 = cy0;
                            bx1 = cx1; by1 = cy1;
                        }
                    }
                }
                res->boxX0 = bx0;
                res->boxY0 = by0;
                res->boxX1 = bx1;
                res->boxY1 = by1;
                ew = bx1 - bx0;
                eh = by1 - by0;
                if (ew <= 0.0f) ew = pwpt;
                if (eh <= 0.0f) eh = phpt;
                if (reqFit) {
                    float margin = reqCrop ? 0.0f : 24.0f;
                    float fw = (bW - margin) / ew;
                    if (reqCrop && reqCropFitWidth) {
                        dz = fw;
                        if (dz > 8.0f) dz = 8.0f;
                        if (dz < 0.1f) dz = 0.1f;
                    } else {
                        float fh = (bH - margin) / eh;
                        dz = fw < fh ? fw : fh;
                        if (dz < 0.1f) dz = 0.1f;
                        if (reqCrop && dz > 6.0f) dz = 6.0f;
                    }
                } else {
                    dz = reqZoom;
                    if (dz < 0.05f) dz = 0.05f;
                }
                pw = ew * dz;
                ph = eh * dz;
                if (reqCrop && reqCropFitWidth && reqFit) {
                    float newlim = ph > bH ? (ph - bH) * 0.5f : 0.0f;
                    pan_y = aqx_preserved_fit_pan_y(pan_y, reqPanYLimit,
                                                    newlim);
                }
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
                cx = (bW - pw) * 0.5f;
                cy = (bH - ph) * 0.5f;
                if (reqHasTarget) {
                    float tx, ty, margin = 16.0f;
                    float fx = ew > 0.0f ? (reqTarget.x - bx0) / ew : 0.0f;
                    float fy = eh > 0.0f ? (reqTarget.y - by0) / eh : 0.0f;
                    if (fx < 0.0f) fx = 0.0f;
                    if (fx > 1.0f) fx = 1.0f;
                    if (fy < 0.0f) fy = 0.0f;
                    if (fy > 1.0f) fy = 1.0f;
                    tx = cx + pan_x + fx * pw;
                    ty = cy + pan_y + (1.0f - fy) * ph;
                    if (tx < margin || tx > bW - margin ||
                        ty < margin || ty > bH - margin) {
                        pan_x = bW * 0.5f - (cx + fx * pw);
                        pan_y = bH * 0.5f - (cy + (1.0f - fy) * ph);
                        if (pw <= bW) pan_x = 0.0f;
                        else {
                            float lim = (pw - bW) * 0.5f;
                            if (pan_x < -lim) pan_x = -lim;
                            if (pan_x > lim) pan_x = lim;
                        }
                        if (ph <= bH) pan_y = 0.0f;
                        else {
                            float lim = (ph - bH) * 0.5f;
                            if (pan_y < -lim) pan_y = -lim;
                            if (pan_y > lim) pan_y = lim;
                        }
                    }
                    res->hasTarget = YES;
                    res->target = reqTarget;
                }
                res->panX = pan_x;
                res->panY = pan_y;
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
                        px0 = bx0 + (ix0 - x) / dz;
                        px1 = bx0 + (ix1 - x) / dz;
                        py0 = by0 + (y + ph - iy1) / dz;
                        py1 = by0 + (y + ph - iy0) / dz;
                        if (px0 < bx0) px0 = bx0;
                        if (py0 < by0) py0 = by0;
                        if (px1 > bx1) px1 = bx1;
                        if (py1 > by1) py1 = by1;
                        aqx_log("worker render page=%d zoom=%.3f rect=%.1f,%.1f,%.1f,%.1f",
                                page, dz, px0, py0, px1, py1);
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

        aqx_log("worker posting result ok=%d pages=%d serial=%lu",
                res->ok, res->pageCount, res->serial);
        [self performSelectorOnMainThread:@selector(workerResultReady:)
                               withObject:res
                            waitUntilDone:NO];
        [res release];
        [data release];
        [root release];
        [pool release];
    }

    aqx_log("worker exit");
    if (doc) aqx_xdv_close(doc);
    [workerDoneLock lock];
    [workerDoneLock unlockWithCondition:1];
    [outer release];
}

- (void)drawRect:(NSRect)dirty
{
    CGContextRef cg;

    cg = (CGContextRef)[[NSGraphicsContext currentContext] graphicsPort];
    if (!cg) return;

    CGContextSaveGState(cg);
    CGContextSetRGBFillColor(cg, 0.76f, 0.78f, 0.80f, 1.0f);
    CGContextFillRect(cg, CGRectMake(dirty.origin.x, dirty.origin.y,
                                     dirty.size.width, dirty.size.height));

    if (pageWidth > 0.0f && pageHeight > 0.0f &&
        pageRect.size.width > 0.0f && pageRect.size.height > 0.0f &&
        NSIntersectsRect(dirty, pageRect)) {
        if (image) {
            /* The bitmap already carries the white paper; paint only the
               thin shadow strips instead of filling the page twice. */
            if (!cropToContent) {
                CGContextSetRGBFillColor(cg, 0.25f, 0.25f, 0.27f, 0.45f);
                CGContextFillRect(cg, CGRectMake(
                    pageRect.origin.x + pageRect.size.width,
                    pageRect.origin.y - 3.0f, 3.0f, pageRect.size.height));
                CGContextFillRect(cg, CGRectMake(
                    pageRect.origin.x + 3.0f, pageRect.origin.y - 3.0f,
                    pageRect.size.width, 3.0f));
            }
        } else {
            if (!cropToContent) {
                CGContextSetRGBFillColor(cg, 0.25f, 0.25f, 0.27f, 0.45f);
                CGContextFillRect(cg, CGRectMake(pageRect.origin.x + 3.0f,
                                                 pageRect.origin.y - 3.0f,
                                                 pageRect.size.width,
                                                 pageRect.size.height));
            }
            CGContextSetRGBFillColor(cg, 1.0f, 1.0f, 1.0f, 1.0f);
            CGContextFillRect(cg, CGRectMake(pageRect.origin.x,
                                             pageRect.origin.y,
                                             pageRect.size.width,
                                             pageRect.size.height));
        }
        /* Only touch the page bitmap when the dirty rect actually overlaps
           it; marker-only repaints stay cheap. */
        if (image && NSIntersectsRect(dirty, imageRect)) {
            CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
            CGContextDrawImage(cg, CGRectMake(imageRect.origin.x,
                                              imageRect.origin.y,
                                              imageRect.size.width,
                                              imageRect.size.height),
                               (CGImageRef)image);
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
