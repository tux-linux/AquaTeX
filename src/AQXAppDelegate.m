/*
 * AQXAppDelegate.m -- application lifecycle, menus and configuration.
 */
#import "AQXAppDelegate.h"
#import "AQXMainWindowController.h"
#import "AQXCompat.h"
#include "aqx_compile.h"
#include <stdlib.h>

@interface AQXAppDelegate (Private)
- (void)buildMenuForController:(AQXMainWindowController *)c;
- (NSString *)findEnginePath;
- (NSString *)findTexmfRoot;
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
    [controller release];
    [initialPath release];
    [super dealloc];
}

- (NSString *)findEnginePath
{
    NSString *p;
    const char *env = getenv("AQX_ENGINE");
    NSFileManager *fm = [NSFileManager defaultManager];
    if (env && *env) {
        p = [[NSString stringWithUTF8String:env] stringByExpandingTildeInPath];
        if ([fm fileExistsAtPath:p]) return p;
    }
    p = [@"~/Development/aqx/builds/texpresso-xetex-2026-12-19"
            stringByExpandingTildeInPath];
    if ([fm fileExistsAtPath:p]) return p;
    p = [[NSBundle mainBundle] pathForResource:@"texpresso-xetex" ofType:nil];
    if (p && [fm fileExistsAtPath:p]) return p;
    p = @"/usr/local/bin/texpresso-xetex";
    if ([fm fileExistsAtPath:p]) return p;
    return @"texpresso-xetex";
}

- (NSString *)findTexmfRoot
{
    const char *env = getenv("AQX_TEXMF");
    if (!env || !*env) env = getenv("AQ_TEXMF");
    if (env && *env)
        return [[NSString stringWithUTF8String:env] stringByExpandingTildeInPath];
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
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];
    NSMenuItem *fileItem, *editItem, *viewItem, *buildItem;
    NSMenu *fileMenu, *editMenu, *viewMenu, *buildMenu;
    unsigned int cmd = NSCommandKeyMask;
    unsigned int cmdShift = NSCommandKeyMask | NSShiftKeyMask;

    /* On 10.1 AppKit supplies the bold application menu (with Quit/About)
       automatically.  Adding our own application item duplicates it, so the
       first explicit menu is File. */

    /* File menu */
    fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    addItem(fileMenu, @"New", @selector(newDocument:), @"n", c, cmd);
    addItem(fileMenu, @"Open...", @selector(openDocument:), @"o", c, cmd);
    addItem(fileMenu, @"Save", @selector(saveDocument:), @"s", c, cmd);
    addItem(fileMenu, @"Save As...", @selector(saveDocumentAs:), @"S", c, cmdShift);
    [fileMenu addItem:[NSMenuItem separatorItem]];
    addItem(fileMenu, @"Close Window", @selector(performClose:), @"w", nil, cmd);
    fileItem = [[NSMenuItem alloc] initWithTitle:@"File" action:NULL
                                  keyEquivalent:@""];
    [mainMenu addItem:fileItem];
    [mainMenu setSubmenu:fileMenu forItem:fileItem];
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
    [mainMenu setSubmenu:editMenu forItem:editItem];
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
    viewItem = [[NSMenuItem alloc] initWithTitle:@"View" action:NULL
                                  keyEquivalent:@""];
    [mainMenu addItem:viewItem];
    [mainMenu setSubmenu:viewMenu forItem:viewItem];
    [viewItem release];
    [viewMenu release];

    /* Build menu */
    buildMenu = [[NSMenu alloc] initWithTitle:@"Build"];
    addItem(buildMenu, @"Compile Preview", @selector(compileDocument:), @"b", c, cmd);
    [buildMenu addItem:[NSMenuItem separatorItem]];
    addItem(buildMenu, @"Format Document", @selector(formatDocument:),
            @"f", c, (NSShiftKeyMask | NSAlternateKeyMask));
    [buildMenu addItem:[NSMenuItem separatorItem]];
    addItem(buildMenu, @"Show Errors", @selector(showErrors:), @"e", c,
            (NSCommandKeyMask | NSShiftKeyMask));
    addItem(buildMenu, @"Next Error", @selector(nextError:), @".", c, cmd);
    addItem(buildMenu, @"Previous Error", @selector(previousError:), @",", c, cmd);
    buildItem = [[NSMenuItem alloc] initWithTitle:@"Build" action:NULL
                                   keyEquivalent:@""];
    [mainMenu addItem:buildItem];
    [mainMenu setSubmenu:buildMenu forItem:buildItem];
    [buildItem release];
    [buildMenu release];

    [NSApp setMainMenu:mainMenu];
    [mainMenu release];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    NSString *engine, *texmf;
    (void)notification;
    AQXPrepareMainThreadDispatcher();
    engine = [self findEnginePath];
    texmf = [self findTexmfRoot];
    controller = [[AQXMainWindowController alloc] initWithEnginePath:engine
                                                           texmfRoot:texmf];
    [self buildMenuForController:controller];
    [controller showWindow];
    if (initialPath && [initialPath length]) {
        [controller openPath:initialPath];
    } else {
        [controller newDocument:nil];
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
    if (controller) {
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
