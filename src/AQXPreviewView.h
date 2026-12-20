/*
 * AQXPreviewView.h -- native AppKit page preview.
 *
 * The view owns an aqx_xdv document rendered by the FreeType + CoreGraphics
 * shim and presents the current page inside the editor split view.  Pages are
 * rasterized at the exact display scale and cropped to the visible rectangle,
 * so zoomed text stays sharp instead of being stretched from a fixed bitmap.
 */
#ifndef AQX_PREVIEW_VIEW_H
#define AQX_PREVIEW_VIEW_H

#import <Cocoa/Cocoa.h>
#include "aqx_xdv.h"

@interface AQXPreviewView : NSView
{
    aqx_xdv *doc;
    aqx_page_bitmap bitmap;
    void *image;
    int pageIndex;
    float pageWidth;
    float pageHeight;
    float zoom;
    BOOL fitToWindow;
    float panX;
    float panY;
    NSRect imageRect;
    NSRect pageRect;
    BOOL renderValid;
    NSSize renderedBounds;
    int renderedPage;
    float renderedZoom;
    BOOL renderedFit;
    NSPoint dragPoint;
    BOOL dragging;
}

- (void)setDocument:(aqx_xdv *)newDoc;
- (BOOL)loadXdv:(const unsigned char *)bytes length:(size_t)len
        texmfRoot:(const char *)root;
- (int)pageCount;
- (int)pageNumber;
- (void)nextPage;
- (void)previousPage;
- (void)zoomIn;
- (void)zoomOut;
- (void)zoomToFit;

@end

#endif /* AQX_PREVIEW_VIEW_H */
