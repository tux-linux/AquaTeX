/*
 * AQXPreviewView.h -- native AppKit page preview.
 *
 * The view owns an aqx_xdv document rendered by the FreeType + CoreGraphics
 * shim and presents the current page inside the editor split view.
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
}

- (void)setDocument:(aqx_xdv *)newDoc;
- (int)pageCount;
- (int)pageNumber;
- (void)nextPage;
- (void)previousPage;
- (void)zoomIn;
- (void)zoomOut;
- (void)zoomToFit;

@end

#endif /* AQX_PREVIEW_VIEW_H */
