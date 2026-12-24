/*
 * AQXPreviewView.h -- native AppKit page preview.
 *
 * The view owns an aqx_xdv document rendered by the FreeType + CoreGraphics
 * shim and presents the current page inside the editor split view.  Parsing
 * and rasterization happen on a background worker thread so viewport updates
 * never block typing in the editor.
 */
#ifndef AQX_PREVIEW_VIEW_H
#define AQX_PREVIEW_VIEW_H

#import <Cocoa/Cocoa.h>
#include "aqx_xdv.h"

@class AQXPreviewView;

@protocol AQXPreviewViewDelegate
- (void)previewViewDidLoadPageCount:(int)count error:(NSString *)error;
- (void)previewViewDidUpdateMarker:(AQXPreviewView *)view;
- (void)previewViewDidChangePage:(AQXPreviewView *)view;
@end

@interface AQXPreviewView : NSView
{
    /* Display state, owned by the main thread. */
    aqx_page_bitmap bitmap;
    void *image;
    BOOL cropToContent;
    BOOL cropFitWidth;
    float viewBoxX0;
    float viewBoxY0;
    float viewBoxX1;
    float viewBoxY1;
    int pageIndex;
    int pageCount;
    float pageWidth;
    float pageHeight;
    float zoom;
    BOOL fitToWindow;
    float panX;
    float panY;
    float panYLimit; /* scroll limit of the applied result */
    NSRect imageRect;
    NSRect pageRect;
    NSScroller *hScroller;
    NSScroller *vScroller;
    BOOL showHScroller;
    BOOL showVScroller;
    NSPoint dragPoint;
    BOOL dragging;
    BOOL hasDocument;
    BOOL stopping;
    id delegate;

    /* Forward-search marker (page points, top-left origin). */
    int markerPage;
    NSPoint markerPoint;
    BOOL markerVisible;

    /* Request state shared with the render thread. */
    NSConditionLock *workerLock;     /* 0: idle, 1: work/stop */
    NSConditionLock *workerDoneLock; /* 1: worker exited */
    BOOL workerStarted;
    BOOL stopRequested;
    NSData *sharedXdv;
    NSString *sharedTexmfRoot;
    unsigned long sharedSerial;
    unsigned long latestSerial; /* main thread only */
    unsigned long long sharedDocGeneration;
    unsigned long long pendingNotifyGeneration; /* main thread only */
    int sharedPageIndex;
    BOOL sharedHasTarget;
    NSPoint sharedTarget;
    float sharedZoom;
    BOOL sharedFit;
    BOOL sharedCrop;
    BOOL sharedCropFitWidth;
    float sharedPanX;
    float sharedPanY;
    float sharedPanYLimit;
    float sharedBoundsW;
    float sharedBoundsH;
}

/* Load a freshly compiled XDV.  When hasTarget is YES the view keeps its
   page/zoom/pan if the target is already visible and otherwise pans it into
   view before rendering, so one request produces one page bitmap.  page < 0
   keeps the current page. */
- (BOOL)loadXdv:(const unsigned char *)bytes length:(size_t)len
        texmfRoot:(const char *)root
             page:(int)page
        hasTarget:(BOOL)hasTarget
           target:(NSPoint)pt;
- (void)resetViewState;
- (void)refreshRendering;
- (void)setDelegate:(id)newDelegate;
- (id)delegate;
- (void)shutdown;
- (int)pageCount;
- (int)pageNumber;
- (void)setPageIndex:(int)i;
- (NSSize)pageSize;
- (void)nextPage;
- (void)previousPage;
- (void)showPage:(int)page atPagePoint:(NSPoint)pt;
- (void)zoomIn;
- (void)zoomOut;
- (void)zoomToFit;
- (void)setZoomFactor:(float)z;
- (void)setCropToContent:(BOOL)flag;
- (BOOL)cropToContent;
- (void)setCropFitWidth:(BOOL)flag;
- (BOOL)cropFitWidth;
- (void)clearMarker;
/* Marker y in the preview view's coordinate system. */
- (BOOL)getMarkerScreenY:(float *)outY;

@end

#endif /* AQX_PREVIEW_VIEW_H */
