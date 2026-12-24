/*
 * AQXCompletionController.m -- context-aware LaTeX completion popup with
 * static command/environment/package tables and a background project index.
 */
#import "AQXCompletionController.h"
#import "AQXEditorTextView.h"
#import "AQXCompat.h"
#import "AQXDebug.h"
#include <string.h>

enum {
    CTX_NONE = 0,
    CTX_COMMAND,
    CTX_ENV,
    CTX_LABEL,
    CTX_CITE,
    CTX_PACKAGE,
    CTX_IMAGE
};

typedef struct {
    const char *name;
    const char *insert; /* NULL -> \name, supports \001/\002 markers */
    const char *detail;
} db_entry;

static const db_entry kCommands[] = {
    {"documentclass", "\\documentclass{\001}", "Document class"},
    {"usepackage", "\\usepackage{\001}", "Load a package"},
    {"begin", "\\begin{\001}", "Begin environment"},
    {"end", "\\end{\001}", "End environment"},
    {"title", "\\title{\001}", "Document title"},
    {"author", "\\author{\001}", "Document author"},
    {"date", "\\date{\001}", "Document date"},
    {"maketitle", NULL, "Typeset title"},
    {"tableofcontents", NULL, "Table of contents"},
    {"part", "\\part{\001}", "Part heading"},
    {"chapter", "\\chapter{\001}", "Chapter heading"},
    {"section", "\\section{\001}", "Section heading"},
    {"subsection", "\\subsection{\001}", "Subsection heading"},
    {"subsubsection", "\\subsubsection{\001}", "Subsubsection heading"},
    {"paragraph", "\\paragraph{\001}", "Paragraph heading"},
    {"label", "\\label{\001}", "Define a label"},
    {"ref", "\\ref{\001}", "Reference a label"},
    {"eqref", "\\eqref{\001}", "Equation reference"},
    {"pageref", "\\pageref{\001}", "Page reference"},
    {"autoref", "\\autoref{\001}", "Automatic reference"},
    {"cite", "\\cite{\001}", "Citation"},
    {"citep", "\\citep{\001}", "Parenthetical citation"},
    {"citet", "\\citet{\001}", "Textual citation"},
    {"citeauthor", "\\citeauthor{\001}", "Citation author"},
    {"bibliography", "\\bibliography{\001}", "Bibliography database"},
    {"bibliographystyle", "\\bibliographystyle{\001}", "Bibliography style"},
    {"footnote", "\\footnote{\001}", "Footnote"},
    {"emph", "\\emph{\001}", "Emphasis"},
    {"textbf", "\\textbf{\001}", "Bold text"},
    {"textit", "\\textit{\001}", "Italic text"},
    {"texttt", "\\texttt{\001}", "Monospaced text"},
    {"textrm", "\\textrm{\001}", "Roman family text"},
    {"textsf", "\\textsf{\001}", "Sans-serif text"},
    {"textsc", "\\textsc{\001}", "Small caps text"},
    {"textup", "\\textup{\001}", "Upright text"},
    {"textsl", "\\textsl{\001}", "Slanted text"},
    {"underline", "\\underline{\001}", "Underline text"},
    {"mbox", "\\mbox{\001}", "Horizontal box"},
    {"fbox", "\\fbox{\001}", "Framed box"},
    {"textcolor", "\\textcolor{\001}{\002}", "Colored text"},
    {"color", "\\color{\001}", "Text color"},
    {"href", "\\href{\001}{\002}", "Hyperlink"},
    {"url", "\\url{\001}", "URL"},
    {"hyperref", "\\hyperref[\001]{\002}", "Internal link"},
    {"includegraphics", "\\includegraphics{\001}", "Include an image"},
    {"caption", "\\caption{\001}", "Figure/table caption"},
    {"centering", NULL, "Center contents"},
    {"newline", NULL, "Line break"},
    {"linebreak", NULL, "Line break"},
    {"newpage", NULL, "Start a new page"},
    {"cleardoublepage", NULL, "Start a new right page"},
    {"pagebreak", NULL, "Page break"},
    {"noindent", NULL, "No paragraph indent"},
    {"vspace", "\\vspace{\001}", "Vertical space"},
    {"hspace", "\\hspace{\001}", "Horizontal space"},
    {"vfill", NULL, "Vertical fill"},
    {"hfill", NULL, "Horizontal fill"},
    {"quad", NULL, "1em space"},
    {"qquad", NULL, "2em space"},
    {"par", NULL, "Paragraph break"},
    {"item", "\\item \001", "List item"},
    {"input", "\\input{\001}", "Input a file"},
    {"include", "\\include{\001}", "Include a file"},
    {"verb", "\\verb|\001|", "Inline verbatim"},
    {"lstinline", "\\lstinline|\001|", "Inline code"},
    {"frac", "\\frac{\001}{\002}", "Fraction"},
    {"dfrac", "\\dfrac{\001}{\002}", "Display fraction"},
    {"tfrac", "\\tfrac{\001}{\002}", "Text fraction"},
    {"sqrt", "\\sqrt{\001}", "Square root"},
    {"sum", "\\sum_{\001}^{\002}", "Summation"},
    {"prod", "\\prod_{\001}^{\002}", "Product"},
    {"int", "\\int_{\001}^{\002}", "Integral"},
    {"iint", "\\iint_{\001}^{\002}", "Double integral"},
    {"oint", "\\oint_{\001}^{\002}", "Contour integral"},
    {"lim", "\\lim_{\001}", "Limit"},
    {"sup", "\\sup_{\001}", "Supremum"},
    {"inf", "\\inf_{\001}", "Infimum"},
    {"max", "\\max_{\001}", "Maximum"},
    {"min", "\\min_{\001}", "Minimum"},
    {"log", NULL, "Logarithm"},
    {"ln", NULL, "Natural logarithm"},
    {"exp", NULL, "Exponential"},
    {"sin", NULL, "Sine"},
    {"cos", NULL, "Cosine"},
    {"tan", NULL, "Tangent"},
    {"cot", NULL, "Cotangent"},
    {"sec", NULL, "Secant"},
    {"csc", NULL, "Cosecant"},
    {"arcsin", NULL, "Arcsine"},
    {"arccos", NULL, "Arccosine"},
    {"arctan", NULL, "Arctangent"},
    {"sinh", NULL, "Hyperbolic sine"},
    {"cosh", NULL, "Hyperbolic cosine"},
    {"tanh", NULL, "Hyperbolic tangent"},
    {"alpha", NULL, "Greek alpha"},
    {"beta", NULL, "Greek beta"},
    {"gamma", NULL, "Greek gamma"},
    {"delta", NULL, "Greek delta"},
    {"epsilon", NULL, "Greek epsilon"},
    {"varepsilon", NULL, "Greek varepsilon"},
    {"zeta", NULL, "Greek zeta"},
    {"eta", NULL, "Greek eta"},
    {"theta", NULL, "Greek theta"},
    {"vartheta", NULL, "Greek vartheta"},
    {"iota", NULL, "Greek iota"},
    {"kappa", NULL, "Greek kappa"},
    {"lambda", NULL, "Greek lambda"},
    {"mu", NULL, "Greek mu"},
    {"nu", NULL, "Greek nu"},
    {"xi", NULL, "Greek xi"},
    {"pi", NULL, "Greek pi"},
    {"rho", NULL, "Greek rho"},
    {"sigma", NULL, "Greek sigma"},
    {"tau", NULL, "Greek tau"},
    {"upsilon", NULL, "Greek upsilon"},
    {"phi", NULL, "Greek phi"},
    {"varphi", NULL, "Greek varphi"},
    {"chi", NULL, "Greek chi"},
    {"psi", NULL, "Greek psi"},
    {"omega", NULL, "Greek omega"},
    {"Gamma", NULL, "Greek Gamma"},
    {"Delta", NULL, "Greek Delta"},
    {"Theta", NULL, "Greek Theta"},
    {"Lambda", NULL, "Greek Lambda"},
    {"Xi", NULL, "Greek Xi"},
    {"Pi", NULL, "Greek Pi"},
    {"Sigma", NULL, "Greek Sigma"},
    {"Phi", NULL, "Greek Phi"},
    {"Psi", NULL, "Greek Psi"},
    {"Omega", NULL, "Greek Omega"},
    {"in", NULL, "Set membership"},
    {"notin", NULL, "Not in"},
    {"subset", NULL, "Subset"},
    {"subseteq", NULL, "Subset or equal"},
    {"supset", NULL, "Superset"},
    {"supseteq", NULL, "Superset or equal"},
    {"cup", NULL, "Union"},
    {"cap", NULL, "Intersection"},
    {"emptyset", NULL, "Empty set"},
    {"varnothing", NULL, "Empty set"},
    {"forall", NULL, "For all"},
    {"exists", NULL, "Exists"},
    {"nexists", NULL, "Does not exist"},
    {"land", NULL, "Logical and"},
    {"lor", NULL, "Logical or"},
    {"neg", NULL, "Negation"},
    {"implies", NULL, "Implies"},
    {"iff", NULL, "If and only if"},
    {"to", NULL, "Right arrow"},
    {"rightarrow", NULL, "Right arrow"},
    {"leftarrow", NULL, "Left arrow"},
    {"leftrightarrow", NULL, "Left right arrow"},
    {"Rightarrow", NULL, "Double right arrow"},
    {"Leftarrow", NULL, "Double left arrow"},
    {"Leftrightarrow", NULL, "Double left right arrow"},
    {"mapsto", NULL, "Maps to"},
    {"approx", NULL, "Approximately equal"},
    {"sim", NULL, "Similar"},
    {"simeq", NULL, "Similar or equal"},
    {"equiv", NULL, "Equivalent"},
    {"neq", NULL, "Not equal"},
    {"ne", NULL, "Not equal"},
    {"leq", NULL, "Less or equal"},
    {"le", NULL, "Less or equal"},
    {"geq", NULL, "Greater or equal"},
    {"ge", NULL, "Greater or equal"},
    {"ll", NULL, "Much less"},
    {"gg", NULL, "Much greater"},
    {"propto", NULL, "Proportional to"},
    {"infty", NULL, "Infinity"},
    {"partial", NULL, "Partial derivative"},
    {"nabla", NULL, "Nabla"},
    {"times", NULL, "Multiplication"},
    {"div", NULL, "Division"},
    {"pm", NULL, "Plus minus"},
    {"mp", NULL, "Minus plus"},
    {"cdot", NULL, "Center dot"},
    {"ldots", NULL, "Ellipsis"},
    {"cdots", NULL, "Centered ellipsis"},
    {"vdots", NULL, "Vertical ellipsis"},
    {"ddots", NULL, "Diagonal ellipsis"},
    {"dots", NULL, "Ellipsis"},
    {"hat", "\\hat{\001}", "Hat accent"},
    {"bar", "\\bar{\001}", "Bar accent"},
    {"vec", "\\vec{\001}", "Vector accent"},
    {"dot", "\\dot{\001}", "Dot accent"},
    {"ddot", "\\ddot{\001}", "Double dot accent"},
    {"tilde", "\\tilde{\001}", "Tilde accent"},
    {"overline", "\\overline{\001}", "Overline"},
    {"widehat", "\\widehat{\001}", "Wide hat"},
    {"widetilde", "\\widetilde{\001}", "Wide tilde"},
    {"mathbf", "\\mathbf{\001}", "Bold math"},
    {"mathrm", "\\mathrm{\001}", "Roman math"},
    {"mathit", "\\mathit{\001}", "Italic math"},
    {"mathbb", "\\mathbb{\001}", "Blackboard bold"},
    {"mathcal", "\\mathcal{\001}", "Calligraphic"},
    {"mathfrak", "\\mathfrak{\001}", "Fraktur"},
    {"mathsf", "\\mathsf{\001}", "Sans-serif math"},
    {"mathtt", "\\mathtt{\001}", "Monospaced math"},
    {"mathnormal", "\\mathnormal{\001}", "Math normal"},
    {"operatorname", "\\operatorname{\001}", "Operator name"},
    {"left", NULL, "Auto-sized delimiter"},
    {"right", NULL, "Auto-sized delimiter"},
    {"big", NULL, "Large delimiter"},
    {"Big", NULL, "Larger delimiter"},
    {"bigg", NULL, "Largest delimiter"},
    {"Bigg", NULL, "Largest delimiter"},
    {"displaystyle", NULL, "Display math style"},
    {"textstyle", NULL, "Text math style"},
    {"scriptstyle", NULL, "Script math style"},
    {"limits", NULL, "Limits above/below"},
    {"nolimits", NULL, "Limits to the side"},
    {"notag", NULL, "Suppress equation number"},
    {"nonumber", NULL, "Suppress equation number"},
    {"tag", "\\tag{\001}", "Custom equation tag"},
    {NULL, NULL, NULL}
};

static const char *kEnvironments[] = {
    "abstract", "align", "align*", "alltt", "appendix", "array", "bmatrix",
    "bmatrix*", "center", "columns", "column", "cases", "description",
    "document", "enumerate", "eqnarray", "eqnarray*", "equation",
    "equation*", "figure", "figure*", "flushleft", "flushright", "frame",
    "gather", "gather*", "itemize", "lemma", "lstlisting", "matrix", "minipage",
    "multline", "multline*", "pmatrix", "proof", "quotation", "quote",
    "split", "subequations", "table", "table*", "tabular", "tabularx",
    "thebibliography", "theorem", "tikzpicture", "vmatrix", "verbatim",
    "verse", NULL
};

static const char *kPackages[] = {
    "amsfonts", "amsmath", "amssymb", "amsthm", "array", "babel",
    "biblatex", "booktabs", "cancel", "caption", "cite", "color",
    "csquotes", "enumitem", "fancyhdr", "float", "fontenc", "geometry",
    "graphicx", "hyperref", "hyphenat", "inputenc", "lipsum", "listings",
    "lmodern", "longtable", "mathtools", "microtype", "minted", "multirow",
    "natbib", "parskip", "pdfpages", "pgfplots", "rotating", "setspace",
    "siunitx", "subcaption", "tabularx", "tikz", "titlesec", "ulem",
    "url", "wrapfig", "xcolor", "xeCJK", "xltxtra", "xunicode", NULL
};

/* --------------------------- completion item ---------------------------- */

@interface AQXCompletionItem : NSObject
{
@public
    NSString *title;
    NSString *key;
    NSString *insert;
    NSString *detail;
}
@end

@implementation AQXCompletionItem
- (void)dealloc
{
    [title release];
    [key release];
    [insert release];
    [detail release];
    [super dealloc];
}
- (NSComparisonResult)compareByKey:(AQXCompletionItem *)other
{
    return [key compare:other->key];
}
@end

static AQXCompletionItem *make_item(NSString *title, NSString *key,
                                    NSString *insert, NSString *detail)
{
    AQXCompletionItem *it = [[AQXCompletionItem alloc] init];
    it->title = [title copy];
    it->key = [key copy];
    it->insert = [insert copy];
    it->detail = [detail copy];
    return [it autorelease];
}

/* ------------------------------ list view ------------------------------- */

@interface AQXCompletionListView : NSView
{
@public
    AQXCompletionController *controller;
}
- (void)reload;
@end

@implementation AQXCompletionListView

- (BOOL)isFlipped
{
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent
{
    (void)theEvent;
    return YES;
}

- (void)reload
{
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect b = [self bounds];
    unsigned int count = 0, i;
    NSMutableDictionary *titleAttrs;
    NSMutableDictionary *detailAttrs;
    NSFont *titleFont;
    NSFont *detailFont;
    (void)dirty;

    [[NSColor whiteColor] set];
    NSRectFill(b);
    [[NSColor colorWithCalibratedWhite:0.45f alpha:1.0f] set];
    NSFrameRect(b);

    if (!controller || !controller->items) count = 0;
    else count = [controller->items count];

    titleFont = [NSFont userFixedPitchFontOfSize:11.0f];
    if (!titleFont) titleFont = [NSFont systemFontOfSize:11.0f];
    detailFont = [NSFont systemFontOfSize:10.0f];
    if (!detailFont) detailFont = titleFont;

    for (i = 0; i < count; i++) {
        AQXCompletionItem *it = [controller->items objectAtIndex:i];
        NSRect row = NSMakeRect(1, 1 + (float)i * 18.0f,
                                b.size.width - 2, 18.0f);
        BOOL sel = ((int)i == controller->selectedIndex);
        NSColor *titleColor;
        NSColor *detailColor;
        NSPoint tp;
        NSSize ds;

        if (sel) {
            [[NSColor colorWithCalibratedRed:0.16f green:0.34f blue:0.74f
                                       alpha:1.0f] set];
            NSRectFill(row);
            titleColor = [NSColor whiteColor];
            detailColor = [NSColor colorWithCalibratedWhite:0.88f alpha:1.0f];
        } else {
            titleColor = [NSColor colorWithCalibratedWhite:0.08f alpha:1.0f];
            detailColor = [NSColor colorWithCalibratedWhite:0.42f alpha:1.0f];
        }
        titleAttrs = [NSMutableDictionary dictionary];
        [titleAttrs setObject:titleColor forKey:NSForegroundColorAttributeName];
        [titleAttrs setObject:titleFont forKey:NSFontAttributeName];
        detailAttrs = [NSMutableDictionary dictionary];
        [detailAttrs setObject:detailColor forKey:NSForegroundColorAttributeName];
        [detailAttrs setObject:detailFont forKey:NSFontAttributeName];

        tp = NSMakePoint(8.0f, row.origin.y + 3.0f);
        [it->title drawAtPoint:tp withAttributes:titleAttrs];
        if (it->detail && [it->detail length] > 0) {
            ds = [it->detail sizeWithAttributes:detailAttrs];
            tp.x = b.size.width - ds.width - 9.0f;
            [it->detail drawAtPoint:tp withAttributes:detailAttrs];
        }
    }
}

- (void)mouseDown:(NSEvent *)theEvent
{
    NSPoint p;
    int row;
    if (!controller) return;
    p = [self convertPoint:[theEvent locationInWindow] fromView:nil];
    row = (int)((p.y - 1.0f) / 18.0f);
    if (row < 0) row = 0;
    if (controller->items && row >= (int)[controller->items count])
        row = (int)[controller->items count] - 1;
    [controller setSelectedIndexTo:row];
    [controller acceptSelected];
}

@end

/* -------------------------- completion controller ----------------------- */

@interface AQXCompletionController (Private)
- (void)updateContextAllowOpen:(BOOL)allowOpen;
- (void)scheduleUpdateAllowOpen:(BOOL)allowOpen;
- (void)updateTimerFired:(NSTimer *)timer;
- (NSPoint)originForPopupSize:(NSSize)size;
- (void)closePopup;
- (void)acceptIndex:(int)idx;
- (void)indexFinished:(NSDictionary *)result;
- (void)indexThread:(NSDictionary *)job;
@end

/* ------------------------------ static DB ------------------------------- */

static NSArray *build_static_commands(void)
{
    NSMutableArray *arr = [NSMutableArray array];
    int i;
    for (i = 0; kCommands[i].name; i++) {
        NSString *name = [NSString stringWithUTF8String:kCommands[i].name];
        NSString *title = [@"\\" stringByAppendingString:name];
        NSString *detail = [NSString stringWithUTF8String:kCommands[i].detail];
        NSString *insert;
        if (kCommands[i].insert)
            insert = [NSString stringWithUTF8String:kCommands[i].insert];
        else
            insert = title;
        [arr addObject:make_item(title, [name lowercaseString], insert, detail)];
    }
    [arr sortUsingSelector:@selector(compareByKey:)];
    return [[arr copy] autorelease];
}

static NSArray *build_static_envs(void)
{
    NSMutableArray *arr = [NSMutableArray array];
    int i;
    for (i = 0; kEnvironments[i]; i++) {
        NSString *name = [NSString stringWithUTF8String:kEnvironments[i]];
        [arr addObject:make_item(name, [name lowercaseString], name, @"environment")];
    }
    [arr sortUsingSelector:@selector(compareByKey:)];
    return [[arr copy] autorelease];
}

static NSArray *build_static_packages(void)
{
    NSMutableArray *arr = [NSMutableArray array];
    int i;
    for (i = 0; kPackages[i]; i++) {
        NSString *name = [NSString stringWithUTF8String:kPackages[i]];
        [arr addObject:make_item(name, [name lowercaseString], name, @"package")];
    }
    [arr sortUsingSelector:@selector(compareByKey:)];
    return [[arr copy] autorelease];
}

/* --------------------------- project indexing --------------------------- */

static void add_unique(NSMutableArray *arr, NSString *value)
{
    if (!value || [value length] == 0) return;
    if ([value length] > 160) return;
    if (![arr containsObject:value]) [arr addObject:value];
}

static NSString *trim_ws(NSString *s)
{
    unsigned int a = 0, b = [s length];
    while (a < b) {
        unichar c = [s characterAtIndex:a];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r') break;
        a++;
    }
    while (b > a) {
        unichar c = [s characterAtIndex:b - 1];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r') break;
        b--;
    }
    if (a == 0 && b == [s length]) return s;
    return [s substringWithRange:NSMakeRange(a, b - a)];
}

static NSString *read_utf8_text_file(NSString *path)
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *s = nil;
    if (data) {
        s = [[[NSString alloc] initWithData:data
                                   encoding:NSUTF8StringEncoding] autorelease];
    }
    if (!s) s = [NSString stringWithContentsOfFile:path];
    return s;
}

static void scan_tex_string(NSString *text, NSMutableArray *labels,
                            NSMutableArray *bibitems, NSMutableArray *pkgs,
                            NSMutableArray *macros)
{
    unsigned int len = [text length];
    unsigned int pos = 0;
    while (pos < len) {
        NSRange r = [text rangeOfString:@"\\label{" options:0
                    range:NSMakeRange(pos, len - pos)];
        if (r.location == NSNotFound) break;
        {
            unsigned int s = r.location + r.length;
            NSRange close = [text rangeOfString:@"}" options:0
                                 range:NSMakeRange(s, len - s)];
            if (close.location == NSNotFound) break;
            add_unique(labels, [text substringWithRange:
                NSMakeRange(s, close.location - s)]);
            pos = close.location + 1;
        }
    }

    pos = 0;
    while (pos < len) {
        NSRange r = [text rangeOfString:@"\\bibitem" options:0
                    range:NSMakeRange(pos, len - pos)];
        if (r.location == NSNotFound) break;
        {
            unsigned int p = r.location + r.length;
            NSRange ob = [text rangeOfString:@"{" options:0
                           range:NSMakeRange(p, len - p)];
            if (ob.location == NSNotFound) break;
            {
                unsigned int s = ob.location + 1;
                NSRange cb = [text rangeOfString:@"}" options:0
                               range:NSMakeRange(s, len - s)];
                if (cb.location == NSNotFound) break;
                add_unique(bibitems, [text substringWithRange:
                    NSMakeRange(s, cb.location - s)]);
                pos = cb.location + 1;
            }
        }
    }

    pos = 0;
    while (pos < len) {
        NSRange r = [text rangeOfString:@"\\usepackage" options:0
                    range:NSMakeRange(pos, len - pos)];
        if (r.location == NSNotFound) break;
        {
            unsigned int p = r.location + r.length;
            NSRange ob = [text rangeOfString:@"{" options:0
                           range:NSMakeRange(p, len - p)];
            NSRange nl = [text rangeOfString:@"\n" options:0
                           range:NSMakeRange(p, len - p)];
            if (ob.location == NSNotFound) break;
            if (nl.location != NSNotFound && nl.location < ob.location) {
                pos = nl.location + 1;
                continue;
            }
            {
                unsigned int s = ob.location + 1;
                NSRange cb = [text rangeOfString:@"}" options:0
                               range:NSMakeRange(s, len - s)];
                if (cb.location == NSNotFound) break;
                {
                    NSString *list = [text substringWithRange:
                        NSMakeRange(s, cb.location - s)];
                    NSArray *parts = [list componentsSeparatedByString:@","];
                    unsigned int i;
                    for (i = 0; i < [parts count]; i++) {
                        NSString *pk = trim_ws([parts objectAtIndex:i]);
                        add_unique(pkgs, pk);
                    }
                }
                pos = cb.location + 1;
            }
        }
    }

    {
        static const char *const macroCmds[] = {
            "\\newcommand{\\", "\\renewcommand{\\", "\\providecommand{\\",
            "\\DeclareMathOperator{\\", "\\DeclareRobustCommand{\\", NULL
        };
        int ci;
        for (ci = 0; macroCmds[ci]; ci++) {
            NSString *needle = [NSString stringWithUTF8String:macroCmds[ci]];
            pos = 0;
            while (pos < len) {
                NSRange r = [text rangeOfString:needle options:0
                            range:NSMakeRange(pos, len - pos)];
                if (r.location == NSNotFound) break;
                {
                    unsigned int s = r.location + r.length;
                    NSRange cb = [text rangeOfString:@"}" options:0
                                   range:NSMakeRange(s, len - s)];
                    if (cb.location == NSNotFound) break;
                    add_unique(macros, [text substringWithRange:
                        NSMakeRange(s, cb.location - s)]);
                    pos = cb.location + 1;
                }
            }
        }
    }
}

static void scan_bib_string(NSString *text, NSMutableArray *keys)
{
    unsigned int len = [text length], i = 0;
    while (i < len) {
        unichar c = [text characterAtIndex:i];
        if (c == '@') {
            unsigned int j = i + 1, k;
            while (j < len && [text characterAtIndex:j] != '{' &&
                   [text characterAtIndex:j] != '\n')
                j++;
            if (j < len && [text characterAtIndex:j] == '{') {
                NSString *type = [[text substringWithRange:
                    NSMakeRange(i + 1, j - i - 1)] lowercaseString];
                if (![type isEqualToString:@"comment"] &&
                    ![type isEqualToString:@"string"] &&
                    ![type isEqualToString:@"preamble"]) {
                    k = j + 1;
                    while (k < len && [text characterAtIndex:k] != ',' &&
                           [text characterAtIndex:k] != '}' &&
                           [text characterAtIndex:k] != '\n')
                        k++;
                    if (k > j + 1) {
                        NSString *key = trim_ws([text substringWithRange:
                            NSMakeRange(j + 1, k - j - 1)]);
                        add_unique(keys, key);
                    }
                }
                i = j + 1;
                continue;
            }
        }
        i++;
    }
}

static BOOL is_image_ext(NSString *ext)
{
    NSString *e = [ext lowercaseString];
    return [e isEqualToString:@"pdf"] || [e isEqualToString:@"png"] ||
           [e isEqualToString:@"jpg"] || [e isEqualToString:@"jpeg"] ||
           [e isEqualToString:@"eps"] || [e isEqualToString:@"ps"] ||
           [e isEqualToString:@"tif"] || [e isEqualToString:@"tiff"] ||
           [e isEqualToString:@"gif"];
}

static void scan_directory(NSString *dir, NSString *root, int depth,
                           NSMutableArray *texFiles, NSMutableArray *bibFiles,
                           NSMutableArray *images, int *budget)
{
    NSArray *entries;
    unsigned int i;
    if (depth > 3 || *budget <= 0) return;
    entries = [[NSFileManager defaultManager] directoryContentsAtPath:dir];
    if (!entries) return;
    for (i = 0; i < [entries count]; i++) {
        NSString *name = [entries objectAtIndex:i];
        NSString *full;
        BOOL isDir = NO;
        if (--(*budget) < 0) return;
        if ([name hasPrefix:@"."]) continue;
        if ([name isEqualToString:@"build"] || [name isEqualToString:@"node_modules"])
            continue;
        full = [dir stringByAppendingPathComponent:name];
        if ([[NSFileManager defaultManager] fileExistsAtPath:full
                                                  isDirectory:&isDir]) {
            if (isDir) {
                scan_directory(full, root, depth + 1, texFiles, bibFiles,
                               images, budget);
            } else {
                NSString *ext = [[name pathExtension] lowercaseString];
                if ([ext isEqualToString:@"tex"] || [ext isEqualToString:@"ltx"]) {
                    if ([texFiles count] < 200) [texFiles addObject:full];
                } else if ([ext isEqualToString:@"bib"]) {
                    if ([bibFiles count] < 50) [bibFiles addObject:full];
                } else if (is_image_ext(ext)) {
                    if ([images count] < 300) {
                        NSString *rel = full;
                        if ([full hasPrefix:root] && [full length] > [root length]) {
                            rel = [full substringFromIndex:[root length]];
                            if ([rel hasPrefix:@"/"])
                                rel = [rel substringFromIndex:1];
                        }
                        add_unique(images, rel);
                    }
                }
            }
        }
    }
}

@implementation AQXCompletionController

- (id)initWithTextView:(AQXEditorTextView *)tv window:(NSWindow *)window
{
    self = [super init];
    if (!self) return nil;
    textView = tv;
    hostWindow = window;
    commands = [build_static_commands() mutableCopy];
    environments = [build_static_envs() mutableCopy];
    packages = [build_static_packages() mutableCopy];
    labels = [[NSArray alloc] init];
    bibkeys = [[NSArray alloc] init];
    images = [[NSArray alloc] init];
    projectPackages = [[NSArray alloc] init];
    macros = [[NSArray alloc] init];
    items = nil;
    selectedIndex = 0;
    contextKind = CTX_NONE;
    triggerStart = 0;
    query = @"";
    closeBraceAlready = NO;
    suppressOpen = NO;
    indexGeneration = 0;
    updateTimer = nil;
    pendingAllowOpen = NO;
    completionDelay = 0.12f;
    listView = nil;

    popup = [[NSWindow alloc] initWithContentRect:NSMakeRect(-10000, -10000, 300, 100)
                                        styleMask:NSBorderlessWindowMask
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
    if (!popup) {
        [self dealloc];
        return nil;
    }
    [popup setReleasedWhenClosed:NO];
    [popup setHasShadow:YES];
    [popup setOpaque:YES];
    [popup setBackgroundColor:[NSColor whiteColor]];
    [popup setLevel:NSFloatingWindowLevel];
    [popup setHidesOnDeactivate:NO];
    listView = [[AQXCompletionListView alloc] initWithFrame:NSMakeRect(0, 0, 300, 100)];
    ((AQXCompletionListView *)listView)->controller = self;
    [listView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [popup setContentView:listView];
    return self;
}

- (void)dealloc
{
    if (updateTimer) {
        [updateTimer invalidate];
        updateTimer = nil;
    }
    [self closePopup];
    if (popup) [popup release];
    if (listView) [listView release];
    [items release];
    [commands release];
    [environments release];
    [packages release];
    [labels release];
    [bibkeys release];
    [images release];
    [projectPackages release];
    [macros release];
    [query release];
    [super dealloc];
}

- (BOOL)isPopupVisible
{
    return popup && [popup isVisible];
}

- (void)closePopup
{
    aqx_log("completion closePopup popup=%d", popup != nil);
    if (updateTimer) {
        [updateTimer invalidate];
        updateTimer = nil;
    }
    if (popup && [popup isVisible]) [popup orderOut:nil];
}

- (void)setCompletionDelay:(float)delay
{
    if (delay < 0.0f) delay = 0.0f;
    if (delay > 5.0f) delay = 5.0f;
    completionDelay = delay;
}

- (void)scheduleUpdateAllowOpen:(BOOL)allowOpen
{
    if (updateTimer) {
        [updateTimer invalidate];
        updateTimer = nil;
    }
    if (completionDelay <= 0.0001f) {
        [self updateContextAllowOpen:allowOpen];
        return;
    }
    pendingAllowOpen = allowOpen;
    updateTimer = [NSTimer scheduledTimerWithTimeInterval:completionDelay
                                                   target:self
                                                 selector:@selector(updateTimerFired:)
                                                 userInfo:nil
                                                  repeats:NO];
}

- (void)updateTimerFired:(NSTimer *)timer
{
    (void)timer;
    updateTimer = nil;
    [self updateContextAllowOpen:pendingAllowOpen];
}

- (void)setSelectedIndexTo:(int)idx
{
    if (!items || [items count] == 0) return;
    if (idx < 0) idx = 0;
    if (idx >= (int)[items count]) idx = (int)[items count] - 1;
    selectedIndex = idx;
    [listView reload];
}

- (void)acceptIndex:(int)idx
{
    AQXCompletionItem *it;
    NSRange sel, r;
    NSString *str;
    unsigned int len;
    aqx_log("completion acceptIndex=%d", idx);
    if (!items || idx < 0 || idx >= (int)[items count]) return;
    it = [items objectAtIndex:idx];
    sel = [textView selectedRange];
    if (sel.location < triggerStart) { [self closePopup]; return; }
    len = [[textView string] length];
    r = NSMakeRange(triggerStart, sel.location - triggerStart);

    if (contextKind == CTX_COMMAND) {
        [self closePopup];
        [textView insertSnippet:it->insert replacingRange:r];
        return;
    }

    if (contextKind == CTX_ENV) {
        NSString *env = it->title;
        NSString *strNow = [textView string];
        unsigned int lineStart = triggerStart;
        NSMutableString *indent = [NSMutableString string];
        unsigned int p;
        NSMutableString *tmpl = [NSMutableString string];
        NSRange rr;
        while (lineStart > 0 && [strNow characterAtIndex:lineStart - 1] != '\n')
            lineStart--;
        p = lineStart;
        while (p < [strNow length]) {
            unichar c = [strNow characterAtIndex:p];
            if (c != ' ' && c != '\t') break;
            [indent appendString:[strNow substringWithRange:NSMakeRange(p, 1)]];
            p++;
        }
        rr = r;
        if (closeBraceAlready && sel.location < len &&
            [strNow characterAtIndex:sel.location] == '}')
            rr.length += 1; /* consume the existing closing brace */
        {
            int iw = [textView indentWidth];
            int j;
            NSMutableString *pad = [NSMutableString string];
            if (iw <= 0) iw = 4;
            for (j = 0; j < iw; j++) [pad appendString:@" "];
            [tmpl appendString:env];
            [tmpl appendString:@"}\n"];
            [tmpl appendString:indent];
            [tmpl appendString:pad];
            [tmpl appendString:@"\001\n"];
            [tmpl appendString:indent];
            [tmpl appendString:@"\\end{"];
            [tmpl appendString:env];
            [tmpl appendString:@"}"];
        }
        [self closePopup];
        [textView insertSnippet:tmpl replacingRange:rr];
        return;
    }

    {
        NSString *value = it->title;
        NSString *insert;
        NSRange rr = r;
        str = [textView string];
        if (closeBraceAlready && sel.location < [str length] &&
            [str characterAtIndex:sel.location] == '}') {
            insert = value;
        } else if (contextKind == CTX_PACKAGE && sel.location < [str length] &&
                   [str characterAtIndex:sel.location] == ',') {
            insert = value;
        } else {
            insert = [value stringByAppendingString:@"}"];
        }
        [self closePopup];
        [textView replaceRange:rr withString:insert
                     selection:NSMakeRange(rr.location + [value length], 0)];
    }
}

- (void)acceptSelected
{
    [self acceptIndex:selectedIndex];
}

- (BOOL)handleKeyEvent:(NSEvent *)event
{
    unsigned short keyCode;
    if (![self isPopupVisible]) return NO;
    keyCode = [event keyCode];
    if (keyCode == 125) { /* down */
        if (items && [items count] > 0) {
            int n = selectedIndex + 1;
            if (n >= (int)[items count]) n = 0;
            [self setSelectedIndexTo:n];
        }
        return YES;
    }
    if (keyCode == 126) { /* up */
        if (items && [items count] > 0) {
            int n = selectedIndex - 1;
            if (n < 0) n = (int)[items count] - 1;
            [self setSelectedIndexTo:n];
        }
        return YES;
    }
    if (keyCode == 36 || keyCode == 76 || keyCode == 48) { /* return/tab */
        [self acceptSelected];
        return YES;
    }
    if (keyCode == 53) { /* escape */
        suppressOpen = YES;
        suppressKind = contextKind;
        suppressStart = (int)triggerStart;
        [self closePopup];
        return YES;
    }
    return NO;
}

/* ------------------------- context detection ---------------------------- */

static BOOL is_cmd_char(unichar c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           c == '@' || c == '*';
}

static BOOL cmd_matches(unichar *buf, unsigned int start, unsigned int end,
                        const char *name)
{
    size_t n = strlen(name), i;
    if (end - start != n) return NO;
    for (i = 0; i < n; i++)
        if (buf[start + i] != (unichar)(unsigned char)name[i]) return NO;
    return YES;
}

/* Detect completion context immediately before `caret`. */
static int detect_context(unichar *buf, unsigned int len, unsigned int caret,
                          unsigned int *outStart, BOOL *outClose)
{
    unsigned int j, k, open = (unsigned int)-1;
    *outClose = NO;
    if (caret > len) caret = len;

    /* command after backslash */
    if (caret > 0) {
        j = caret;
        while (j > 0 && is_cmd_char(buf[j - 1])) j--;
        if (j > 0 && buf[j - 1] == '\\' && (j < 2 || buf[j - 2] != '\\')) {
            *outStart = j - 1;
            return CTX_COMMAND;
        }
    }

    /* brace arguments of known commands */
    for (k = caret; k > 0; k--) {
        unichar c = buf[k - 1];
        if (c == '\n') break;
        if (c == '}') return CTX_NONE;
        if (c == '{') { open = k - 1; break; }
    }
    if (open == (unsigned int)-1) return CTX_NONE;

    /* find command name before `{` (allow [optional] between) */
    {
        unsigned int e = open;
        unsigned int s;
        while (e > 0 && (buf[e - 1] == ' ' || buf[e - 1] == '\t')) e--;
        if (e > 0 && buf[e - 1] == ']') {
            unsigned int d = 1;
            e--;
            while (e > 0 && d > 0) {
                e--;
                if (buf[e] == ']') d++;
                else if (buf[e] == '[') d--;
            }
        }
        s = e;
        while (s > 0 && is_cmd_char(buf[s - 1])) s--;
        if (s == 0 || buf[s - 1] != '\\' || (s >= 2 && buf[s - 2] == '\\'))
            return CTX_NONE;
        *outStart = open + 1;
        /* Auto-pairing leaves a closing brace just after the caret.  Record
           it so accepting a completion consumes that brace instead of
           inserting a duplicate. */
        *outClose = (caret < len && buf[caret] == '}');
        if (cmd_matches(buf, s, e, "begin")) return CTX_ENV;
        if (cmd_matches(buf, s, e, "ref") ||
            cmd_matches(buf, s, e, "eqref") ||
            cmd_matches(buf, s, e, "pageref") ||
            cmd_matches(buf, s, e, "autoref") ||
            cmd_matches(buf, s, e, "cref") ||
            cmd_matches(buf, s, e, "Cref") ||
            cmd_matches(buf, s, e, "vref") ||
            cmd_matches(buf, s, e, "label"))
            return CTX_LABEL;
        if (cmd_matches(buf, s, e, "cite") ||
            cmd_matches(buf, s, e, "citep") ||
            cmd_matches(buf, s, e, "citet") ||
            cmd_matches(buf, s, e, "citealp") ||
            cmd_matches(buf, s, e, "citealt") ||
            cmd_matches(buf, s, e, "citeauthor") ||
            cmd_matches(buf, s, e, "citeyear") ||
            cmd_matches(buf, s, e, "parencite") ||
            cmd_matches(buf, s, e, "textcite") ||
            cmd_matches(buf, s, e, "autocite") ||
            cmd_matches(buf, s, e, "footcite"))
            return CTX_CITE;
        if (cmd_matches(buf, s, e, "usepackage") ||
            cmd_matches(buf, s, e, "RequirePackage")) {
            unsigned int p;
            for (p = open + 1; p < caret; p++) {
                if (buf[p] == ',') *outStart = p + 1;
            }
            while (*outStart < caret &&
                   (buf[*outStart] == ' ' || buf[*outStart] == '\t'))
                (*outStart)++;
            return CTX_PACKAGE;
        }
        if (cmd_matches(buf, s, e, "includegraphics"))
            return CTX_IMAGE;
    }
    return CTX_NONE;
}

/* ------------------------- candidate filtering -------------------------- */

- (void)appendSource:(NSArray *)source query:(NSString *)q
                    target:(NSMutableArray *)dest limit:(int)limit
{
    unsigned int i;
    for (i = 0; i < [source count]; i++) {
        AQXCompletionItem *it = [source objectAtIndex:i];
        if ([q length] == 0 || [it->key hasPrefix:q]) {
            [dest addObject:it];
            if ((int)[dest count] >= limit) return;
        }
    }
}

static NSArray *sorted_names(NSArray *names, NSString *detail)
{
    NSMutableArray *arr = [NSMutableArray array];
    unsigned int i;
    for (i = 0; i < [names count]; i++) {
        NSString *n = [names objectAtIndex:i];
        [arr addObject:make_item(n, [n lowercaseString], n, detail)];
    }
    [arr sortUsingSelector:@selector(compareByKey:)];
    return arr;
}

- (void)updateContextAllowOpen:(BOOL)allowOpen
{
    NSString *text = [textView string];
    unsigned int len = [text length];
    NSRange sel = [textView selectedRange];
    unsigned int caret = sel.location;
    unichar buf[514];
    unsigned int start = 0;
    unsigned int winStart = 0;
    unsigned int winLen;
    BOOL close = NO;
    int kind;
    NSMutableArray *cand = [NSMutableArray array];
    NSString *q;
    NSArray *source = nil;

    aqx_log("completion updateContext allowOpen=%d len=%u caret=%u",
            allowOpen, len, caret);
    if (caret > len) caret = len;
    /* Only inspect a small window before the caret; completion contexts
       never span more than a short command/argument. */
    winStart = (caret > 512) ? (caret - 512) : 0;
    winLen = caret - winStart;
    if (winLen > 0)
        [text getCharacters:buf range:NSMakeRange(winStart, winLen)];
    /* Include one char after caret so we can detect an existing closing
       brace inserted by auto-pairing. */
    if (caret < len) {
        [text getCharacters:buf + winLen range:NSMakeRange(caret, 1)];
        kind = detect_context(buf, winLen + 1, winLen, &start, &close);
    } else {
        kind = detect_context(buf, winLen, winLen, &start, &close);
    }
    if (kind != CTX_NONE)
        start += winStart;

    if (kind != contextKind || start != suppressStart) suppressOpen = NO;

    if (kind == CTX_NONE) {
        [self closePopup];
        return;
    }
    {
        unsigned int qstart = (kind == CTX_COMMAND) ? start + 1 : start;
        if (caret < qstart) {
            [self closePopup];
            return;
        }
        q = [[text substringWithRange:NSMakeRange(qstart, caret - qstart)]
                lowercaseString];
    }
    [query release];
    query = [q copy];
    contextKind = kind;
    triggerStart = (unsigned int)start;
    closeBraceAlready = close;

    if (suppressOpen && kind == suppressKind && start == (unsigned int)suppressStart) {
        [self closePopup];
        return;
    }

    switch (kind) {
        case CTX_COMMAND:
        {
            NSMutableArray *all = [NSMutableArray arrayWithArray:commands];
            if (macros && [macros count] > 0) {
                unsigned int i;
                for (i = 0; i < [macros count]; i++) {
                    NSString *m = [macros objectAtIndex:i];
                    if ([m length] == 0) continue;
                    if (m && [m hasPrefix:@"\\"]) m = [m substringFromIndex:1];
                    [all addObject:make_item([@"\\" stringByAppendingString:m],
                                              [m lowercaseString],
                                              [@"\\" stringByAppendingString:m],
                                              @"project macro")];
                }
                [all sortUsingSelector:@selector(compareByKey:)];
            }
            [self appendSource:all query:q target:cand limit:12];
            break;
        }
        case CTX_ENV:
            source = environments;
            [self appendSource:source query:q target:cand limit:12];
            break;
        case CTX_LABEL:
            source = sorted_names(labels, @"label");
            [self appendSource:source query:q target:cand limit:12];
            break;
        case CTX_CITE:
            source = sorted_names(bibkeys, @"citation");
            [self appendSource:source query:q target:cand limit:12];
            break;
        case CTX_IMAGE:
            source = sorted_names(images, @"image");
            [self appendSource:source query:q target:cand limit:12];
            break;
        case CTX_PACKAGE:
        {
            NSMutableArray *all = [NSMutableArray arrayWithArray:packages];
            if (projectPackages && [projectPackages count] > 0) {
                source = sorted_names(projectPackages, @"package");
                [all addObjectsFromArray:source];
                [all sortUsingSelector:@selector(compareByKey:)];
            }
            /* de-duplicate by key while filtering */
            {
                NSMutableArray *seen = [NSMutableArray array];
                unsigned int i;
                for (i = 0; i < [all count] && (int)[cand count] < 12; i++) {
                    AQXCompletionItem *it = [all objectAtIndex:i];
                    if ([seen containsObject:it->key]) continue;
                    if ([q length] == 0 || [it->key hasPrefix:q]) {
                        [seen addObject:it->key];
                        [cand addObject:it];
                    }
                }
            }
            break;
        }
        default:
            break;
    }

    if ([cand count] == 0) {
        [self closePopup];
        return;
    }
    if (!allowOpen && ![self isPopupVisible]) return;

    [items release];
    items = [cand retain];
    selectedIndex = 0;

    {
        int rows = (int)[items count];
        float width = 320.0f, height = 4.0f + (float)rows * 18.0f;
        float maxW = 70.0f;
        unsigned int i;
        NSFont *f = [NSFont userFixedPitchFontOfSize:11.0f];
        if (!f) f = [NSFont systemFontOfSize:11.0f];
        for (i = 0; i < [items count]; i++) {
            AQXCompletionItem *it = [items objectAtIndex:i];
            NSSize ts = [it->title sizeWithAttributes:
                [NSDictionary dictionaryWithObject:f forKey:NSFontAttributeName]];
            float w = ts.width + 28.0f;
            if ([it->detail length] > 0) {
                NSFont *df = [NSFont systemFontOfSize:10.0f];
                NSSize ds;
                if (!df) df = f;
                ds = [it->detail sizeWithAttributes:
                    [NSDictionary dictionaryWithObject:df forKey:NSFontAttributeName]];
                w += ds.width + 16.0f;
            }
            if (w > maxW) maxW = w;
        }
        if (maxW > width) width = maxW;
        if (width > 520.0f) width = 520.0f;
        {
            NSPoint popupOrigin = [self originForPopupSize:NSMakeSize(width, height)];
            NSRect target = NSMakeRect(popupOrigin.x, popupOrigin.y,
                                       width, height);
            if (!NSEqualRects([popup frame], target))
                [popup setFrame:target display:NO];
        }
        [listView setFrame:NSMakeRect(0, 0, width, height)];
    }
    [listView reload];
    if ([popup isVisible])
        [popup displayIfNeeded];
    else
        [popup orderFrontRegardless];
}

- (NSPoint)originForPopupSize:(NSSize)size
{
    NSLayoutManager *lm;
    NSTextContainer *tc;
    unsigned int caret, len, glyph;
    NSRect rect;
    NSPoint origin, wpt, spt;
    NSRect screenFrame;
    float w, h;

    if (!textView || !hostWindow) return NSMakePoint(0.0f, 0.0f);
    lm = [textView layoutManager];
    tc = [textView textContainer];
    caret = [textView selectedRange].location;
    len = [[textView string] length];
    rect = NSMakeRect(0, 0, 2, 14);
    if ([lm numberOfGlyphs] > 0) {
        unsigned int ci = caret;
        NSRange gr;
        if (ci >= len) ci = len > 0 ? len - 1 : 0;
        gr = [lm glyphRangeForCharacterRange:NSMakeRange(ci, 1)
                        actualCharacterRange:NULL];
        if (gr.length == 0 && ci > 0)
            gr = [lm glyphRangeForCharacterRange:NSMakeRange(ci - 1, 1)
                            actualCharacterRange:NULL];
        glyph = gr.location;
        if (glyph >= [lm numberOfGlyphs]) glyph = [lm numberOfGlyphs] - 1;
        if (gr.length > 0)
            rect = [lm boundingRectForGlyphRange:NSMakeRange(glyph, 1)
                                inTextContainer:tc];
    }
    origin = [textView textContainerOrigin];
    /* anchor under the caret line, at the glyph's horizontal position */
    wpt = NSMakePoint(origin.x + rect.origin.x,
                      origin.y + rect.origin.y + rect.size.height + 3.0f);
    wpt = [textView convertPoint:wpt toView:nil];
    spt = [hostWindow convertBaseToScreen:wpt];
    screenFrame = [[hostWindow screen] visibleFrame];
    w = size.width;
    h = size.height;
    spt.x -= 4.0f;
    spt.y -= h;
    if (spt.y < screenFrame.origin.y)
        spt.y = screenFrame.origin.y + 2.0f;
    if (spt.x + w > screenFrame.origin.x + screenFrame.size.width)
        spt.x = screenFrame.origin.x + screenFrame.size.width - w - 2.0f;
    if (spt.x < screenFrame.origin.x + 2.0f)
        spt.x = screenFrame.origin.x + 2.0f;
    return spt;
}

- (void)textViewDidChange
{
    aqx_log("completion textViewDidChange delay=%.2f", completionDelay);
    [self scheduleUpdateAllowOpen:YES];
}

- (void)selectionDidChange
{
    /* With no popup open, caret movement has no completion work to do. */
    if (![self isPopupVisible]) return;
    [self scheduleUpdateAllowOpen:NO];
}

/* --------------------------- project index ------------------------------ */

- (void)startProjectIndexForPath:(NSString *)path
{
    NSDictionary *job;
    int gen;
    if (!path || [path length] == 0) return;
    gen = ++indexGeneration;
    job = [NSDictionary dictionaryWithObjectsAndKeys:
        [path copy], @"path",
        [NSNumber numberWithInt:gen], @"generation",
        nil];
    [NSThread detachNewThreadSelector:@selector(indexThread:) toTarget:self
                           withObject:job];
}

- (void)indexThread:(NSDictionary *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *path = [job objectForKey:@"path"];
    NSNumber *gen = [job objectForKey:@"generation"];
    NSString *dir = [path stringByDeletingLastPathComponent];
    NSMutableArray *texFiles = [NSMutableArray array];
    NSMutableArray *bibFiles = [NSMutableArray array];
    NSMutableArray *imgList = [NSMutableArray array];
    NSMutableArray *labs = [NSMutableArray array];
    NSMutableArray *bibs = [NSMutableArray array];
    NSMutableArray *pkgs = [NSMutableArray array];
    NSMutableArray *macs = [NSMutableArray array];
    NSMutableDictionary *result;
    unsigned int i;
    int budget = 1500;

    AQXLowerCurrentThreadPriority();
    scan_directory(dir, dir, 0, texFiles, bibFiles, imgList, &budget);
    for (i = 0; i < [texFiles count]; i++) {
        NSString *txt = [read_utf8_text_file([texFiles objectAtIndex:i]) retain];
        if (txt) {
            scan_tex_string(txt, labs, bibs, pkgs, macs);
            [txt release];
        }
    }
    for (i = 0; i < [bibFiles count]; i++) {
        NSString *txt = [read_utf8_text_file([bibFiles objectAtIndex:i]) retain];
        if (txt) {
            scan_bib_string(txt, bibs);
            [txt release];
        }
    }
    result = [NSMutableDictionary dictionary];
    [result setObject:gen forKey:@"generation"];
    [result setObject:[[labs copy] autorelease] forKey:@"labels"];
    [result setObject:[[bibs copy] autorelease] forKey:@"bibkeys"];
    [result setObject:[[imgList copy] autorelease] forKey:@"images"];
    [result setObject:[[pkgs copy] autorelease] forKey:@"packages"];
    [result setObject:[[macs copy] autorelease] forKey:@"macros"];
    [self performSelectorOnMainThread:@selector(indexFinished:)
                           withObject:result
                        waitUntilDone:NO];
    [pool release];
}

- (void)indexFinished:(NSDictionary *)result
{
    NSNumber *gen = [result objectForKey:@"generation"];
    if (!gen || [gen intValue] != indexGeneration) return;
    [labels release];
    labels = [[result objectForKey:@"labels"] copy];
    [bibkeys release];
    bibkeys = [[result objectForKey:@"bibkeys"] copy];
    [images release];
    images = [[result objectForKey:@"images"] copy];
    [projectPackages release];
    projectPackages = [[result objectForKey:@"packages"] copy];
    [macros release];
    macros = [[result objectForKey:@"macros"] copy];
}

@end
