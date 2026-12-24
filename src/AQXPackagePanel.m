/*
 * AQXPackagePanel.m -- native AppKit Packages tab: searches the cached TeX
 * Live tlpdb, downloads/extracts CTAN package archives into the user texmf
 * tree, tracks dependencies in a plist inventory, and handles inline
 * missing-.sty/.cls installation.
 */
#import "AQXPackagePanel.h"
#import "AQXCompat.h"
#import "AQXProgressSheet.h"
#include "aqx_tlpdb.h"
#include "aqx_pkg.h"
#include "aqx_http.h"
#include "aqx_cache.h"
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <sys/stat.h>
#ifdef AQX_PKG_DEBUG
static void aqx_dbg(const char *msg){FILE *f=fopen("/tmp/aqx-pkg-debug.log","a");if(f){fprintf(f,"%s\n",msg);fclose(f);}}
#else
#define aqx_dbg(msg) ((void)0)
#endif

#define AQX_PKG_CATALOG_MAX_AGE (7 * 24 * 60 * 60)
#define AQX_PKG_DEFAULT_BASE_URL "https://mirror.ctan.org/systems/texlive/tlnet/"

@interface AQXPackageTaskResult : NSObject
{
@public
    int kind;
    void *newCatalog;       /* aqx_tlpdb *, transferred */
    NSMutableArray *installed;
    BOOL formatAffected;
    BOOL recompileAfter;
    NSString *error;
    NSString *info;
}
@end
@implementation AQXPackageTaskResult
- (id)init
{
    self = [super init];
    if (self) {
        installed = [[NSMutableArray alloc] init];
    }
    return self;
}
- (void)dealloc
{
    if (newCatalog) aqx_tlpdb_free((aqx_tlpdb *)newCatalog);
    [installed release];
    [error release];
    [info release];
    [super dealloc];
}
@end

/* ------------------------- small C/ObjC helpers ------------------------ */

static id aqx_mutable_copy(id obj)
{
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        NSEnumerator *e = [obj keyEnumerator];
        id k;
        while ((k = [e nextObject]))
            [d setObject:aqx_mutable_copy([obj objectForKey:k]) forKey:k];
        return d;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *a = [NSMutableArray array];
        NSEnumerator *e = [obj objectEnumerator];
        id v;
        while ((v = [e nextObject]))
            [a addObject:aqx_mutable_copy(v)];
        return a;
    }
    return [obj retain];
}

static double aqx_panel_now(void)
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}

static int aqx_is_safe_pkg_name(const char *s)
{
    if (!s || !*s) return 0;
    while (*s) {
        unsigned char c = (unsigned char)*s;
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '.' || c == '_' ||
              c == '-' || c == '+'))
            return 0;
        s++;
    }
    return 1;
}

static NSString *aqx_nsstring(const char *s)
{
    NSString *r;
    if (!s) return @"";
    r = [NSString stringWithUTF8String:s];
    if (!r) r = [NSString stringWithCString:s];
    if (!r) r = @"";
    return r;
}

static long aqx_path_mtime(const char *path)
{
    struct stat st;
    if (stat(path, &st) != 0) return -1;
    return (long)st.st_mtime;
}

static long aqx_path_size(const char *path)
{
    struct stat st;
    if (stat(path, &st) != 0) return -1;
    return (long)st.st_size;
}

typedef struct
{
    AQXPackagePanel *panel;
    NSString *label;
    double lastTime;
    long long lastShown;
    double base;
    double span;
} aqx_progress_ctx;

static int aqx_progress_cb(void *ud, long long received, long long total)
{
    aqx_progress_ctx *ctx = (aqx_progress_ctx *)ud;
    double now;
    NSString *msg;
    long long kb;
    if (!ctx || !ctx->panel) return 0;
    now = aqx_panel_now();
    if (received != total && total > 0 && now - ctx->lastTime < 0.25 &&
        received - ctx->lastShown < 131072)
        return 0;
    if (now - ctx->lastTime < 0.08) return 0;
    ctx->lastTime = now;
    ctx->lastShown = received;
    kb = received / 1024;
    if (total > 0) {
        int pct = (int)((received * 100) / total);
        double frac;
        NSDictionary *info;
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        msg = [NSString stringWithFormat:@"%@ (%d%%, %ld KB)", ctx->label,
                                         pct, (long)kb];
        frac = ctx->base + ctx->span * ((double)received / (double)total);
        info = [NSDictionary dictionaryWithObjectsAndKeys:
            msg, @"msg", [NSNumber numberWithDouble:frac], @"fraction", nil];
        [ctx->panel performSelectorOnMainThread:@selector(progressUpdate:)
                                     withObject:info waitUntilDone:NO];
    } else {
        msg = [NSString stringWithFormat:@"%@ (%ld KB)", ctx->label, (long)kb];
        [ctx->panel performSelectorOnMainThread:@selector(progressMessage:)
                                     withObject:msg waitUntilDone:NO];
    }
    return 0;
}

static NSString *aqx_pkg_download(NSString *url, NSString *dest,
                                  NSString *cafile, NSString *label,
                                  AQXPackagePanel *panel,
                                  double progressBase, double progressSpan)
{
    aqx_http_options opts;
    aqx_progress_ctx pctx;
    const char *cafepath = cafile ? [cafile UTF8String] : NULL;
    const char *destpath = [dest UTF8String];
    char *err = NULL;
    int rc;
    memset(&opts, 0, sizeof(opts));
    opts.cafile = cafepath;
    opts.allow_http_fallback = 1;
    opts.timeout_seconds = 45;
    pctx.panel = panel;
    pctx.label = label ? label : @"Downloading";
    pctx.lastTime = 0.0;
    pctx.lastShown = 0;
    pctx.base = progressBase;
    pctx.span = progressSpan;
    opts.progress = aqx_progress_cb;
    opts.progress_ud = &pctx;
    rc = aqx_http_download([url UTF8String], destpath, &opts, &err);
    if (rc == 0) {
        if (err) aqx_http_free_error(err);
        return nil;
    }
    {
        NSString *msg = err ? aqx_nsstring(err) : @"download failed";
        if (err) aqx_http_free_error(err);
        return msg;
    }
}

static void aqx_post_progress(AQXPackagePanel *panel, NSString *msg,
                              double fraction)
{
    NSDictionary *info;
    if (!panel) return;
    info = [NSDictionary dictionaryWithObjectsAndKeys:
        (msg ? msg : @""), @"msg",
        [NSNumber numberWithDouble:fraction], @"fraction", nil];
    [panel performSelectorOnMainThread:@selector(progressUpdate:)
                            withObject:info waitUntilDone:NO];
}

static int collect_dep_cb(const char *dep, void *ud)
{
    NSMutableArray *arr = (NSMutableArray *)ud;
    NSString *s = aqx_nsstring(dep);
    if (s && [s length]) [arr addObject:s];
    return 0;
}

typedef struct
{
    const aqx_pathset *set;
    int missing;
} bundled_check_ctx;

static int bundled_check_cb(const char *path, void *ud)
{
    bundled_check_ctx *ctx = (bundled_check_ctx *)ud;
    if (!aqx_pathset_contains(ctx->set, path)) {
        ctx->missing = 1;
        return 1;
    }
    return 0;
}

static void aqx_add_format_name(NSMutableSet *set, NSString *name)
{
    NSString *base, *stem;
    if (!name || ![name length]) return;
    [set addObject:name];
    base = [name lastPathComponent];
    if (base && [base length]) [set addObject:base];
    if (base) {
        stem = [base stringByDeletingPathExtension];
        if (stem && [stem length]) [set addObject:stem];
    }
}

static NSMutableSet *aqx_load_format_dep_names(void)
{
    NSMutableSet *set = [NSMutableSet set];
    const char *xdg = getenv("XDG_CACHE_HOME");
    const char *home = getenv("HOME");
    NSString *path;
    NSString *text;
    NSArray *lines;
    int i;
    if (xdg && *xdg)
        path = [NSString stringWithFormat:@"%s/texpresso/format/texlive-xelatex.ini.deps", xdg];
    else if (home && *home)
        path = [NSString stringWithFormat:@"%s/.cache/texpresso/format/texlive-xelatex.ini.deps", home];
    else
        return set;
    text = [NSString stringWithContentsOfFile:path];
    if (!text) return set;
    lines = [text componentsSeparatedByString:@"\n"];
    for (i = 0; i < (int)[lines count]; i++) {
        NSString *line = [lines objectAtIndex:i];
        char c;
        if (!line || ![line length]) continue;
        c = [line characterAtIndex:0];
        if (c == '-' || (c >= '0' && c <= '9')) {
            if ([line rangeOfString:@":"].location != NSNotFound) continue;
        }
        aqx_add_format_name(set, line);
        if ([line hasPrefix:@"./"])
            aqx_add_format_name(set, [line substringFromIndex:2]);
    }
    return set;
}

static int aqx_files_affect_format(NSArray *files, NSSet *fmtNames)
{
    int i;
    if (!fmtNames || [fmtNames count] == 0) return 0;
    for (i = 0; i < (int)[files count]; i++) {
        NSString *path = [files objectAtIndex:i];
        NSString *base, *stem;
        if ([path hasPrefix:@"doc/"] || [path hasPrefix:@"source/"])
            continue;
        base = [path lastPathComponent];
        if ([fmtNames containsObject:base]) return 1;
        stem = [base stringByDeletingPathExtension];
        if (stem && [fmtNames containsObject:stem]) return 1;
    }
    return 0;
}

static NSArray *aqx_deps_for_entry(aqx_tlpdb *db, int idx)
{
    NSMutableArray *arr = [NSMutableArray array];
    if (db && idx >= 0)
        aqx_tlpdb_each_dep(db, idx, collect_dep_cb, arr);
    return arr;
}

static NSString *aqx_pkg_size_string(long bytes)
{
    if (bytes < 0) bytes = 0;
    if (bytes >= 1048576)
        return [NSString stringWithFormat:@"%.1f MB", (double)bytes / 1048576.0];
    return [NSString stringWithFormat:@"%ld KB", (bytes + 1023) / 1024];
}

@interface AQXPackagePanel (Private)
- (void)buildUI;
- (void)layoutContents;
- (void)loadInventory;
- (void)saveInventory;
- (void)writeFormatState;
- (void)ensureDirectories;
- (NSString *)cafilePath;
- (NSString *)baseURL;
- (int)catalogIndexForName:(NSString *)name;
- (BOOL)isBundledIndex:(int)idx;
- (BOOL)isInstalledName:(NSString *)name;
- (void)rebuildFiltered;
- (void)reloadTable;
- (void)updateButtons;
- (void)updateStatus;
- (NSString *)searchText;
- (void)setSearchHintVisible:(BOOL)visible;
- (void)searchTextDidChange:(NSNotification *)note;
- (void)applySearchFilter:(NSTimer *)timer;
- (NSArray *)planForRootIndex:(int)rootIdx;
- (void)planVisitIndex:(int)idx plan:(NSMutableArray *)plan
                 seen:(NSMutableSet *)seen rootIndex:(int)rootIdx;
- (NSString *)planMessageForPlan:(NSArray *)plan rootIndex:(int)rootIdx;
- (void)startInstallPlan:(NSArray *)plan rootIndex:(int)rootIdx
            explicitName:(NSString *)explicitName
             missingFile:(NSString *)missingFile;
- (void)catalogWorker:(NSDictionary *)job;
- (void)installWorker:(NSDictionary *)job;
- (void)catalogTaskFinished:(AQXPackageTaskResult *)res;
- (void)installTaskFinished:(AQXPackageTaskResult *)res;
- (void)applyCatalog:(aqx_tlpdb *)db info:(NSString *)info error:(NSString *)err;
- (void)startCatalogLoadForce:(BOOL)force;
- (void)setPanelStatus:(NSString *)msg;
- (NSArray *)orphanNames;
- (void)removePackageNames:(NSArray *)names verb:(NSString *)verb;
- (void)tableSelectionChanged:(id)sender;
- (void)tableViewSelectionDidChange:(NSNotification *)notification;
- (void)processPendingMissing;
- (void)promptAndInstallForIndex:(int)idx missingFile:(NSString *)missing;
- (void)removeWorker:(NSDictionary *)job;
- (void)removeTaskFinished:(NSDictionary *)info;
- (NSWindow *)hostWindow;
- (void)presentSheetWithTitle:(NSString *)title message:(NSString *)message
                defaultButton:(NSString *)defaultButton
                    altButton:(NSString *)altButton
                   sheetAction:(int)action;
- (void)packageSheetDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
               contextInfo:(void *)contextInfo;
- (void)clearSheetState;
- (void)progressSheetDidConfirm:(AQXProgressSheet *)sheet;
- (void)progressSheetDidCancel:(AQXProgressSheet *)sheet;
@end

#ifndef AQX_PUMA
/* Tiger's switch cell places the title about 1 px above the checkbox
   centre when the control is 11 pt in a 22 px frame; nudge the title down
   so the label sits optically centred with the box. */
@interface AQXSwitchCell : NSButtonCell
@end
@implementation AQXSwitchCell
- (NSRect)drawTitle:(NSAttributedString *)title
          withFrame:(NSRect)frame
             inView:(NSView *)controlView
{
    frame.origin.y += 1.0f;
    return [super drawTitle:title withFrame:frame inView:controlView];
}
@end
#endif

/* Click-through placeholder label drawn inside the Puma search field. */
@interface AQXSearchHintView : NSTextField
@end
@implementation AQXSearchHintView
- (NSView *)hitTest:(NSPoint)p
{
    (void)p;
    return nil;
}
@end

@implementation AQXPackagePanel

- (id)initWithFrame:(NSRect)frame target:(id)t texmfRoot:(NSString *)texmf
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    target = t;
    texmfRoot = [texmf copy];
    baseDir = [[@"~/Library/Application Support/AquaTeX"
                    stringByExpandingTildeInPath] copy];
    userTexmf = [[baseDir stringByAppendingPathComponent:@"texmf"] copy];
    cacheDir = [[baseDir stringByAppendingPathComponent:@"cache"] copy];
    inventoryPath = [[baseDir stringByAppendingPathComponent:@"packages.plist"] copy];
    formatStatePath = [[baseDir stringByAppendingPathComponent:@"format-state"] copy];
    catalog = NULL;
    bundledSet = NULL;
    filtered = NULL;
    filteredCount = 0;
    filteredCap = 0;
    bundledCache = NULL;
    loadingCatalog = NO;
    busyInstalling = NO;
    catalogFromCacheOnly = NO;
    panelActive = NO;
    inLayout = NO;
    sheetActive = NO;
    sheetAction = 0;
    sheetRootIndex = -1;
    inventory = [[NSMutableDictionary alloc] init];
    dismissedMissing = [[NSMutableSet alloc] init];
    progressSheet = [[AQXProgressSheet alloc] init];
    [progressSheet setDelegate:self];
    [self setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [self ensureDirectories];
    [self loadInventory];
    bundledSet = aqx_pathset_load_lsr([texmfRoot UTF8String]);
    [self buildUI];
    [self updateButtons];
    [self updateStatus];
    return self;
}

- (void)dealloc
{
    if (searchTimer) {
        [searchTimer invalidate];
        [searchTimer release];
        searchTimer = nil;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (catalog) aqx_tlpdb_free((aqx_tlpdb *)catalog);
    if (bundledSet) aqx_pathset_free((aqx_pathset *)bundledSet);
    free(filtered);
    free(bundledCache);
    [progressSheet close];
    [progressSheet release];
    [inventory release];
    [dismissedMissing release];
    [pendingMissingFile release];
    [catalogMessage release];
    [busyMessage release];
    [lastPanelStatus release];
    [sheetPlan release];
    [sheetNames release];
    [sheetExplicitName release];
    [sheetMissingFile release];
    [texmfRoot release];
    [baseDir release];
    [userTexmf release];
    [cacheDir release];
    [inventoryPath release];
    [formatStatePath release];
    [searchField release];
    [searchHint release];
    [installButton release];
    [removeButton release];
    [orphanButton release];
    [refreshButton release];
    [docsCheck release];
    [tableScroll release];
    [table release];
    [statusField release];
    [super dealloc];
}

- (void)ensureDirectories
{
    aqx_pkg_mkdir_p([baseDir UTF8String], 0755);
    aqx_pkg_mkdir_p([userTexmf UTF8String], 0755);
    aqx_pkg_mkdir_p([cacheDir UTF8String], 0755);
}

- (void)buildUI
{
    NSTableColumn *col;
    NSTextFieldCell *cell;
    NSTableHeaderCell *hcell;

    {
        NSString *hint = @"Search packages, files, descriptions";
        Class searchCls = NSClassFromString(@"NSSearchField");
        if (searchCls)
            searchField = [[searchCls alloc] initWithFrame:NSMakeRect(8, 0, 240, 22)];
        else
            searchField = [[NSTextField alloc] initWithFrame:NSMakeRect(8, 0, 240, 22)];
        [searchField setEditable:YES];
        [searchField setSelectable:YES];
        if (searchCls) {
            /* Tiger's native search field supplies its own capsule bezel,
               placeholder and clear button. */
            if ([[searchField cell] respondsToSelector:
                    @selector(setPlaceholderString:)])
                [(id)[searchField cell] setPlaceholderString:hint];
        } else {
            /* Puma has no NSSearchField or placeholder cell API.  A rounded
               native text field plus a click-through hint gives the same
               framed textbox look without the old black border. */
            [searchField setBezeled:YES];
            [searchField setBordered:YES];
            [searchField setDrawsBackground:YES];
            [searchField setBackgroundColor:[NSColor whiteColor]];
            if ([searchField respondsToSelector:@selector(setBezelStyle:)])
                [(id)searchField setBezelStyle:1];
            [searchField setFont:[NSFont systemFontOfSize:12.0f]];
            searchHint = [[AQXSearchHintView alloc]
                initWithFrame:NSMakeRect(7, 3, 220, 16)];
            [searchHint setEditable:NO];
            [searchHint setSelectable:NO];
            [searchHint setBezeled:NO];
            [searchHint setBordered:NO];
            [searchHint setDrawsBackground:NO];
            [searchHint setFont:[NSFont systemFontOfSize:11.0f]];
            [searchHint setTextColor:[NSColor colorWithCalibratedWhite:0.48f
                                                                alpha:1.0f]];
            [searchHint setStringValue:hint];
            [searchField addSubview:searchHint];
        }
        [searchField setStringValue:@""];
        if ([searchField respondsToSelector:@selector(setToolTip:)])
            [searchField setToolTip:hint];
        [self addSubview:searchField];
    }
    [searchField setDelegate:self];

    docsCheck = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 120, 22)];
#ifndef AQX_PUMA
    {
        AQXSwitchCell *switchCell = [[AQXSwitchCell alloc]
            initTextCell:@"Docs/source"];
        [docsCheck setCell:switchCell];
        [switchCell release];
    }
#endif
    [docsCheck setButtonType:NSSwitchButton];
    [docsCheck setTitle:@"Docs/source"];
    [docsCheck setFont:[NSFont systemFontOfSize:11.0f]];
    [docsCheck setState:NSOffState];
    if ([docsCheck respondsToSelector:@selector(setToolTip:)])
        [docsCheck setToolTip:@"Also download documentation and source archives (normally skipped)"];
    [self addSubview:docsCheck];

    installButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 80, 20)];
    [installButton setBezelStyle:NSRoundedBezelStyle];
    [[installButton cell] setControlSize:NSSmallControlSize];
    [installButton setFont:[NSFont systemFontOfSize:11.0f]];
    [installButton setButtonType:NSMomentaryPushInButton];
    [installButton setTitle:@"Install"];
    [installButton setTarget:self];
    [installButton setAction:@selector(installClicked:)];
    [self addSubview:installButton];

    removeButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 80, 20)];
    [removeButton setBezelStyle:NSRoundedBezelStyle];
    [[removeButton cell] setControlSize:NSSmallControlSize];
    [removeButton setFont:[NSFont systemFontOfSize:11.0f]];
    [removeButton setButtonType:NSMomentaryPushInButton];
    [removeButton setTitle:@"Remove"];
    [removeButton setTarget:self];
    [removeButton setAction:@selector(removeClicked:)];
    [self addSubview:removeButton];

    orphanButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 118, 20)];
    [orphanButton setBezelStyle:NSRoundedBezelStyle];
    [[orphanButton cell] setControlSize:NSSmallControlSize];
    [orphanButton setFont:[NSFont systemFontOfSize:11.0f]];
    [orphanButton setButtonType:NSMomentaryPushInButton];
    [orphanButton setTitle:@"Remove Orphans"];
    [orphanButton setTarget:self];
    [orphanButton setAction:@selector(removeOrphansClicked:)];
    [self addSubview:orphanButton];

    refreshButton = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 78, 20)];
    [refreshButton setBezelStyle:NSRoundedBezelStyle];
    [[refreshButton cell] setControlSize:NSSmallControlSize];
    [refreshButton setFont:[NSFont systemFontOfSize:11.0f]];
    [refreshButton setButtonType:NSMomentaryPushInButton];
    [refreshButton setTitle:@"Refresh"];
    [refreshButton setTarget:self];
    [refreshButton setAction:@selector(refreshCatalogClicked:)];
    [self addSubview:refreshButton];

    tableScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 20, 400, 200)];
    [tableScroll setHasVerticalScroller:YES];
    [tableScroll setHasHorizontalScroller:NO];
    [tableScroll setBorderType:NSBezelBorder];
    [tableScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [tableScroll setDrawsBackground:YES];
    [tableScroll setBackgroundColor:[NSColor whiteColor]];

    table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 380, 100)];
    col = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    hcell = [[NSTableHeaderCell alloc] initTextCell:@"Package"];
    [col setHeaderCell:hcell];
    [hcell release];
    [col setWidth:140.0f];
    [col setMinWidth:80.0f];
    cell = [[NSTextFieldCell alloc] initTextCell:@""];
    [cell setEditable:NO];
    [col setDataCell:cell];
    [cell release];
    [table addTableColumn:col];
    [col release];
    col = [[NSTableColumn alloc] initWithIdentifier:@"status"];
    hcell = [[NSTableHeaderCell alloc] initTextCell:@"Status"];
    [col setHeaderCell:hcell];
    [hcell release];
    [col setWidth:88.0f];
    [col setMinWidth:60.0f];
    cell = [[NSTextFieldCell alloc] initTextCell:@""];
    [cell setEditable:NO];
    [col setDataCell:cell];
    [cell release];
    [table addTableColumn:col];
    [col release];
    col = [[NSTableColumn alloc] initWithIdentifier:@"desc"];
    hcell = [[NSTableHeaderCell alloc] initTextCell:@"Description"];
    [col setHeaderCell:hcell];
    [hcell release];
    [col setWidth:300.0f];
    [col setMinWidth:80.0f];
    cell = [[NSTextFieldCell alloc] initTextCell:@""];
    [cell setEditable:NO];
    [col setDataCell:cell];
    [cell release];
    [table addTableColumn:col];
    [col release];
    [table setDataSource:self];
    [table setDelegate:self];
    [table setTarget:self];
    [table setAction:@selector(tableSelectionChanged:)];
    [table setDoubleAction:@selector(tableDoubleClicked:)];
    [table setRowHeight:17.0f];
    [table setAllowsMultipleSelection:NO];
    [table setAllowsEmptySelection:YES];
    [table setAutoresizingMask:NSViewWidthSizable];
    [tableScroll setDocumentView:table];
    [self addSubview:tableScroll];

    statusField = [[NSTextField alloc] initWithFrame:NSMakeRect(8, 2, 380, 16)];
    [statusField setEditable:NO];
    [statusField setSelectable:YES];
    [statusField setBordered:NO];
    [statusField setDrawsBackground:NO];
    [statusField setFont:[NSFont systemFontOfSize:10.0f]];
    [statusField setStringValue:@""];
    [self addSubview:statusField];
    [self layoutContents];
}

- (void)layoutContents
{
    NSRect b;
    float w, h, topY, right;
    float installW = 80.0f, removeW = 80.0f, orphanW = 118.0f;
    float refreshW = 78.0f, docsW = 104.0f, gap = 6.0f;
    float x, btnY, searchW;
    if (!searchField || inLayout) return;
    inLayout = YES;
    b = [self bounds];
    w = b.size.width;
    h = b.size.height;
    if (w < 100.0f) w = 100.0f;
    if (h < 80.0f) h = 80.0f;
    /* 20px small native buttons share the 28px row with 22px fields;
       align all their vertical centres on h - 14. */
    topY = h - 25.0f;
    btnY = h - 24.0f;
    right = w - 8.0f;
    x = right - refreshW;
    [refreshButton setFrame:NSMakeRect(x, btnY, refreshW, 20.0f)];
    x -= gap + orphanW;
    [orphanButton setFrame:NSMakeRect(x, btnY, orphanW, 20.0f)];
    x -= gap + removeW;
    [removeButton setFrame:NSMakeRect(x, btnY, removeW, 20.0f)];
    x -= gap + installW;
    [installButton setFrame:NSMakeRect(x, btnY, installW, 20.0f)];
    x -= gap + docsW;
    [docsCheck setFrame:NSMakeRect(x, topY, docsW, 22.0f)];
    searchW = x - gap - 8.0f;
    if (searchW < 100.0f) searchW = 100.0f;
    [searchField setFrame:NSMakeRect(8.0f, topY, searchW, 22.0f)];
    if (searchHint)
        [searchHint setFrame:NSMakeRect(7.0f, 3.0f, searchW - 14.0f, 16.0f)];
    [tableScroll setFrame:NSMakeRect(0.0f, 20.0f, w, h - 48.0f)];
    [statusField setFrame:NSMakeRect(8.0f, 2.0f, w - 16.0f, 16.0f)];
    {
        NSSize cs = [[tableScroll contentView] bounds].size;
        float tw = cs.width > 100.0f ? cs.width : 100.0f;
        float th = cs.height > 40.0f ? cs.height : 40.0f;
        float contentH = (float)filteredCount * [table rowHeight] + 1.0f;
        float descW;
        if (contentH < th) contentH = th;
        [table setFrame:NSMakeRect(0.0f, 0.0f, tw, contentH)];
        descW = tw - 140.0f - 88.0f - 4.0f;
        if (descW < 80.0f) descW = 80.0f;
        [[table tableColumnWithIdentifier:@"name"] setWidth:140.0f];
        [[table tableColumnWithIdentifier:@"status"] setWidth:88.0f];
        [[table tableColumnWithIdentifier:@"desc"] setWidth:descW];
        [tableScroll reflectScrolledClipView:[tableScroll contentView]];
    }
    inLayout = NO;
}

- (void)setFrame:(NSRect)frameRect
{
    [super setFrame:frameRect];
    [self layoutContents];
}

- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    [self layoutContents];
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    [[NSColor whiteColor] set];
    NSRectFill([self bounds]);
}

/* ---------------------------- inventory -------------------------------- */

- (void)loadInventory
{
    id loaded = nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:inventoryPath]) {
        loaded = [NSDictionary dictionaryWithContentsOfFile:inventoryPath];
    }
    [inventory removeAllObjects];
    if ([loaded isKindOfClass:[NSDictionary class]]) {
        NSEnumerator *e = [loaded keyEnumerator];
        NSString *name;
        while ((name = [e nextObject])) {
            id ent = [loaded objectForKey:name];
            if ([ent isKindOfClass:[NSDictionary class]])
                [inventory setObject:aqx_mutable_copy(ent) forKey:name];
        }
    }
}

- (void)saveInventory
{
    [self ensureDirectories];
    [inventory writeToFile:inventoryPath atomically:YES];
    [self writeFormatState];
}

- (void)writeFormatState
{
    NSArray *names = [[inventory allKeys] sortedArrayUsingSelector:
                                         @selector(compare:)];
    NSMutableString *s = [NSMutableString string];
    NSEnumerator *e = [names objectEnumerator];
    NSString *name;
    while ((name = [e nextObject])) {
        NSDictionary *ent = [inventory objectForKey:name];
        NSNumber *fa = [ent objectForKey:@"formatAffected"];
        if (fa && [fa intValue]) {
            NSNumber *rev = [ent objectForKey:@"revision"];
            [s appendFormat:@"%@ %d\n", name, rev ? [rev intValue] : 0];
        }
    }
    [self ensureDirectories];
    [s writeToFile:formatStatePath atomically:YES];
}

- (NSString *)cafilePath
{
    NSBundle *bundle = [NSBundle mainBundle];
    NSString *p = nil;
    const char *env = getenv("AQX_CACERT");
    NSFileManager *fm = [NSFileManager defaultManager];
    if (env && *env) {
        p = [NSString stringWithUTF8String:env];
        if (p && [fm fileExistsAtPath:p]) return p;
    }
    p = [bundle pathForResource:@"cacert" ofType:@"pem"];
    if (p && [fm fileExistsAtPath:p]) return p;
    p = [[[NSFileManager defaultManager] currentDirectoryPath]
            stringByAppendingPathComponent:@"assets/certs/cacert.pem"];
    if (p && [fm fileExistsAtPath:p]) return p;
    return nil;
}

- (NSString *)baseURL
{
    const char *env = getenv("AQX_PKG_MIRROR");
    if (env && *env) {
        NSString *s = [NSString stringWithUTF8String:env];
        if (s && [s length]) {
            if (![s hasSuffix:@"/"]) s = [s stringByAppendingString:@"/"];
            return s;
        }
    }
    return [NSString stringWithUTF8String:AQX_PKG_DEFAULT_BASE_URL];
}

- (int)catalogIndexForName:(NSString *)name
{
    if (!catalog || !name) return -1;
    return aqx_tlpdb_find((const aqx_tlpdb *)catalog, [name UTF8String]);
}

- (BOOL)isInstalledName:(NSString *)name
{
    return name && [inventory objectForKey:name] != nil;
}

- (BOOL)isBundledIndex:(int)idx
{
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    const aqx_pkg_entry *entry;
    bundled_check_ctx ctx;
    int result;
    if (!db || !bundledSet || idx < 0 || idx >= aqx_tlpdb_count(db))
        return NO;
    if (bundledCache) {
        if (bundledCache[idx] == 2) return YES;
        if (bundledCache[idx] == 1) return NO;
    }
    entry = aqx_tlpdb_get(db, idx);
    if (!entry || entry->file_count <= 0) {
        if (bundledCache) bundledCache[idx] = 1;
        return NO;
    }
    ctx.set = (const aqx_pathset *)bundledSet;
    ctx.missing = 0;
    aqx_tlpdb_each_file(db, idx, bundled_check_cb, &ctx);
    result = !ctx.missing;
    if (bundledCache) bundledCache[idx] = result ? 2 : 1;
    return result;
}

/* ----------------------------- table/search ---------------------------- */

- (NSString *)searchText
{
    NSText *ed;
    NSString *s;
    if (!searchField) return @"";
    ed = [searchField currentEditor];
    if (ed) {
        s = [ed string];
        if (s) return s;
    }
    s = [searchField stringValue];
    return s ? s : @"";
}

/* Puma 10.1's NSView has no setHidden:; toggle by removing/readding the
   click-through hint subview (retained by the panel ivar). */
- (void)setSearchHintVisible:(BOOL)visible
{
    if (!searchHint || !searchField) return;
    if (visible) {
        if ([searchHint superview] != searchField) {
            [searchField addSubview:searchHint];
            [searchHint setNeedsDisplay:YES];
        }
    } else if ([searchHint superview] == searchField) {
        [searchHint removeFromSuperview];
    }
}

- (void)rebuildFiltered
{
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    int total, n;
    const char *q;
    if (!db) {
        filteredCount = 0;
        return;
    }
    total = aqx_tlpdb_count(db);
    if (total > filteredCap) {
        int *nf = (int *)realloc(filtered, (size_t)total * sizeof(int));
        if (!nf) { filteredCount = 0; return; }
        filtered = nf;
        filteredCap = total;
    }
    q = [[self searchText] UTF8String];
    if (!q) q = "";
    n = aqx_tlpdb_search(db, q, 0, filtered, filteredCap);
    filteredCount = n;
}

- (void)reloadTable
{
    [table reloadData];
    [self layoutContents];
    [self updateButtons];
    [self updateStatus];
}

- (void)searchTextDidChange:(NSNotification *)note
{
    (void)note;
    if (searchHint)
        [self setSearchHintVisible:([[self searchText] length] == 0)];
    if (searchTimer) {
        [searchTimer invalidate];
        [searchTimer release];
        searchTimer = nil;
    }
    searchTimer = [[NSTimer timerWithTimeInterval:0.18
                                           target:self
                                         selector:@selector(applySearchFilter:)
                                         userInfo:nil
                                          repeats:NO] retain];
    [[NSRunLoop currentRunLoop] addTimer:searchTimer
                                 forMode:NSDefaultRunLoopMode];
}

- (void)controlTextDidChange:(NSNotification *)note
{
    [self searchTextDidChange:note];
}

- (void)applySearchFilter:(NSTimer *)timer
{
    if (searchTimer && timer == searchTimer) {
        [searchTimer release];
        searchTimer = nil;
    }
    [self rebuildFiltered];
    [self reloadTable];
}

- (void)searchChanged:(id)sender
{
    (void)sender;
    if (searchHint)
        [self setSearchHintVisible:([[self searchText] length] == 0)];
    if (searchTimer) {
        [searchTimer invalidate];
        [searchTimer release];
        searchTimer = nil;
    }
    [self rebuildFiltered];
    [self reloadTable];
}

- (int)numberOfRowsInTableView:(NSTableView *)tv
{
    (void)tv;
    return filteredCount;
}

- (id)tableView:(NSTableView *)tv
    objectValueForTableColumn:(NSTableColumn *)col row:(int)row
{
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    const aqx_pkg_entry *entry;
    NSString *ident;
    (void)tv;
    if (!db || row < 0 || row >= filteredCount) return @"";
    entry = aqx_tlpdb_get(db, filtered[row]);
    if (!entry) return @"";
    ident = [col identifier];
    if ([ident isEqualToString:@"name"]) {
        return aqx_nsstring(entry->name);
    } else if ([ident isEqualToString:@"status"]) {
        NSString *name = aqx_nsstring(entry->name);
        if ([self isInstalledName:name])
            return @"Installed";
        if ([self isBundledIndex:filtered[row]])
            return @"Bundled";
        if (entry->category && strcmp(entry->category, "Collection") == 0)
            return @"Collection";
        if (entry->category && strcmp(entry->category, "Scheme") == 0)
            return @"Scheme";
        return @"Available";
    } else {
        if (entry->shortdesc && entry->shortdesc[0])
            return aqx_nsstring(entry->shortdesc);
        return @"";
    }
}

- (void)updateButtons
{
    int row = table ? [table selectedRow] : -1;
    BOOL hasSel = (row >= 0 && row < filteredCount && catalog != NULL);
    BOOL installed = NO;
    if (hasSel) {
        const aqx_pkg_entry *e = aqx_tlpdb_get((const aqx_tlpdb *)catalog,
                                               filtered[row]);
        if (e) installed = [self isInstalledName:aqx_nsstring(e->name)];
    }
    [installButton setEnabled:(hasSel && !installed && !busyInstalling &&
                               !loadingCatalog)];
    [removeButton setEnabled:(hasSel && installed && !busyInstalling &&
                              !loadingCatalog)];
    [orphanButton setEnabled:(!busyInstalling && !loadingCatalog &&
                               [inventory count] > 0)];
    [refreshButton setEnabled:(!busyInstalling && !loadingCatalog)];
    [docsCheck setEnabled:(!busyInstalling && !loadingCatalog)];
    [searchField setEnabled:YES];
}

- (void)updateStatus
{
    NSString *s;
    if (busyMessage && [busyMessage length]) {
        s = busyMessage;
    } else if (loadingCatalog) {
        s = @"Loading package catalog...";
    } else if (lastPanelStatus && [lastPanelStatus length]) {
        s = lastPanelStatus;
    } else if (!catalog) {
        s = @"Package catalog not loaded";
    } else {
        s = [NSString stringWithFormat:
            @"%d packages match (%d installed in user tree)",
            filteredCount, (int)[inventory count]];
    }
    [statusField setStringValue:s];
}

- (void)notifyMainStatus:(NSString *)msg
{
    if (!msg) return;
    if (target && [target respondsToSelector:
            @selector(packagePanel:statusMessage:)])
        [target performSelector:@selector(packagePanel:statusMessage:)
                     withObject:self
                     withObject:msg];
}

- (void)notifyBusyChanged
{
    if (target && [target respondsToSelector:
            @selector(packagePanelBusyChanged:)])
        [target performSelector:@selector(packagePanelBusyChanged:)
                     withObject:self];
}

- (void)setPanelStatus:(NSString *)msg
{
    if (lastPanelStatus == msg) return;
    [lastPanelStatus release];
    lastPanelStatus = [msg copy];
    [self updateStatus];
    if (panelActive || loadingCatalog || busyInstalling)
        [self notifyMainStatus:msg];
}

- (void)progressMessage:(NSString *)msg
{
    if (!busyInstalling && !loadingCatalog) return;
    [busyMessage release];
    busyMessage = [msg copy];
    [self updateStatus];
    [self notifyMainStatus:msg];
    if ([progressSheet isShowing])
        [progressSheet updateTitle:nil detail:msg fraction:-2.0];
}

- (void)progressUpdate:(NSDictionary *)info
{
    NSString *msg = [info objectForKey:@"msg"];
    double frac = [[info objectForKey:@"fraction"] doubleValue];
    if (!busyInstalling && !loadingCatalog) return;
    [busyMessage release];
    busyMessage = [msg copy];
    [self updateStatus];
    [self notifyMainStatus:msg];
    if ([progressSheet isShowing])
        [progressSheet updateTitle:nil detail:msg fraction:frac];
}

- (void)tableSelectionChanged:(id)sender
{
    (void)sender;
    [self updateButtons];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
    (void)notification;
    [self updateButtons];
}

- (void)tableDoubleClicked:(id)sender
{
    int row = [table selectedRow];
    const aqx_pkg_entry *e;
    (void)sender;
    if (!catalog || row < 0 || row >= filteredCount) return;
    e = aqx_tlpdb_get((const aqx_tlpdb *)catalog, filtered[row]);
    if (!e) return;
    if ([self isInstalledName:aqx_nsstring(e->name)])
        [self removeClicked:nil];
    else
        [self installClicked:nil];
}

- (BOOL)isBusy
{
    return loadingCatalog || busyInstalling;
}

- (int)installedPackageCount
{
    return (int)[inventory count];
}

/* Maintenance reset: wipe the user TeX tree and inventory so the package
   manager returns to its fresh, bundled-only default state. */
- (BOOL)resetInstalledPackages
{
    NSFileManager *fm = [NSFileManager defaultManager];
    char *lsrErr = NULL;
    aqx_dbg("resetInstalledPackages begin");
    if (busyInstalling || sheetActive || [progressSheet isShowing])
        return NO;
    if (searchTimer) {
        [searchTimer invalidate];
        [searchTimer release];
        searchTimer = nil;
    }
    if ([fm fileExistsAtPath:userTexmf]) {
        if (![fm removeFileAtPath:userTexmf handler:nil])
            return NO;
    }
    if ([fm fileExistsAtPath:inventoryPath])
        [fm removeFileAtPath:inventoryPath handler:nil];
    if ([fm fileExistsAtPath:formatStatePath])
        [fm removeFileAtPath:formatStatePath handler:nil];
    [inventory removeAllObjects];
    [dismissedMissing removeAllObjects];
    [pendingMissingFile release];
    pendingMissingFile = nil;
    [self ensureDirectories];
    aqx_pkg_regen_lsr([userTexmf UTF8String], &lsrErr);
    if (lsrErr) free(lsrErr);
    [self saveInventory];
    [self rebuildFiltered];
    [table reloadData];
    [self updateButtons];
    [self setPanelStatus:@"Installed packages reset to default"];
    [self notifyMainStatus:lastPanelStatus];
    if (target && [target respondsToSelector:
            @selector(packagePanelDidChangePackages:)])
        [target performSelector:@selector(packagePanelDidChangePackages:)
                     withObject:self];
    aqx_dbg("resetInstalledPackages done");
    return YES;
}

/* ------------------------- catalog lifecycle --------------------------- */

- (void)activate
{
    panelActive = YES;
    [self updateButtons];
    if (!catalog) {
        if (!loadingCatalog && !busyInstalling)
            [self startCatalogLoadForce:NO];
    } else {
        long mt = aqx_path_mtime([[cacheDir stringByAppendingPathComponent:
                                          @"texlive.tlpdb"] UTF8String]);
        long now = (long)aqx_panel_now();
        if (mt <= 0 || (now - mt) >= AQX_PKG_CATALOG_MAX_AGE) {
            if (!loadingCatalog && !busyInstalling)
                [self startCatalogLoadForce:NO];
        } else {
            [self updateStatus];
        }
    }
}

- (void)setPanelActive:(BOOL)flag
{
    panelActive = flag;
}

- (void)startCatalogLoadForce:(BOOL)force
{
    NSMutableDictionary *job;
    if (loadingCatalog || busyInstalling) return;
    loadingCatalog = YES;
    aqx_dbg("startCatalogLoadForce begin");
    [self updateButtons];
    [self updateStatus];
    [self notifyBusyChanged];
    job = [NSMutableDictionary dictionary];
    [job setObject:cacheDir forKey:@"cacheDir"];
    [job setObject:[self baseURL] forKey:@"baseURL"];
    {
        NSString *ca = [self cafilePath];
        if (ca) [job setObject:ca forKey:@"cafile"];
    }
    [job setObject:[NSNumber numberWithInt:(force ? 1 : 0)] forKey:@"force"];
    aqx_dbg("detaching catalogWorker");
    [NSThread detachNewThreadSelector:@selector(catalogWorker:)
                             toTarget:self
                           withObject:job];
}

- (void)catalogWorker:(NSDictionary *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    AQXPackageTaskResult *res = [[AQXPackageTaskResult alloc] init];
    NSString *cacheDirJ = [job objectForKey:@"cacheDir"];
    NSString *baseURL = [job objectForKey:@"baseURL"];
    NSString *cafile = [job objectForKey:@"cafile"];
    BOOL force = [[job objectForKey:@"force"] intValue] != 0;
    NSString *tp = [cacheDirJ stringByAppendingPathComponent:@"texlive.tlpdb"];
    NSString *tpXz = [cacheDirJ stringByAppendingPathComponent:@"texlive.tlpdb.xz.tmp"];
    NSString *tpRawTmp = [cacheDirJ stringByAppendingPathComponent:@"texlive.tlpdb.tmp"];
    NSString *jsonPath = [cacheDirJ stringByAppendingPathComponent:@"ctan-packages.json"];
    NSString *jsonTmp = [cacheDirJ stringByAppendingPathComponent:@"ctan-packages.json.tmp"];
    long now = (long)aqx_panel_now();
    long mt = aqx_path_mtime([tp UTF8String]);
    long jmt = aqx_path_mtime([jsonPath UTF8String]);
    BOOL haveCatalog = (mt > 0 && aqx_path_size([tp UTF8String]) > 65536);
    BOOL fresh = haveCatalog && (now - mt) < AQX_PKG_CATALOG_MAX_AGE;
    NSString *refreshErr = nil;
    NSString *info = nil;

    res->kind = 1;
    aqx_dbg("catalogWorker begin");
    aqx_post_progress(self, @"Fetching package catalog...", -1.0);
    if (force || !fresh) {
        NSString *u = [baseURL stringByAppendingString:@"tlpkg/texlive.tlpdb.xz"];
        NSString *e = aqx_pkg_download(u, tpXz, cafile, @"Fetching package catalog", self, 0.0, 1.0);
        if (!e) {
            char *xzerr = NULL;
            if (aqx_xz_decompress_file([tpXz UTF8String], [tpRawTmp UTF8String], &xzerr) == 0 &&
                aqx_path_size([tpRawTmp UTF8String]) > 65536) {
                remove([tp UTF8String]);
                if (rename([tpRawTmp UTF8String], [tp UTF8String]) != 0) {
                    e = @"could not store package catalog";
                }
            } else {
                e = xzerr ? aqx_nsstring(xzerr) : @"could not decompress package catalog";
            }
            if (xzerr) free(xzerr);
            remove([tpXz UTF8String]);
            remove([tpRawTmp UTF8String]);
        }
        if (e) {
            /* Fallback: try the uncompressed catalog directly. */
            NSString *u2 = [baseURL stringByAppendingString:@"tlpkg/texlive.tlpdb"];
            NSString *e2 = aqx_pkg_download(u2, tpRawTmp, cafile,
                                            @"Fetching package catalog", self, 0.0, 1.0);
            if (!e2 && aqx_path_size([tpRawTmp UTF8String]) > 65536) {
                remove([tp UTF8String]);
                if (rename([tpRawTmp UTF8String], [tp UTF8String]) != 0)
                    e2 = @"could not store package catalog";
            }
            if (e2) {
                refreshErr = [e2 retain];
                remove([tpRawTmp UTF8String]);
                if (!haveCatalog) {
                    res->error = [refreshErr retain];
                    [self performSelectorOnMainThread:@selector(catalogTaskFinished:)
                                           withObject:res waitUntilDone:NO];
                    [res release];
                    [pool release];
                    return;
                }
            } else {
                e = nil;
            }
        }
        if (e) { /* already handled via fallback above */ }
    }
    /* CTAN captions are optional; refresh them alongside the catalog and
       keep any cached copy on failure. */
    if (force || jmt <= 0 || (now - jmt) >= AQX_PKG_CATALOG_MAX_AGE) {
        NSString *u3 = @"https://ctan.org/json/2.0/packages";
        NSString *e3 = aqx_pkg_download(u3, jsonTmp, cafile,
                                        @"Fetching package descriptions", self, 0.0, 1.0);
        if (!e3 && aqx_path_size([jsonTmp UTF8String]) > 1000) {
            remove([jsonPath UTF8String]);
            rename([jsonTmp UTF8String], [jsonPath UTF8String]);
        }
        remove([jsonTmp UTF8String]);
    }
    aqx_post_progress(self, @"Reading package catalog...", -1.0);
    {
        NSData *data = [NSData dataWithContentsOfFile:tp];
        aqx_tlpdb *db = NULL;
        char *perr = NULL;
        if (!data || [data length] < 64) {
            res->error = [@"Package catalog is missing or empty" retain];
        } else {
            db = aqx_tlpdb_parse((const char *)[data bytes],
                                 (size_t)[data length], &perr);
            if (!db) {
                res->error = [perr ? aqx_nsstring(perr) :
                                     @"Could not parse package catalog" retain];
            }
            if (perr) free(perr);
        }
        if (db) {
            NSData *jdata = [NSData dataWithContentsOfFile:jsonPath];
            if (jdata && [jdata length] > 2)
                aqx_tlpdb_apply_ctan_json(db, (const char *)[jdata bytes],
                                          (size_t)[jdata length]);
            res->newCatalog = db;
            if (refreshErr)
                info = [NSString stringWithFormat:
                    @"Using cached catalog (%d packages); refresh failed: %@",
                    aqx_tlpdb_count(db), refreshErr];
            else
                info = [NSString stringWithFormat:@"Catalog ready: %d packages",
                                                 aqx_tlpdb_count(db)];
        }
    }
    if (refreshErr) [refreshErr release];
    [res->info release];
    res->info = [info copy];
    aqx_dbg("catalogWorker posting finished");
    [self performSelectorOnMainThread:@selector(catalogTaskFinished:)
                           withObject:res waitUntilDone:NO];
    [res release];
    [pool release];
}

- (void)applyCatalog:(aqx_tlpdb *)db info:(NSString *)info error:(NSString *)err
{
    if (db) {
        if (catalog) aqx_tlpdb_free((aqx_tlpdb *)catalog);
        catalog = db;
        free(bundledCache);
        bundledCache = (unsigned char *)calloc(
            (size_t)aqx_tlpdb_count(db), 1);
        [self rebuildFiltered];
        [table reloadData];
        [self setPanelStatus:info ? info : @"Catalog ready"];
    } else if (err) {
        [self setPanelStatus:[NSString stringWithFormat:@"Catalog error: %@", err]];
    }
    [self updateButtons];
    [self updateStatus];
    if (db) [self processPendingMissing];
}

- (void)catalogTaskFinished:(AQXPackageTaskResult *)res
{
    aqx_tlpdb *db = (aqx_tlpdb *)res->newCatalog;
    res->newCatalog = NULL;
    aqx_dbg("catalogTaskFinished begin");
    loadingCatalog = NO;
    [busyMessage release];
    busyMessage = nil;
    if (db) [self applyCatalog:db info:res->info error:nil];
    else [self applyCatalog:NULL info:nil error:res->error];
    [self notifyBusyChanged];
}

- (void)refreshCatalogClicked:(id)sender
{
    (void)sender;
    if (loadingCatalog || busyInstalling) return;
    [self setPanelStatus:@"Refreshing package catalog..."];
    [self startCatalogLoadForce:YES];
}

/* ------------------------- dependency planning ------------------------- */

- (void)planVisitIndex:(int)idx plan:(NSMutableArray *)plan
                 seen:(NSMutableSet *)seen rootIndex:(int)rootIdx
{
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    const aqx_pkg_entry *entry;
    NSString *name;
    NSArray *deps;
    NSEnumerator *e;
    NSString *dep;
    if (!db || idx < 0 || idx >= aqx_tlpdb_count(db)) return;
    entry = aqx_tlpdb_get(db, idx);
    if (!entry) return;
    name = aqx_nsstring(entry->name);
    if (![name length] || [seen containsObject:name]) return;
    [seen addObject:name];
    if (idx == rootIdx && [self isInstalledName:name]) return;
    if (idx != rootIdx) {
        if (entry->flags & AQX_PKG_FLAG_INTERNAL) return;
        if ([self isInstalledName:name] || [self isBundledIndex:idx]) return;
    }
    deps = aqx_deps_for_entry((aqx_tlpdb *)db, idx);
    e = [deps objectEnumerator];
    while ((dep = [e nextObject])) {
        int di;
        if ([dep length] > 0 && [dep characterAtIndex:0] == '0' &&
            [dep hasPrefix:@"00texlive"])
            continue;
        di = aqx_tlpdb_find(db, [dep UTF8String]);
        if (di >= 0)
            [self planVisitIndex:di plan:plan seen:seen rootIndex:rootIdx];
    }
    /* Do not add a package already installed unless it is the explicit root
       (which was handled by the caller before scheduling). */
    if (idx != rootIdx && ([self isInstalledName:name] ||
                           [self isBundledIndex:idx]))
        return;
    [plan addObject:[NSNumber numberWithInt:idx]];
}

- (NSArray *)planForRootIndex:(int)rootIdx
{
    NSMutableArray *plan = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    if (!catalog || rootIdx < 0) return plan;
    [self planVisitIndex:rootIdx plan:plan seen:seen rootIndex:rootIdx];
    return plan;
}

- (NSString *)planMessageForPlan:(NSArray *)plan rootIndex:(int)rootIdx
{
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    const aqx_pkg_entry *root;
    NSMutableString *msg = [NSMutableString string];
    NSMutableArray *depNames = [NSMutableArray array];
    BOOL warning = NO;
    long totalSize = 0;
    BOOL includeDocs = ([docsCheck state] == NSOnState);
    NSEnumerator *e;
    NSNumber *num;
    int i;
    if (!db || rootIdx < 0) return @"";
    root = aqx_tlpdb_get(db, rootIdx);
    if (!root) return @"";
    [msg appendFormat:@"Package: %@\n", aqx_nsstring(root->name)];
    if (root->shortdesc && root->shortdesc[0])
        [msg appendFormat:@"%@\n\n", aqx_nsstring(root->shortdesc)];
    e = [plan objectEnumerator];
    while ((num = [e nextObject])) {
        int idx = [num intValue];
        const aqx_pkg_entry *ent = aqx_tlpdb_get(db, idx);
        if (!ent) continue;
        if (idx != rootIdx)
            [depNames addObject:aqx_nsstring(ent->name)];
        totalSize += ent->containersize;
        if (includeDocs) totalSize += ent->docsize + ent->srcsize;
        if (ent->flags & (AQX_PKG_FLAG_EXECUTE | AQX_PKG_FLAG_POSTACTION |
                          AQX_PKG_FLAG_BINFILES | AQX_PKG_FLAG_SCRIPTS))
            warning = YES;
    }
    if ([depNames count] > 0) {
        [msg appendString:@"Packages to install: "];
        for (i = 0; i < (int)[depNames count] && i < 10; i++) {
            if (i) [msg appendString:@", "];
            [msg appendString:[depNames objectAtIndex:i]];
        }
        if ((int)[depNames count] > 10)
            [msg appendFormat:@", and %d more", (int)[depNames count] - 10];
        [msg appendString:@"\n"];
    } else {
        [msg appendString:@"No additional packages need to be installed.\n"];
    }
    [msg appendFormat:@"Download size: %@%@\n",
        aqx_pkg_size_string(totalSize),
        includeDocs ? @" (including docs/source)" : @" (docs/source skipped)"];
    if (warning) {
        [msg appendString:
            @"\nWarning: this selection includes packages with scripts or "
            @"binaries. AquaTeX installs their files into your user tree but "
            @"does not execute package scripts.\n"];
    }
    return msg;
}

- (void)startInstallPlan:(NSArray *)plan rootIndex:(int)rootIdx
            explicitName:(NSString *)explicitName
             missingFile:(NSString *)missingFile
{
    NSMutableDictionary *job;
    NSMutableArray *names = [NSMutableArray array];
    NSEnumerator *e;
    NSNumber *num;
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    if (busyInstalling || loadingCatalog || !catalog) return;
    e = [plan objectEnumerator];
    while ((num = [e nextObject])) {
        const aqx_pkg_entry *ent = aqx_tlpdb_get(db, [num intValue]);
        if (ent) [names addObject:aqx_nsstring(ent->name)];
    }
    if ([names count] == 0) return;
    busyInstalling = YES;
    [busyMessage release];
    busyMessage = [@"Preparing installation..." copy];
    [self updateButtons];
    [self updateStatus];
    [self notifyBusyChanged];
    [self notifyMainStatus:busyMessage];
    job = [NSMutableDictionary dictionary];
    [job setObject:names forKey:@"names"];
    [job setObject:(explicitName ? explicitName : @"") forKey:@"explicitName"];
    [job setObject:[NSNumber numberWithInt:
        ([docsCheck state] == NSOnState ? 1 : 0)] forKey:@"includeDocs"];
    [job setObject:(missingFile ? missingFile : @"") forKey:@"missingFile"];
    [job setObject:cacheDir forKey:@"cacheDir"];
    [job setObject:userTexmf forKey:@"userTexmf"];
    [job setObject:[self baseURL] forKey:@"baseURL"];
    {
        NSString *ca = [self cafilePath];
        if (ca) [job setObject:ca forKey:@"cafile"];
    }
    if ([progressSheet isShowing]) {
        [progressSheet beginProgressWithTitle:@"Installing TeX Packages"
                                       detail:busyMessage fraction:0.0];
    }
    [NSThread detachNewThreadSelector:@selector(installWorker:)
                             toTarget:self
                           withObject:job];
}

- (void)installWorker:(NSDictionary *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    AQXPackageTaskResult *res = [[AQXPackageTaskResult alloc] init];
    NSArray *names = [job objectForKey:@"names"];
    NSString *explicitName = [job objectForKey:@"explicitName"];
    BOOL includeDocs = [[job objectForKey:@"includeDocs"] intValue] != 0;
    NSString *missingFile = [job objectForKey:@"missingFile"];
    NSString *cacheDirJ = [job objectForKey:@"cacheDir"];
    NSString *userTexmfJ = [job objectForKey:@"userTexmf"];
    NSString *baseURL = [job objectForKey:@"baseURL"];
    NSString *cafile = [job objectForKey:@"cafile"];
    const aqx_tlpdb *db = (const aqx_tlpdb *)catalog;
    int total = (int)[names count];
    int i;
    NSString *errMsg = nil;
    NSMutableArray *warnNotes = [NSMutableArray array];
    NSSet *fmtNames = aqx_load_format_dep_names();

    res->kind = 2;
    for (i = 0; i < total; i++) {
        NSString *name = [names objectAtIndex:i];
        int idx = aqx_tlpdb_find(db, [name UTF8String]);
        const aqx_pkg_entry *entry = aqx_tlpdb_get(db, idx);
        NSString *url;
        NSString *tmpPath;
        NSString *dlErr;
        aqx_extract_result ex;
        char *exErr = NULL;
        NSMutableArray *files;
        int formatAffected = 0;
        int hasScripts = 0;
        int hasBinaries = 0;
        int j;
        NSMutableDictionary *rd;
        NSArray *requires;
        if (!entry || !aqx_is_safe_pkg_name([name UTF8String])) {
            errMsg = [NSString stringWithFormat:@"Invalid package: %@", name];
            break;
        }
        aqx_post_progress(self,
            [NSString stringWithFormat:@"Downloading %@ (%d/%d)...",
                name, i + 1, total],
            ((double)i) / (double)total);
        url = [baseURL stringByAppendingFormat:@"archive/%@.tar.xz", name];
        tmpPath = [cacheDirJ stringByAppendingFormat:
            @"/download-%@.tar.xz", name];
        dlErr = aqx_pkg_download(url, tmpPath, cafile,
            [NSString stringWithFormat:@"Downloading %@", name], self,
            ((double)i) / (double)total, 0.8 / (double)total);
        if (dlErr) {
            errMsg = [NSString stringWithFormat:@"%@: %@", name, dlErr];
            remove([tmpPath UTF8String]);
            break;
        }
        memset(&ex, 0, sizeof(ex));
        if (aqx_pkg_extract_archive([tmpPath UTF8String],
                                    [userTexmfJ UTF8String], 0,
                                    &ex, &exErr) != 0) {
            errMsg = [NSString stringWithFormat:@"%@: %@", name,
                exErr ? aqx_nsstring(exErr) : @"extraction failed"];
            if (exErr) free(exErr);
            remove([tmpPath UTF8String]);
            break;
        }
        remove([tmpPath UTF8String]);
        aqx_post_progress(self,
            [NSString stringWithFormat:@"Extracting %@ (%d/%d)...",
                name, i + 1, total],
            (((double)i) + 0.8) / (double)total);
        files = [NSMutableArray array];
        for (j = 0; j < ex.count; j++)
            [files addObject:aqx_nsstring(ex.files[j])];
        if ([fmtNames count] > 0)
            formatAffected |= aqx_files_affect_format(files, fmtNames);
        else
            formatAffected |= ex.format_affected;
        hasScripts |= ex.has_scripts || ((entry->flags & AQX_PKG_FLAG_SCRIPTS) != 0);
        hasBinaries |= ex.has_binaries || ((entry->flags & AQX_PKG_FLAG_BINFILES) != 0);
        aqx_extract_result_free(&ex);

        if (includeDocs && entry->docsize > 0) {
            NSString *du = [baseURL stringByAppendingFormat:
                @"archive/%@.doc.tar.xz", name];
            NSString *dt = [cacheDirJ stringByAppendingFormat:
                @"/download-%@.doc.tar.xz", name];
            NSString *de = aqx_pkg_download(du, dt, cafile,
                [NSString stringWithFormat:@"Downloading %@ docs", name], self,
                (((double)i) + 0.8) / (double)total, 0.1 / (double)total);
            if (!de) {
                memset(&ex, 0, sizeof(ex));
                if (aqx_pkg_extract_archive([dt UTF8String],
                        [userTexmfJ UTF8String], 1, &ex, &exErr) == 0) {
                    for (j = 0; j < ex.count; j++)
                        [files addObject:aqx_nsstring(ex.files[j])];
                    hasScripts |= ex.has_scripts;
                    hasBinaries |= ex.has_binaries;
                    aqx_extract_result_free(&ex);
                } else {
                    if (exErr) free(exErr);
                    exErr = NULL;
                    [warnNotes addObject:[NSString stringWithFormat:
                        @"%@: documentation extraction failed", name]];
                }
            } else {
                [warnNotes addObject:[NSString stringWithFormat:
                    @"%@: documentation download failed (%@)", name, de]];
            }
            remove([dt UTF8String]);
        }
        if (includeDocs && entry->srcsize > 0) {
            NSString *su = [baseURL stringByAppendingFormat:
                @"archive/%@.source.tar.xz", name];
            NSString *st = [cacheDirJ stringByAppendingFormat:
                @"/download-%@.source.tar.xz", name];
            NSString *se = aqx_pkg_download(su, st, cafile,
                [NSString stringWithFormat:@"Downloading %@ source", name], self,
                (((double)i) + 0.9) / (double)total, 0.1 / (double)total);
            if (!se) {
                memset(&ex, 0, sizeof(ex));
                if (aqx_pkg_extract_archive([st UTF8String],
                        [userTexmfJ UTF8String], 1, &ex, &exErr) == 0) {
                    for (j = 0; j < ex.count; j++)
                        [files addObject:aqx_nsstring(ex.files[j])];
                    hasScripts |= ex.has_scripts;
                    hasBinaries |= ex.has_binaries;
                    aqx_extract_result_free(&ex);
                } else {
                    if (exErr) free(exErr);
                    exErr = NULL;
                    [warnNotes addObject:[NSString stringWithFormat:
                        @"%@: source extraction failed", name]];
                }
            } else {
                [warnNotes addObject:[NSString stringWithFormat:
                    @"%@: source download failed (%@)", name, se]];
            }
            remove([st UTF8String]);
        }

        requires = aqx_deps_for_entry((aqx_tlpdb *)db, idx);
        rd = [NSMutableDictionary dictionary];
        [rd setObject:name forKey:@"name"];
        [rd setObject:[NSNumber numberWithInt:entry->revision] forKey:@"revision"];
        [rd setObject:files forKey:@"files"];
        [rd setObject:requires forKey:@"requires"];
        [rd setObject:[NSNumber numberWithInt:formatAffected] forKey:@"formatAffected"];
        [rd setObject:[NSNumber numberWithInt:hasScripts] forKey:@"hasScripts"];
        [rd setObject:[NSNumber numberWithInt:hasBinaries] forKey:@"hasBinaries"];
        [rd setObject:[NSNumber numberWithInt:
            ([name isEqualToString:explicitName] ||
             (explicitName && [explicitName length] &&
              [name caseInsensitiveCompare:explicitName] == NSOrderedSame)) ? 1 : 0]
            forKey:@"explicit"];
        [rd setObject:[NSNumber numberWithInt:(includeDocs ? 1 : 0)] forKey:@"includeDocs"];
        [rd setObject:[NSNumber numberWithLong:(long)aqx_panel_now()] forKey:@"installedTime"];
        [res->installed addObject:rd];
        res->formatAffected = res->formatAffected || (formatAffected != 0);
        aqx_post_progress(self,
            [NSString stringWithFormat:@"Installed %@ (%d/%d)",
                name, i + 1, total],
            ((double)(i + 1)) / (double)total);
    }
    if ([res->installed count] > 0) {
        char *lsrErr = NULL;
        if (aqx_pkg_regen_lsr([userTexmfJ UTF8String], &lsrErr) != 0) {
            if (!errMsg)
                errMsg = [NSString stringWithFormat:@"ls-R update failed: %@",
                    lsrErr ? aqx_nsstring(lsrErr) : @"unknown error"];
            if (lsrErr) free(lsrErr);
        }
    }
    if (errMsg) res->error = [errMsg copy];
    if ([warnNotes count] > 0)
        res->info = [[warnNotes componentsJoinedByString:@"; "] copy];
    res->recompileAfter = ([missingFile length] > 0 && errMsg == nil) ? YES : NO;
    [self performSelectorOnMainThread:@selector(installTaskFinished:)
                           withObject:res waitUntilDone:NO];
    [res release];
    [pool release];
}

- (void)installTaskFinished:(AQXPackageTaskResult *)res
{
    int count = (int)[res->installed count];
    NSEnumerator *e;
    NSDictionary *rd;
    BOOL anyFormat = res->formatAffected;
    NSString *installedNames = nil;
    busyInstalling = NO;
    [progressSheet close];
    sheetActive = NO;
    [busyMessage release];
    busyMessage = nil;
    if (count > 0) {
        NSMutableArray *names = [NSMutableArray array];
        e = [res->installed objectEnumerator];
        while ((rd = [e nextObject])) {
            NSString *name = [rd objectForKey:@"name"];
            NSMutableDictionary *ent = [NSMutableDictionary dictionary];
            [names addObject:name];
            [ent setObject:name forKey:@"name"];
            [ent setObject:[rd objectForKey:@"revision"] forKey:@"revision"];
            [ent setObject:[rd objectForKey:@"files"] forKey:@"files"];
            [ent setObject:[rd objectForKey:@"requires"] forKey:@"requires"];
            [ent setObject:[rd objectForKey:@"formatAffected"] forKey:@"formatAffected"];
            [ent setObject:[rd objectForKey:@"hasScripts"] forKey:@"hasScripts"];
            [ent setObject:[rd objectForKey:@"hasBinaries"] forKey:@"hasBinaries"];
            [ent setObject:[rd objectForKey:@"explicit"] forKey:@"explicit"];
            [ent setObject:[rd objectForKey:@"includeDocs"] forKey:@"includeDocs"];
            [ent setObject:[rd objectForKey:@"installedTime"] forKey:@"installedTime"];
            [inventory setObject:ent forKey:name];
        }
        [self saveInventory];
        installedNames = [names componentsJoinedByString:@", "];
        if (target && [target respondsToSelector:@selector(packagePanelDidChangePackages:)])
            [target performSelector:@selector(packagePanelDidChangePackages:)
                         withObject:self];
        [table reloadData];
    }
    [self updateButtons];
    if (res->error) {
        NSString *m = res->error;
        if (count > 0)
            m = [NSString stringWithFormat:@"%@\n\nInstalled before failure: %@",
                 res->error, installedNames];
        [self setPanelStatus:[NSString stringWithFormat:@"Install failed: %@",
                                                                    res->error]];
        [self notifyMainStatus:lastPanelStatus];
        if (!sheetActive)
            [self presentSheetWithTitle:@"Package installation failed"
                message:m defaultButton:@"OK" altButton:nil sheetAction:0];
        else
            NSRunAlertPanel(@"Package installation failed", @"%@", @"OK", nil, nil, m);
    } else {
        NSString *m = [NSString stringWithFormat:@"Installed %d package%@ successfully: %@",
            count, (count == 1 ? @"" : @"s"), installedNames ? installedNames : @""];
        if (res->info && [res->info length])
            m = [m stringByAppendingFormat:@" (%@)", res->info];
        [self setPanelStatus:m];
        [self notifyMainStatus:m];
    }
    [self updateStatus];
    if (res->error == nil && (res->recompileAfter || anyFormat) &&
        target && [target respondsToSelector:@selector(packagePanelRequestsRecompile:)]) {
        if (anyFormat) {
            [self setPanelStatus:
                @"Package installed; rebuilding TeX format cache..."];
        }
        [target performSelector:@selector(packagePanelRequestsRecompile:)
                     withObject:self];
    }
    if (res->recompileAfter) {
        [pendingMissingFile release];
        pendingMissingFile = nil;
        [dismissedMissing removeAllObjects];
    } else {
        [self performSelector:@selector(processPendingMissing)
                   withObject:nil afterDelay:0.15];
    }
    [self notifyBusyChanged];
}

/* ----------------------------- UI actions ------------------------------ */

- (void)installClicked:(id)sender
{
    int row = [table selectedRow];
    int idx;
    const aqx_pkg_entry *entry;
    NSString *name;
    NSArray *plan;
    NSString *msg;
    (void)sender;
    if (loadingCatalog || busyInstalling || !catalog || sheetActive) return;
    if (row < 0 || row >= filteredCount) return;
    idx = filtered[row];
    entry = aqx_tlpdb_get((const aqx_tlpdb *)catalog, idx);
    if (!entry) return;
    name = aqx_nsstring(entry->name);
    if ([self isInstalledName:name]) {
        [self setPanelStatus:[NSString stringWithFormat:@"%@ is already installed", name]];
        return;
    }
    plan = [self planForRootIndex:idx];
    if ([plan count] == 0) return;
    msg = [self planMessageForPlan:plan rootIndex:idx];
    [sheetPlan release];
    [sheetExplicitName release];
    [sheetMissingFile release];
    sheetPlan = [plan copy];
    sheetExplicitName = [name copy];
    sheetMissingFile = nil;
    sheetRootIndex = idx;
    sheetAction = 1;
    sheetActive = YES;
    [progressSheet showConfirmationForWindow:[self hostWindow]
                                       title:@"Install TeX package?"
                                     message:msg
                               defaultButton:@"Install"
                                   altButton:@"Cancel"];
}

- (void)removeClicked:(id)sender
{
    int row = [table selectedRow];
    const aqx_pkg_entry *entry;
    NSString *name;
    NSEnumerator *e;
    NSString *other;
    NSMutableArray *dependents;
    NSDictionary *ent;
    (void)sender;
    if (loadingCatalog || busyInstalling || !catalog || sheetActive) return;
    if (row < 0 || row >= filteredCount) return;
    entry = aqx_tlpdb_get((const aqx_tlpdb *)catalog, filtered[row]);
    if (!entry) return;
    name = aqx_nsstring(entry->name);
    if (![self isInstalledName:name]) return;
    dependents = [NSMutableArray array];
    e = [inventory keyEnumerator];
    while ((other = [e nextObject])) {
        NSArray *req;
        if ([other isEqualToString:name]) continue;
        ent = [inventory objectForKey:other];
        req = [ent objectForKey:@"requires"];
        if ([req isKindOfClass:[NSArray class]] && [req containsObject:name])
            [dependents addObject:other];
    }
    if ([dependents count] > 0) {
        NSString *m = [NSString stringWithFormat:
            @"Cannot remove %@ because it is required by: %@.\n\n"
            @"Remove the dependent package(s) first.",
            name, [dependents componentsJoinedByString:@", "]];
        [self presentSheetWithTitle:@"Package is required" message:m
                      defaultButton:@"OK" altButton:nil sheetAction:0];
        return;
    }
    [sheetNames release];
    sheetNames = [[NSArray alloc] initWithObjects:name, nil];
    sheetAction = 2;
    sheetActive = YES;
    {
        NSString *m = [NSString stringWithFormat:
            @"Remove %@ and its installed files from your user TeX tree?", name];
        [progressSheet showConfirmationForWindow:[self hostWindow]
                                           title:@"Remove package?"
                                         message:m
                                   defaultButton:@"Remove"
                                       altButton:@"Cancel"];
    }
}

- (NSArray *)orphanNames
{
    NSMutableSet *explicit = [NSMutableSet set];
    NSMutableSet *reachable = [NSMutableSet set];
    NSMutableArray *queue = [NSMutableArray array];
    NSMutableArray *orphans = [NSMutableArray array];
    NSEnumerator *e;
    NSString *name;
    int qi = 0;
    e = [inventory keyEnumerator];
    while ((name = [e nextObject])) {
        NSDictionary *ent = [inventory objectForKey:name];
        if ([[ent objectForKey:@"explicit"] intValue]) {
            [explicit addObject:name];
            [reachable addObject:name];
            [queue addObject:name];
        }
    }
    while (qi < (int)[queue count]) {
        NSString *cur = [queue objectAtIndex:qi++];
        NSDictionary *ent = [inventory objectForKey:cur];
        NSArray *req = [ent objectForKey:@"requires"];
        int j;
        if (![req isKindOfClass:[NSArray class]]) continue;
        for (j = 0; j < (int)[req count]; j++) {
            NSString *dep = [req objectAtIndex:j];
            if ([inventory objectForKey:dep] && ![reachable containsObject:dep]) {
                [reachable addObject:dep];
                [queue addObject:dep];
            }
        }
    }
    e = [inventory keyEnumerator];
    while ((name = [e nextObject])) {
        if (![reachable containsObject:name] && ![explicit containsObject:name])
            [orphans addObject:name];
    }
    return [orphans sortedArrayUsingSelector:@selector(compare:)];
}

- (void)removePackageNames:(NSArray *)names verb:(NSString *)verb
{
    NSMutableArray *files = [NSMutableArray array];
    NSMutableArray *removed = [NSMutableArray array];
    BOOL formatAffected = NO;
    NSEnumerator *e;
    NSString *name;
    NSMutableDictionary *job;
    if (!names || ![names count]) return;
    if (busyInstalling || loadingCatalog) return;
    e = [names objectEnumerator];
    while ((name = [e nextObject])) {
        NSDictionary *ent = [inventory objectForKey:name];
        NSArray *fl;
        if (!ent) continue;
        fl = [ent objectForKey:@"files"];
        if ([fl isKindOfClass:[NSArray class]]) [files addObjectsFromArray:fl];
        if ([[ent objectForKey:@"formatAffected"] intValue]) formatAffected = YES;
        [removed addObject:name];
    }
    if ([removed count] == 0) return;
    busyInstalling = YES;
    [busyMessage release];
    busyMessage = [[NSString stringWithFormat:@"Removing %d package%@...",
        (int)[removed count], ([removed count] == 1 ? @"" : @"s")] copy];
    [self updateButtons];
    [self updateStatus];
    [self notifyBusyChanged];
    [self notifyMainStatus:busyMessage];
    job = [NSMutableDictionary dictionary];
    [job setObject:files forKey:@"files"];
    [job setObject:removed forKey:@"removed"];
    [job setObject:verb forKey:@"verb"];
    [job setObject:[NSNumber numberWithInt:(formatAffected ? 1 : 0)]
            forKey:@"formatAffected"];
    if ([progressSheet isShowing]) {
        [progressSheet beginProgressWithTitle:@"Removing TeX Packages"
                                       detail:busyMessage fraction:0.0];
    }
    [NSThread detachNewThreadSelector:@selector(removeWorker:)
                             toTarget:self
                           withObject:job];
}

- (void)removeWorker:(NSDictionary *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSArray *files = [job objectForKey:@"files"];
    NSArray *removed = [job objectForKey:@"removed"];
    NSString *verb = [job objectForKey:@"verb"];
    int formatAffected = [[job objectForKey:@"formatAffected"] intValue];
    int n = (int)[files count];
    char **cfiles = NULL;
    char *err = NULL;
    char *lsrErr = NULL;
    NSMutableDictionary *info;
    NSString *errMsg = nil;
    int i;
    aqx_dbg("removeWorker begin");
    aqx_post_progress(self, @"Removing installed files...", 0.2);
    if (n > 0) {
        cfiles = (char **)malloc((size_t)n * sizeof(char *));
        if (cfiles) {
            for (i = 0; i < n; i++)
                cfiles[i] = (char *)[[files objectAtIndex:i] UTF8String];
            aqx_dbg("removeWorker calling remove_files");
            aqx_pkg_remove_files([userTexmf UTF8String], cfiles, n, &err);
            aqx_dbg("removeWorker remove_files done");
            free(cfiles);
            if (err) {
                errMsg = [aqx_nsstring(err) retain];
                free(err);
            }
        }
    }
    aqx_post_progress(self, @"Updating ls-R database...", 0.7);
    aqx_dbg("removeWorker calling regen_lsr");
    if (aqx_pkg_regen_lsr([userTexmf UTF8String], &lsrErr) != 0 && !errMsg) {
        errMsg = [aqx_nsstring(lsrErr ? lsrErr : "ls-R update failed") retain];
    }
    if (lsrErr) free(lsrErr);
    aqx_dbg("removeWorker regen_lsr done");
    aqx_post_progress(self, @"Removed packages.", 1.0);
    info = [NSMutableDictionary dictionary];
    [info setObject:removed forKey:@"removed"];
    [info setObject:(verb ? verb : @"Removed") forKey:@"verb"];
    [info setObject:[NSNumber numberWithInt:formatAffected] forKey:@"formatAffected"];
    if (errMsg) [info setObject:errMsg forKey:@"error"];
    [errMsg release];
    aqx_dbg("removeWorker posting finished");
    [self performSelectorOnMainThread:@selector(removeTaskFinished:)
                           withObject:info waitUntilDone:NO];
    [pool release];
}

- (void)removeTaskFinished:(NSDictionary *)info
{
    NSArray *removed = [info objectForKey:@"removed"];
    NSString *verb = [info objectForKey:@"verb"];
    NSString *err = [info objectForKey:@"error"];
    int formatAffected = [[info objectForKey:@"formatAffected"] intValue];
    NSEnumerator *e;
    NSString *name;
    aqx_dbg("removeTaskFinished begin");
    busyInstalling = NO;
    [progressSheet close];
    sheetActive = NO;
    aqx_dbg("removeTaskFinished closed sheet");
    [busyMessage release];
    busyMessage = nil;
    e = [removed objectEnumerator];
    while ((name = [e nextObject]))
        [inventory removeObjectForKey:name];
    aqx_dbg("removeTaskFinished saving inventory");
    [self saveInventory];
    aqx_dbg("removeTaskFinished saved inventory");
    if (target && [target respondsToSelector:@selector(packagePanelDidChangePackages:)])
        [target performSelector:@selector(packagePanelDidChangePackages:)
                     withObject:self];
    [table reloadData];
    [self updateButtons];
    aqx_dbg("removeTaskFinished updated ui");
    if (err) {
        NSString *m = [NSString stringWithFormat:@"Could not remove all files: %@", err];
        [self setPanelStatus:m];
        [self notifyMainStatus:m];
        [self presentSheetWithTitle:@"Package removal failed" message:m
                      defaultButton:@"OK" altButton:nil sheetAction:0];
    } else {
        NSString *m = [NSString stringWithFormat:@"%@ %d package%@ successfully: %@",
            verb ? verb : @"Removed", (int)[removed count],
            ([removed count] == 1 ? @"" : @"s"),
            [removed componentsJoinedByString:@", "]];
        if (formatAffected)
            m = [m stringByAppendingString:@" (format cache will rebuild on next compile)"];
        [self setPanelStatus:m];
        [self notifyMainStatus:m];
    }
    [self updateStatus];
    [self performSelector:@selector(processPendingMissing)
               withObject:nil afterDelay:0.15];
    [self notifyBusyChanged];
}

- (void)removeOrphansClicked:(id)sender
{
    NSArray *orphans;
    NSString *msg;
    (void)sender;
    if (loadingCatalog || busyInstalling || sheetActive) return;
    orphans = [self orphanNames];
    if ([orphans count] == 0) {
        [self presentSheetWithTitle:@"No orphans"
            message:@"There are no unused dependency packages to remove."
            defaultButton:@"OK" altButton:nil sheetAction:0];
        return;
    }
    msg = [NSString stringWithFormat:@"Remove %d unused dependency package%@?\n\n%@",
        (int)[orphans count], ([orphans count] == 1 ? @"" : @"s"),
        [orphans componentsJoinedByString:@", "]];
    [sheetNames release];
    sheetNames = [orphans copy];
    sheetAction = 3;
    sheetActive = YES;
    [progressSheet showConfirmationForWindow:[self hostWindow]
                                       title:@"Remove orphan packages?"
                                     message:msg
                               defaultButton:@"Remove"
                                   altButton:@"Cancel"];
}

/* --------------------- inline missing-file prompt ---------------------- */


- (void)resetForNewDocument
{
    [dismissedMissing removeAllObjects];
    [pendingMissingFile release];
    pendingMissingFile = nil;
}


- (NSWindow *)hostWindow
{
    if (target && [target respondsToSelector:@selector(window)])
        return (NSWindow *)[target performSelector:@selector(window)];
    return nil;
}

- (void)clearSheetState
{
    [sheetPlan release];
    [sheetNames release];
    [sheetExplicitName release];
    [sheetMissingFile release];
    sheetPlan = nil;
    sheetNames = nil;
    sheetExplicitName = nil;
    sheetMissingFile = nil;
    sheetAction = 0;
    sheetRootIndex = -1;
}

- (void)presentSheetWithTitle:(NSString *)title message:(NSString *)message
                defaultButton:(NSString *)defaultButton
                    altButton:(NSString *)altButton
                   sheetAction:(int)action
{
    NSWindow *w = [self hostWindow];
    sheetActive = YES;
    sheetAction = action;
    if (!w) {
        int ret = NSRunAlertPanel(title, @"%@", defaultButton,
                                  altButton ? altButton : nil, nil, message);
        sheetActive = NO;
        [self packageSheetDidEnd:nil returnCode:ret contextInfo:NULL];
        return;
    }
    NSBeginAlertSheet(title, defaultButton,
                      altButton ? altButton : nil, nil,
                      w, self,
                      @selector(packageSheetDidEnd:returnCode:contextInfo:),
                      NULL, NULL, @"%@", message ? message : @"");
}

- (void)packageSheetDidEnd:(NSWindow *)sheet returnCode:(int)returnCode
               contextInfo:(void *)contextInfo
{
    int action = sheetAction;
    NSArray *plan = [sheetPlan retain];
    NSArray *names = [sheetNames retain];
    NSString *explicitName = [sheetExplicitName retain];
    NSString *missing = [sheetMissingFile retain];
    (void)sheet;
    (void)contextInfo;
    (void)action;
    sheetActive = NO;
    [self clearSheetState];
    [plan release];
    [names release];
    [explicitName release];
    [missing release];
    [self processPendingMissing];
}

- (void)progressSheetDidConfirm:(AQXProgressSheet *)sheet
{
    int action = sheetAction;
    NSArray *plan = [sheetPlan retain];
    NSArray *names = [sheetNames retain];
    NSString *explicitName = [sheetExplicitName retain];
    NSString *missing = [sheetMissingFile retain];
    int rootIndex = sheetRootIndex;
    (void)sheet;
    [self clearSheetState];
    if (action == 1 && plan) {
        [self startInstallPlan:plan rootIndex:rootIndex
                  explicitName:explicitName missingFile:missing];
    } else if ((action == 2 || action == 3) && names) {
        [self removePackageNames:names verb:@"Removed"];
    }
    [plan release];
    [names release];
    [explicitName release];
    [missing release];
}

- (void)progressSheetDidCancel:(AQXProgressSheet *)sheet
{
    int action = sheetAction;
    NSString *missing = [sheetMissingFile retain];
    (void)sheet;
    if (action == 1) {
        if (missing && [missing length]) {
            [dismissedMissing addObject:missing];
            [pendingMissingFile release];
            pendingMissingFile = nil;
        }
        [self setPanelStatus:@"Install cancelled"];
    }
    [missing release];
    [self clearSheetState];
    sheetActive = NO;
}

- (void)handleMissingStyleFile:(NSString *)fileName
{
    if (!fileName || ![fileName length]) return;
    if ([dismissedMissing containsObject:fileName]) return;
    if (pendingMissingFile && [pendingMissingFile isEqualToString:fileName])
        return;
    [pendingMissingFile release];
    pendingMissingFile = [fileName copy];
    if (loadingCatalog || busyInstalling) return;
    if (!catalog) {
        [self setPanelStatus:[NSString stringWithFormat:
            @"Fetching package catalog for %@...", fileName]];
        [self startCatalogLoadForce:NO];
        return;
    }
    [self processPendingMissing];
}

- (void)processPendingMissing
{
    int idx;
    const aqx_pkg_entry *entry;
    NSString *pkgName;
    if (!pendingMissingFile || ![pendingMissingFile length]) return;
    if (loadingCatalog || busyInstalling || sheetActive) return;
    if (!catalog) {
        [self startCatalogLoadForce:NO];
        return;
    }
    idx = aqx_tlpdb_find_file((const aqx_tlpdb *)catalog,
                              [pendingMissingFile UTF8String]);
    if (idx < 0) {
        [self setPanelStatus:[NSString stringWithFormat:
            @"No TeX Live package provides %@", pendingMissingFile]];
        [pendingMissingFile release];
        pendingMissingFile = nil;
        return;
    }
    entry = aqx_tlpdb_get((const aqx_tlpdb *)catalog, idx);
    if (!entry) return;
    pkgName = aqx_nsstring(entry->name);
    if ([self isInstalledName:pkgName]) {
        [self setPanelStatus:[NSString stringWithFormat:
            @"%@ is installed, but %@ is still not found",
            pkgName, pendingMissingFile]];
        [pendingMissingFile release];
        pendingMissingFile = nil;
        return;
    }
    [self promptAndInstallForIndex:idx missingFile:pendingMissingFile];
}

- (void)promptAndInstallForIndex:(int)idx missingFile:(NSString *)missing
{
    const aqx_pkg_entry *entry = aqx_tlpdb_get((const aqx_tlpdb *)catalog, idx);
    NSString *pkgName;
    NSString *planMsg;
    NSString *msg;
    NSArray *plan;
    if (!entry || sheetActive) return;
    pkgName = aqx_nsstring(entry->name);
    plan = [self planForRootIndex:idx];
    if ([plan count] == 0) return;
    planMsg = [self planMessageForPlan:plan rootIndex:idx];
    msg = [NSString stringWithFormat:
        @"Missing file: %@\n\n%@\nInstall this package now and recompile?",
        missing, planMsg];
    [sheetPlan release];
    [sheetExplicitName release];
    [sheetMissingFile release];
    sheetPlan = [plan copy];
    sheetExplicitName = [pkgName copy];
    sheetMissingFile = [missing copy];
    sheetRootIndex = idx;
    sheetAction = 1;
    sheetActive = YES;
    [progressSheet showConfirmationForWindow:[self hostWindow]
                                       title:@"Install missing TeX package?"
                                     message:msg
                               defaultButton:@"Install"
                                   altButton:@"Cancel"];
}

@end
