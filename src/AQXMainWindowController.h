#ifndef AQX_MAIN_WINDOW_CONTROLLER_H
#define AQX_MAIN_WINDOW_CONTROLLER_H

#import <Cocoa/Cocoa.h>

@class AQXPreviewView;
@class AQXCompileOutcome;
@class AQXEditorTextView;
@class AQXLineNumberRulerView;
@class AQXCompletionController;
@class AQXErrorPanel;
@class AQXPreferencesController;
@class AQXPackagePanel;

@class AQXMainWindowController;

/* Effective preview glyph-outline thickness.  Uses the AQXTextThickness
   user default when set, otherwise falls back to the original TeXpresso
   fork's TEXT_THICKNESS environment variable, otherwise 0. */
float aqx_preview_text_thickness(void);

@interface AQXMainWindowController : NSObject
{
    NSWindow *window;
    AQXEditorTextView *textView;
    NSScrollView *editorScroll;
    AQXPreviewView *previewView;
    NSSplitView *splitView;
    NSTextField *statusField;
    NSView *statusBar;
    NSView *compileIndicator;
    NSView *markerGutter;
    NSView *panelDivider;
    NSTextField *pageField;
    NSTextField *pageTotalLabel;
    id pagePrevButton;
    id pageNextButton;
    AQXLineNumberRulerView *lineRuler; /* owned by editorScroll */
    AQXCompletionController *completion;
    AQXErrorPanel *errorPanel;
    AQXPreferencesController *prefsController;
    AQXPackagePanel *packagePanel;
    NSArray *texErrors;
    NSString *texLog;
    int currentErrorIndex;
    NSRange highlightedLineRange;
    NSString *filePath;
    NSString *enginePath;
    NSString *texmfRoot;
    NSString *statusText;
    BOOL untitled;
    BOOL dirty;
    BOOL closeSheetActive;
    BOOL wrapLines;
    BOOL editorScrollerShown;
    int indentWidth;
    float editorFontSize;
    float editorLineSpacing;
    NSString *editorFontName;
    BOOL loading;
    BOOL compiling;
    BOOL errorPanelVisible;
    BOOL livePreviewEnabled;
    BOOL inSplitResize;
    BOOL needsRecompile;
    BOOL awaitingPreviewStatus;
    BOOL pendingCaretScroll;
    NSTimer *debounceTimer;
    NSTimer *highlightTimer;
    NSTimer *formatWaitTimer;
    double formatWaitStart;
    NSString *formatWaitReason;
    double compileStartTime;
    double lastEditTime;
    double lastCompileDurationSeconds;
    float idleDebounceSeconds;
    float typingDebounceSeconds;
    float completionDelaySeconds;
    float previewTextThickness;
    float errorPanelHeight;
    float lastEditGapSeconds;
    BOOL typingBurst;
    NSString *pendingIndexPath;
    void *syncState; /* aqx_sync *, rebuilt after each successful compile */
    BOOL syncStateStale;
    unsigned long editSerial;
    NSTimer *syncTimer;
    id compileLock;
    id compileDoneLock;
    id compileJob;
    BOOL compileWorkerStarted;
    BOOL compileStop;
    NSToolbar *toolbar;
    NSToolbarItem *syncToolbarItem;
    NSToolbarItem *cropToolbarItem;
    NSToolbarItem *liveToolbarItem;
    NSToolbarItem *prevToolbarItem;
    NSToolbarItem *nextToolbarItem;
    BOOL synctexEnabled;
}

- (id)initWithEnginePath:(NSString *)engine texmfRoot:(NSString *)texmf;
- (void)showWindow;
- (NSWindow *)window;
- (BOOL)isDirty;
- (void)shutdown;
- (void)openPath:(NSString *)path;
- (void)newDocument:(id)sender;
- (void)openDocument:(id)sender;
- (void)saveDocument:(id)sender;
- (void)saveDocumentAs:(id)sender;
- (void)compileDocument:(id)sender;
- (void)toggleWrapLines:(id)sender;
- (void)setIndentWidth2:(id)sender;
- (void)setIndentWidth4:(id)sender;
- (void)setIndentWidth8:(id)sender;
- (void)formatDocument:(id)sender;
- (void)showPreferences:(id)sender;
- (void)showPackages:(id)sender;
- (void)applyPreferences;
- (void)preferencesCanceled;
- (int)installedPackageCount;
- (BOOL)resetInstalledPackages;
- (void)showErrors:(id)sender;
- (void)showBuildLog:(id)sender;
- (void)toggleLivePreview:(id)sender;
- (NSArray *)recentFiles;
- (void)openRecentDocument:(id)sender;
- (void)clearRecentDocuments:(id)sender;
- (void)nextError:(id)sender;
- (void)previousError:(id)sender;
- (void)jumpToLineNumber:(NSNumber *)lineNum;
- (void)nextPage:(id)sender;
- (void)previousPage:(id)sender;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)zoomToFit:(id)sender;
- (void)toggleCropToContent:(id)sender;
- (void)toggleCropFitWidth:(id)sender;
- (void)toggleSyncTeX:(id)sender;

@end

#endif /* AQX_MAIN_WINDOW_CONTROLLER_H */
