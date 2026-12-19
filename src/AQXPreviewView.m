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
}

- (void)renderCurrentPage
{
    CGColorSpaceRef cs;
    CGDataProviderRef provider;
    size_t nbytes;

    [self clearImage];
    if (!doc) {
        [self setNeedsDisplay:YES];
        return;
    }
    if (!aqx_xdv_page_size(doc, pageIndex, &pageWidth, &pageHeight, NULL))
        return;
    if (!aqx_xdv_render_page(doc, pageIndex, 2.0f, &bitmap))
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
    [self setNeedsDisplay:YES];
}

- (void)setDocument:(aqx_xdv *)newDoc
{
    if (doc == newDoc) return;
    if (doc) aqx_xdv_close(doc);
    doc = newDoc;
    pageIndex = 0;
    fitToWindow = YES;
    [self renderCurrentPage];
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
    [self renderCurrentPage];
}

- (void)nextPage
{
    [self setPageIndex:pageIndex + 1];
}

- (void)previousPage
{
    [self setPageIndex:pageIndex - 1];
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

- (void)zoomIn
{
    float cur = fitToWindow ? [self fitZoom] : zoom;
    zoom = cur * 1.25f;
    fitToWindow = NO;
    [self setNeedsDisplay:YES];
}

- (void)zoomOut
{
    float cur = fitToWindow ? [self fitZoom] : zoom;
    zoom = cur / 1.25f;
    if (zoom < 0.15f) zoom = 0.15f;
    fitToWindow = NO;
    [self setNeedsDisplay:YES];
}

- (void)zoomToFit
{
    fitToWindow = YES;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    CGContextRef cg;
    NSRect b = [self bounds];
    float dz, pw, ph, x, y;
    (void)dirty;

    cg = (CGContextRef)[[NSGraphicsContext currentContext] graphicsPort];
    if (!cg) return;

    CGContextSaveGState(cg);
    CGContextSetRGBFillColor(cg, 0.76f, 0.78f, 0.80f, 1.0f);
    CGContextFillRect(cg, CGRectMake(0, 0, b.size.width, b.size.height));

    if (image && pageWidth > 0.0f && pageHeight > 0.0f) {
        dz = fitToWindow ? [self fitZoom] : zoom;
        pw = pageWidth * dz;
        ph = pageHeight * dz;
        x = (b.size.width - pw) * 0.5f;
        y = (b.size.height - ph) * 0.5f;

        /* subtle page border/shadow, then white paper and page image */
        CGContextSetRGBFillColor(cg, 0.25f, 0.25f, 0.27f, 0.45f);
        CGContextFillRect(cg, CGRectMake(x + 3.0f, y - 3.0f, pw, ph));
        CGContextSetRGBFillColor(cg, 1.0f, 1.0f, 1.0f, 1.0f);
        CGContextFillRect(cg, CGRectMake(x, y, pw, ph));
        CGContextSetInterpolationQuality(cg, kCGInterpolationHigh);
        CGContextDrawImage(cg, CGRectMake(x, y, pw, ph), (CGImageRef)image);
    }
    CGContextRestoreGState(cg);
}

@end
