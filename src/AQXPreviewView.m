/*
 * AQXPreviewView.m -- native AppKit page preview backed by aqx_xdv.
 */
#import "AQXPreviewView.h"
#include <CoreGraphics/CGContext.h>
#include <CoreFoundation/CFBase.h>
#include <string.h>

@implementation AQXPreviewView

- (id)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        doc = NULL;
        memset(&bitmap, 0, sizeof(bitmap));
        image = NULL;
        pageIndex = 0;
        pageWidth = 0.0f;
        pageHeight = 0.0f;
        zoom = 1.0f;
        fitToWindow = YES;
        panX = panY = 0.0f;
        imageRect = NSZeroRect;
        pageRect = NSZeroRect;
        renderValid = NO;
        renderedBounds = NSZeroSize;
        renderedPage = -1;
        renderedZoom = 0.0f;
        renderedFit = YES;
        dragPoint = NSZeroPoint;
        dragging = NO;
    }
    return self;
}

- (void)dealloc
{
    if (image) CGImageRelease((CGImageRef)image);
    aqx_page_bitmap_free(&bitmap);
    if (doc) aqx_xdv_close(doc);
    [super dealloc];
}

- (void)clearImage
{
    if (image) {
        CGImageRelease((CGImageRef)image);
        image = NULL;
    }
    aqx_page_bitmap_free(&bitmap);
    pageWidth = 0.0f;
    pageHeight = 0.0f;
    renderValid = NO;
}

- (void)invalidateRender
{
    renderValid = NO;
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

- (void)renderForBounds:(NSRect)b
{
    float dz, pw, ph, cx, cy, x, y;
    float vx0, vy0, vx1, vy1;
    float px0, py0, px1, py1;
    int ix0, iy0, ix1, iy1;
    CGColorSpaceRef cs;
    CGDataProviderRef provider;
    size_t nbytes;

    [self clearImage];
    renderValid = YES;
    renderedBounds = b.size;
    renderedPage = pageIndex;
    renderedFit = fitToWindow;

    if (!doc) return;
    if (!aqx_xdv_page_size(doc, pageIndex, &pageWidth, &pageHeight, NULL))
        return;

    dz = fitToWindow ? [self fitZoom] : zoom;
    if (dz < 0.05f) dz = 0.05f;
    renderedZoom = dz;

    pw = pageWidth * dz;
    ph = pageHeight * dz;

    if (pw <= b.size.width) {
        panX = 0.0f;
    } else {
        float lim = (pw - b.size.width) * 0.5f;
        if (panX < -lim) panX = -lim;
        if (panX > lim) panX = lim;
    }
    if (ph <= b.size.height) {
        panY = 0.0f;
    } else {
        float lim = (ph - b.size.height) * 0.5f;
        if (panY < -lim) panY = -lim;
        if (panY > lim) panY = lim;
    }

    cx = (b.size.width - pw) * 0.5f;
    cy = (b.size.height - ph) * 0.5f;
    x = cx + panX;
    y = cy + panY;
    /* Snap the page origin to whole view pixels.  The crop below uses the
       same origin, so glyph edges land on the destination pixel grid. */
    x = (float)(int)(x >= 0.0f ? x + 0.5f : x - 0.5f);
    y = (float)(int)(y >= 0.0f ? y + 0.5f : y - 0.5f);
    pageRect = NSMakeRect(x, y, pw, ph);

    vx0 = x;
    vy0 = y;
    vx1 = x + pw;
    vy1 = y + ph;
    if (vx0 < 0.0f) vx0 = 0.0f;
    if (vy0 < 0.0f) vy0 = 0.0f;
    if (vx1 > b.size.width) vx1 = b.size.width;
    if (vy1 > b.size.height) vy1 = b.size.height;
    if (vx1 <= vx0 || vy1 <= vy0) return;

    /* Use an integer pixel rectangle for the destination.  The crop is
       computed from that same rectangle, so the bitmap lands 1:1 on screen. */
    ix0 = (int)vx0;
    iy0 = (int)vy0;
    ix1 = (int)(vx1 + 0.999f);
    iy1 = (int)(vy1 + 0.999f);
    if (ix0 < 0) ix0 = 0;
    if (iy0 < 0) iy0 = 0;
    if (ix1 > (int)b.size.width) ix1 = (int)b.size.width;
    if (iy1 > (int)b.size.height) iy1 = (int)b.size.height;
    if (ix1 <= ix0 || iy1 <= iy0) return;

    px0 = (ix0 - x) / dz;
    px1 = (ix1 - x) / dz;
    py0 = (y + ph - iy1) / dz;
    py1 = (y + ph - iy0) / dz;
    if (px0 < 0.0f) px0 = 0.0f;
    if (py0 < 0.0f) py0 = 0.0f;
    if (px1 > pageWidth) px1 = pageWidth;
    if (py1 > pageHeight) py1 = pageHeight;

    if (!aqx_xdv_render_page_region(doc, pageIndex, dz, px0, py0, px1, py1,
                                    &bitmap))
        return;

    nbytes = (size_t)bitmap.width * (size_t)bitmap.height * 4;
    cs = CGColorSpaceCreateDeviceRGB();
    provider = CGDataProviderCreateWithData(NULL, bitmap.pixels, nbytes, NULL);
    if (cs && provider) {
        image = (void *)CGImageCreate((size_t)bitmap.width,
                                      (size_t)bitmap.height,
                                      8, 32, (size_t)bitmap.width * 4, cs,
                                      kCGImageAlphaNoneSkipLast, provider, NULL,
                                      0, kCGRenderingIntentDefault);
    }
    if (provider) CGDataProviderRelease(provider);
    if (cs) CGColorSpaceRelease(cs);

    imageRect = NSMakeRect(ix0, iy0, (float)bitmap.width, (float)bitmap.height);
}

- (void)ensureImageForBounds:(NSRect)b
{
    if (renderValid && renderedBounds.width == b.size.width &&
        renderedBounds.height == b.size.height &&
        renderedPage == pageIndex && renderedFit == fitToWindow &&
        (!fitToWindow ? renderedZoom == zoom : 1))
        return;
    [self renderForBounds:b];
}

- (BOOL)loadXdv:(const unsigned char *)bytes length:(size_t)len
        texmfRoot:(const char *)root
{
    if (!bytes || len == 0) return NO;
    if (doc) {
        if (!aqx_xdv_reopen(doc, bytes, len)) {
            aqx_xdv_close(doc);
            doc = aqx_xdv_open(bytes, len, root);
        }
    } else {
        doc = aqx_xdv_open(bytes, len, root);
    }
    if (!doc) return NO;
    pageIndex = 0;
    fitToWindow = YES;
    panX = panY = 0.0f;
    zoom = 1.0f;
    [self invalidateRender];
    return YES;
}

- (void)setDocument:(aqx_xdv *)newDoc
{
    if (doc == newDoc) return;
    if (doc) aqx_xdv_close(doc);
    doc = newDoc;
    pageIndex = 0;
    fitToWindow = YES;
    panX = panY = 0.0f;
    zoom = 1.0f;
    [self invalidateRender];
}

- (int)pageCount
{
    return doc ? aqx_xdv_page_count(doc) : 0;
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

    [self ensureImageForBounds:b];

    if (doc && pageWidth > 0.0f && pageHeight > 0.0f) {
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
