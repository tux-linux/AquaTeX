/*
 * AQXPackagePanel.h -- native Packages tab backed by TeX Live tlpdb/CTAN.
 */
#ifndef AQX_PACKAGE_PANEL_H
#define AQX_PACKAGE_PANEL_H

#import <Cocoa/Cocoa.h>

@class AQXPackagePanel;
@class AQXProgressSheet;

@protocol AQXPackagePanelDelegate
- (void)packagePanelRequestsRecompile:(AQXPackagePanel *)panel;
- (void)packagePanel:(AQXPackagePanel *)panel statusMessage:(NSString *)msg;
@end

@interface AQXPackagePanel : NSView
{
    id target; /* not retained; implements AQXPackagePanelDelegate selectors */
    NSString *texmfRoot;
    NSString *baseDir;
    NSString *userTexmf;
    NSString *cacheDir;
    NSString *inventoryPath;
    NSString *formatStatePath;

    NSTextField *searchField;
    NSTextField *searchHint;
    NSButton *installButton;
    NSButton *removeButton;
    NSButton *orphanButton;
    NSButton *refreshButton;
    NSButton *docsCheck;
    NSScrollView *tableScroll;
    NSTableView *table;
    NSTextField *statusField;
    NSTimer *searchTimer;
    AQXProgressSheet *progressSheet;

    void *catalog;      /* aqx_tlpdb * */
    void *bundledSet;   /* aqx_pathset * */
    int *filtered;
    int filteredCount;
    int filteredCap;
    unsigned char *bundledCache;

    NSMutableDictionary *inventory;
    NSMutableSet *dismissedMissing;
    NSString *pendingMissingFile;
    NSString *catalogMessage;
    NSString *busyMessage;
    NSString *lastPanelStatus;
    BOOL loadingCatalog;
    BOOL busyInstalling;
    BOOL catalogFromCacheOnly;
    BOOL panelActive;
    BOOL inLayout;
    BOOL sheetActive;
    int sheetAction; /* 1 install plan, 2 remove, 3 remove orphans */
    NSArray *sheetPlan;
    NSArray *sheetNames;
    NSString *sheetExplicitName;
    NSString *sheetMissingFile;
    int sheetRootIndex;
}

- (id)initWithFrame:(NSRect)frame target:(id)t texmfRoot:(NSString *)texmf;
- (void)activate;
- (void)setPanelActive:(BOOL)flag;
- (void)handleMissingStyleFile:(NSString *)fileName;
- (void)resetForNewDocument;
- (BOOL)isBusy;
- (int)installedPackageCount;
- (BOOL)resetInstalledPackages;

- (void)searchChanged:(id)sender;
- (void)installClicked:(id)sender;
- (void)removeClicked:(id)sender;
- (void)removeOrphansClicked:(id)sender;
- (void)refreshCatalogClicked:(id)sender;
- (void)tableDoubleClicked:(id)sender;
- (void)progressMessage:(NSString *)msg;
- (void)setPanelStatus:(NSString *)msg;

/* NSTableView data source */
- (int)numberOfRowsInTableView:(NSTableView *)tv;
- (id)tableView:(NSTableView *)tv
    objectValueForTableColumn:(NSTableColumn *)col row:(int)row;
@end

#endif /* AQX_PACKAGE_PANEL_H */
