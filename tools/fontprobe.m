/*
 * fontprobe.m -- print the fonts AppKit actually uses for buttons on this
 * host, so custom sheet buttons can match the native save-panel buttons.
 *
 * Compile on the guest:
 *   cc -o fontprobe tools/fontprobe.m -framework Cocoa
 *
 * Usage:
 *   ./fontprobe
 *
 * Dumps: system/control font sizes, the font of a freshly created NSButton,
 * the font of an NSButton configured like AQXProgressSheet's sheet buttons,
 * and the fonts/frames of the buttons inside a live NSSavePanel (the same
 * panel that renders Don't Save/Save/Cancel).
 */
#import <Cocoa/Cocoa.h>

static void dump(NSString *tag, NSFont *f)
{
    if (!f) {
        printf("%s: (nil)\n", [tag UTF8String]);
        return;
    }
    printf("%s: %s %.1fpt\n", [tag UTF8String],
           [[f fontName] UTF8String], [f pointSize]);
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSButton *plain, *sheetOk, *sheetCancel;
    NSSavePanel *sp;
    NSArray *subs;
    NSEnumerator *e;
    id v;
    (void)argc; (void)argv;

    printf("systemFontSize=%.1f smallSystemFontSize=%.1f labelFontSize=%.1f\n",
           (double)[NSFont systemFontSize],
           (double)[NSFont smallSystemFontSize],
           (double)[NSFont labelFontSize]);

    plain = [[[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 86, 24)] autorelease];
    dump(@"fresh NSButton font", [plain font]);
    dump(@"systemFontOfSize:0", [NSFont systemFontOfSize:0]);

    /* Same construction as AQXProgressSheet (after removing explicit fonts). */
    sheetOk = [[[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 86, 24)] autorelease];
    [sheetOk setBezelStyle:NSRoundedBezelStyle];
    [sheetOk setButtonType:NSMomentaryPushInButton];
    dump(@"sheet-style ok button font", [sheetOk font]);

    sheetCancel = [[[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 86, 24)] autorelease];
    [sheetCancel setBezelStyle:NSRoundedBezelStyle];
    [sheetCancel setButtonType:NSMomentaryPushInButton];
    [sheetCancel setFont:[NSFont systemFontOfSize:12.0f]];
    dump(@"old sheet button font (explicit 12)", [sheetCancel font]);

    sp = [NSSavePanel savePanel];
    printf("save panel content view: %s\n",
           [[[sp contentView] className] UTF8String]);
    subs = [[sp contentView] subviews];
    e = [subs objectEnumerator];
    while ((v = [e nextObject])) {
        NSRect r;
        r = [v frame];
        if ([v isKindOfClass:[NSButton class]]) {
            printf("savepanel button '%s': font=%s %.1fpt frame=%.0fx%.0f\n",
                   [[v title] UTF8String], [[[v font] fontName] UTF8String],
                   [[v font] pointSize], (double)r.size.width,
                   (double)r.size.height);
        } else if ([v isKindOfClass:[NSTextField class]]) {
            NSString *ph = @"-";
            if ([[v cell] respondsToSelector:@selector(placeholderString)])
                ph = [(id)[v cell] placeholderString];
            if (!ph) ph = @"-";
            printf("savepanel textfield '%s': font=%s %.1fpt frame=%.0fx%.0f\n",
                   [ph UTF8String],
                   [[[v font] fontName] UTF8String],
                   [[v font] pointSize], (double)r.size.width,
                   (double)r.size.height);
        }
    }
    dump(@"NSTextField default font", [[[NSTextField alloc]
        initWithFrame:NSMakeRect(0, 0, 100, 22)] font]);

    [pool release];
    return 0;
}
