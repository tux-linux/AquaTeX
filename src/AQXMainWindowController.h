#ifndef AQX_MAIN_WINDOW_CONTROLLER_H
#define AQX_MAIN_WINDOW_CONTROLLER_H

#import <Cocoa/Cocoa.h>

@class AQXPreviewView;
@class AQXCompileOutcome;

@interface AQXMainWindowController : NSObject
{
    NSWindow *window;
    NSTextView *textView;
    NSScrollView *editorScroll;
    AQXPreviewView *previewView;
    NSSplitView *splitView;
    NSTextField *statusField;
    NSString *filePath;
    NSString *enginePath;
    NSString *texmfRoot;
    NSString *statusText;
    BOOL untitled;
    BOOL dirty;
    BOOL loading;
    BOOL compiling;
    BOOL needsRecompile;
    NSTimer *debounceTimer;
}

- (id)initWithEnginePath:(NSString *)engine texmfRoot:(NSString *)texmf;
- (void)showWindow;
- (void)shutdown;
- (void)openPath:(NSString *)path;
- (void)newDocument:(id)sender;
- (void)openDocument:(id)sender;
- (void)saveDocument:(id)sender;
- (void)saveDocumentAs:(id)sender;
- (void)compileDocument:(id)sender;
- (void)nextPage:(id)sender;
- (void)previousPage:(id)sender;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)zoomToFit:(id)sender;

@end

#endif /* AQX_MAIN_WINDOW_CONTROLLER_H */
