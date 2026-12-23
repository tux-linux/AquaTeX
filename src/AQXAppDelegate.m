/*
 * AQXAppDelegate.m -- application lifecycle, menus and configuration.
 */
#import "AQXAppDelegate.h"
#import "AQXMainWindowController.h"
#import "AQXCompat.h"
#include "aqx_compile.h"
#import "AQTConfig.h"
#include <stdlib.h>

@interface AQXAppDelegate (Private)
- (void)buildMenuForController:(AQXMainWindowController *)c;
- (void)rebuildRecentMenu;
- (void)recentFilesChanged:(NSNotification *)notification;
- (NSString *)findEnginePath;
- (NSString *)findTexmfRoot;
- (void)quitSheetDidDismiss:(NSWindow *)sheet returnCode:(int)returnCode
                contextInfo:(void *)contextInfo;
@end

@implementation AQXAppDelegate

- (void)setInitialPath:(NSString *)path
{
    if (initialPath != path) {
        [initialPath release];
        initialPath = [path copy];
    }
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [controller release];
    [initialPath release];
    [recentMenu release];
    [super dealloc];
}

- (void)rebuildRecentMenu
{
    NSArray *files;
    int i, n;
    if (!recentMenu) return;
    while ([recentMenu numberOfItems] > 0)
        [recentMenu removeItemAtIndex:0];
    files = controller ? [controller recentFiles] : [NSArray array];
    n = (int)[files count];
    if (n == 0) {
        NSMenuItem *it = [[NSMenuItem alloc]
            initWithTitle:@"No Recent Documents" action:NULL
                                           keyEquivalent:@""];
        [it setEnabled:NO];
        [recentMenu addItem:it];
        [it release];
        return;
    }
    for (i = 0; i < n; i++) {
        NSString *path = [files objectAtIndex:i];
        NSMenuItem *it = [[NSMenuItem alloc]
            initWithTitle:path action:@selector(openRecentDocument:)
                                           keyEquivalent:@""];
        [it setTarget:controller];
        [it setTag:i];
        [it setEnabled:YES];
        [recentMenu addItem:it];
        [it release];
    }
    [recentMenu addItem:[NSMenuItem separatorItem]];
    {
        NSMenuItem *it = [[NSMenuItem alloc]
            initWithTitle:@"Clear Menu" action:@selector(clearRecentDocuments:)
                                           keyEquivalent:@""];
        [it setTarget:controller];
        [it setEnabled:YES];
        [recentMenu addItem:it];
        [it release];
    }
}

- (void)recentFilesChanged:(NSNotification *)notification
{
    (void)notification;
    [self rebuildRecentMenu];
}

- (NSString *)findEnginePath
{
    NSString *p;
    const char *env = getenv("AQX_ENGINE");
    NSFileManager *fm = [NSFileManager defaultManager];
    NSBundle *bundle = [NSBundle mainBundle];
    if (env && *env) {
        p = [[NSString stringWithUTF8String:env] stringByExpandingTildeInPath];
        if ([fm fileExistsAtPath:p]) return p;
    }
    p = [[bundle resourcePath] stringByAppendingPathComponent:@"texpresso-xetex"];
    if (p && [fm fileExistsAtPath:p]) return p;
    p = [bundle pathForResource:@"texpresso-xetex" ofType:nil];
    if (p && [fm fileExistsAtPath:p]) return p;
    p = [@"~/Development/aqx/builds/texpresso-xetex-2026-12-19"
            stringByExpandingTildeInPath];
    if ([fm fileExistsAtPath:p]) return p;
    p = @"/usr/local/bin/texpresso-xetex";
    if ([fm fileExistsAtPath:p]) return p;
    return @"texpresso-xetex";
}

- (NSString *)findTexmfRoot
{
    const char *env = getenv("AQX_TEXMF");
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundled;
    if (!env || !*env) env = getenv("AQ_TEXMF");
    if (env && *env)
        return [[NSString stringWithUTF8String:env] stringByExpandingTildeInPath];
    bundled = [[[NSBundle mainBundle] resourcePath]
                  stringByAppendingPathComponent:@"texmf"];
    if (bundled && [fm fileExistsAtPath:bundled]) return bundled;
    return [@"~/Development/aqx/texmf" stringByExpandingTildeInPath];
}

static void addItem(NSMenu *menu, NSString *title, SEL action,
                    NSString *key, id target, unsigned int mods)
{
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title
                                                  action:action
                                           keyEquivalent:key];
    if (target) [item setTarget:target];
    if (mods) [item setKeyEquivalentModifierMask:mods];
    [menu addItem:item];
    [item release];
}

- (void)buildMenuForController:(AQXMainWindowController *)c
{
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"AquaTeX"];
    NSMenu *appMenu;
#ifndef AQX_PUMA
    [mainMenu setValue:@"NSMainMenu" forKey:@"name"];
#endif
    NSMenuItem *appItem, *fileItem, *editItem, *viewItem, *buildItem;
    NSMenu *fileMenu, *editMenu, *viewMenu, *buildMenu;
    unsigned int cmd = NSCommandKeyMask;
    unsigned int cmdShift = NSCommandKeyMask | NSShiftKeyMask;

    /* On 10.1 the main menu title and an empty first submenu/item are how
       AquaTerm/Aqua apps get the native compact bold app-menu title; Tiger
       uses its private NSMainMenu/NSAppleMenu names. */
    appMenu = [[NSMenu alloc] initWithTitle:@""];
#ifndef AQX_PUMA
    [appMenu setValue:@"NSAppleMenu" forKey:@"name"];
#endif
    addItem(appMenu, @"About AquaTeX",
            @selector(orderFrontStandardAboutPanel:), @"", nil, 0);
    [appMenu addItem:[NSMenuItem separatorItem]];
    addItem(appMenu, [NSString stringWithFormat:@"Preferences%C", (unichar)0x2026],
            @selector(showPreferences:), @",", c, cmd);
    [appMenu addItem:[NSMenuItem separatorItem]];
    addItem(appMenu, @"Quit AquaTeX", @selector(terminate:), @"q", nil, cmd);
    appItem = [[NSMenuItem alloc] initWithTitle:@"" action:NULL
                                 keyEquivalent:@""];
    [mainMenu addItem:appItem];
    [appItem setSubmenu:appMenu];
#ifdef AQX_PUMA
    [NSApp setAppleMenu:appMenu];
#endif
    [appItem release];
    [appMenu release];

    /* File menu */
    fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    addItem(fileMenu, @"New", @selector(newDocument:), @"n", c, cmd);
    addItem(fileMenu, @"Open...", @selector(openDocument:), @"o", c, cmd);
    recentMenu = [[NSMenu alloc] initWithTitle:@"Open Recent"];
    [recentMenu setAutoenablesItems:NO];
    {
        NSMenuItem *ri = [[NSMenuItem alloc] initWithTitle:@"Open Recent"
                                                    action:NULL
                                             keyEquivalent:@""];
        [fileMenu addItem:ri];
        [ri setSubmenu:recentMenu];
        [ri release];
    }
    [fileMenu addItem:[NSMenuItem separatorItem]];
    addItem(fileMenu, @"Save", @selector(saveDocument:), @"s", c, cmd);
    addItem(fileMenu, @"Save As...", @selector(saveDocumentAs:), @"S", c, cmdShift);
    [fileMenu addItem:[NSMenuItem separatorItem]];
    addItem(fileMenu, @"Close Window", @selector(performClose:), @"w", nil, cmd);
    fileItem = [[NSMenuItem alloc] initWithTitle:@"File" action:NULL
                                  keyEquivalent:@""];
    [mainMenu addItem:fileItem];
    [fileItem setSubmenu:fileMenu];
    [fileItem release];
    [fileMenu release];

    /* Edit menu */
    editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    addItem(editMenu, @"Undo", @selector(undo:), @"z", nil, cmd);
    addItem(editMenu, @"Redo", @selector(redo:), @"Z", nil, cmdShift);
    [editMenu addItem:[NSMenuItem separatorItem]];
    addItem(editMenu, @"Cut", @selector(cut:), @"x", nil, cmd);
    addItem(editMenu, @"Copy", @selector(copy:), @"c", nil, cmd);
    addItem(editMenu, @"Paste", @selector(paste:), @"v", nil, cmd);
    addItem(editMenu, @"Select All", @selector(selectAll:), @"a", nil, cmd);
    editItem = [[NSMenuItem alloc] initWithTitle:@"Edit" action:NULL
                                  keyEquivalent:@""];
    [mainMenu addItem:editItem];
    [editItem setSubmenu:editMenu];
    [editItem release];
    [editMenu release];

    /* View menu */
    viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    addItem(viewMenu, @"Previous Page", @selector(previousPage:), @"[", c, cmd);
    addItem(viewMenu, @"Next Page", @selector(nextPage:), @"]", c, cmd);
    [viewMenu addItem:[NSMenuItem separatorItem]];
    addItem(viewMenu, @"Zoom In", @selector(zoomIn:), @"=", c, cmd);
    addItem(viewMenu, @"Zoom Out", @selector(zoomOut:), @"-", c, cmd);
    addItem(viewMenu, @"Zoom to Fit", @selector(zoomToFit:), @"0", c, cmd);
    addItem(viewMenu, @"Crop to Content", @selector(toggleCropToContent:), @"c",
            c, cmdShift);
    addItem(viewMenu, @"Fit Cropped Page to Width",
            @selector(toggleCropFitWidth:), @"w", c, cmdShift);
    addItem(viewMenu, @"Enable SyncTeX", @selector(toggleSyncTeX:), @"y",
            c, cmd);

    viewItem = [[NSMenuItem alloc] initWithTitle:@"View" action:NULL
                                  keyEquivalent:@""];
    [mainMenu addItem:viewItem];
    [viewItem setSubmenu:viewMenu];
    [viewItem release];
    [viewMenu release];

    /* Build menu */
    buildMenu = [[NSMenu alloc] initWithTitle:@"Build"];
    addItem(buildMenu, @"Recompile", @selector(compileDocument:), @"r", c, cmd);
    addItem(buildMenu, @"Compile Preview", @selector(compileDocument:), @"b", c, cmd);
    addItem(buildMenu, @"Live Preview", @selector(toggleLivePreview:), @"p", c,
            (NSCommandKeyMask | NSShiftKeyMask));
    [buildMenu addItem:[NSMenuItem separatorItem]];
    addItem(buildMenu, @"Format Document", @selector(formatDocument:),
            @"f", c, (NSShiftKeyMask | NSAlternateKeyMask));
    [buildMenu addItem:[NSMenuItem separatorItem]];
    addItem(buildMenu, @"Show Errors", @selector(showErrors:), @"e", c,
            (NSCommandKeyMask | NSShiftKeyMask));
    addItem(buildMenu, @"Show Build Log", @selector(showBuildLog:), @"l", c, cmd);
    addItem(buildMenu, @"Show Packages", @selector(showPackages:), @"k", c, cmdShift);
    addItem(buildMenu, @"Next Error", @selector(nextError:), @".", c, cmd);
    addItem(buildMenu, @"Previous Error", @selector(previousError:), @",", c, cmd);
    buildItem = [[NSMenuItem alloc] initWithTitle:@"Build" action:NULL
                                   keyEquivalent:@""];
    [mainMenu addItem:buildItem];
    [buildItem setSubmenu:buildMenu];
    [buildItem release];
    [buildMenu release];

    [NSApp setMainMenu:mainMenu];
    [mainMenu release];
    [self rebuildRecentMenu];
}

- (void)configureEmbeddedTerminal
{
    NSArray *paths;
    NSString *base;
    NSDictionary *defaults;
    AQTSetDefaultsPrefix(@"AQXTerminal");
#ifdef AQX_PUMA
    paths = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory,
                                                 NSUserDomainMask, YES);
    if ([paths count] > 0)
        base = [[paths objectAtIndex:0]
            stringByAppendingPathComponent:@"Application Support/AquaTeX/Terminal"];
    else
        base = [@"~/Library/Application Support/AquaTeX/Terminal"
            stringByExpandingTildeInPath];
#else
    paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                 NSUserDomainMask, YES);
    if ([paths count] > 0)
        base = [[paths objectAtIndex:0]
            stringByAppendingPathComponent:@"AquaTeX/Terminal"];
    else
        base = [@"~/Library/Application Support/AquaTeX/Terminal"
            stringByExpandingTildeInPath];
#endif
    AQTSetConfigBaseDirectory(base);
    defaults = [NSDictionary dictionaryWithObjectsAndKeys:
        @"Light", @"AQXTerminalThemeName",
        @"Monaco", @"AQXTerminalFontName",
        [NSNumber numberWithFloat:11.0f], @"AQXTerminalFontSize",
        @"Regular", @"AQXTerminalFontWeight",
        [NSNumber numberWithFloat:0.0f], @"AQXTerminalLineSpacing",
        [NSNumber numberWithFloat:0.0f], @"AQXTerminalLetterSpacing",
        [NSNumber numberWithBool:NO], @"AQXTerminalOptionAsMeta",
        [NSNumber numberWithBool:YES], @"AQXTerminalAllowOSC52",
        [NSNumber numberWithInt:5000], @"AQXTerminalScrollback",
        @"", @"AQXTerminalShellPath",
        nil];
    [[NSUserDefaults standardUserDefaults] registerDefaults:defaults];
}

- (void)applicationWillFinishLaunching:(NSNotification *)notification
{
    NSString *engine, *texmf;
    (void)notification;
    [self configureEmbeddedTerminal];
#ifdef AQX_PUMA
    AQXPrepareMainThreadDispatcher();
#endif
    engine = [self findEnginePath];
    texmf = [self findTexmfRoot];
    controller = [[AQXMainWindowController alloc] initWithEnginePath:engine
                                                           texmfRoot:texmf];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(recentFilesChanged:)
               name:@"AQXRecentFilesChangedNotification"
             object:controller];
    [self buildMenuForController:controller];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    (void)notification;
    launched = YES;
    [controller showWindow];
    if (initialPath && [initialPath length]) {
        [controller openPath:initialPath];
    } else {
        [controller newDocument:nil];
    }
}



- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
    NSWindow *w;
    (void)sender;
    if (!controller || ![controller isDirty]) return NSTerminateNow;
    if (quitSheetActive) return NSTerminateLater;
    w = [controller window];
    if (!w) return NSTerminateNow;
    quitSheetActive = YES;
    NSBeginAlertSheet(@"Save changes before quitting?",
                      @"Save", @"Cancel", @"Don't Save",
                      w, self,
                      @selector(quitSheetDidDismiss:returnCode:contextInfo:),
                      NULL, NULL,
                      @"The document has unsaved changes. Do you want to save them before quitting?");
    return NSTerminateLater;
}

- (void)quitSheetDidDismiss:(NSWindow *)sheet returnCode:(int)returnCode
                contextInfo:(void *)contextInfo
{
    (void)sheet;
    (void)contextInfo;
    if (!quitSheetActive) return;
    quitSheetActive = NO;
    if (returnCode == NSAlertDefaultReturn) {
        [controller saveDocument:nil];
        [NSApp replyToApplicationShouldTerminate:![controller isDirty]];
    } else if (returnCode == NSAlertOtherReturn) {
        [NSApp replyToApplicationShouldTerminate:YES];
    } else {
        [NSApp replyToApplicationShouldTerminate:NO];
    }
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
    (void)notification;
    [controller shutdown];
    aqx_compile_shutdown();
}

- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename
{
    (void)sender;
    if (!filename) return NO;
    if (controller && launched) {
        [controller openPath:filename];
    } else {
        [self setInitialPath:filename];
    }
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    (void)sender;
    return YES;
}

@end
