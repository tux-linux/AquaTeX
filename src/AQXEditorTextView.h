/*
 * AQXEditorTextView.h -- NSTextView subclass with LaTeX editing helpers.
 */
#ifndef AQX_EDITOR_TEXT_VIEW_H
#define AQX_EDITOR_TEXT_VIEW_H

#import <Cocoa/Cocoa.h>

@class AQXEditorTextView;

@protocol AQXEditorActionDelegate
- (BOOL)editorTextView:(AQXEditorTextView *)tv handleKeyEvent:(NSEvent *)event;
@end

@interface AQXEditorTextView : NSTextView
{
    NSMutableArray *snippetStops; /* sorted absolute caret positions */
    NSRange lastCurrentLineRange;
    NSParagraphStyle *editorPara;
    NSFont *editorFont;
    int indentWidth;
    BOOL wrapEnabled;
    float editorLineSpacing;
    NSDictionary *currentLineBg;
    BOOL lineCacheValid;
    unsigned int lineCacheLocation;
    int lineCacheLine;
}

/* Undoable programmatic replacement.  Clears snippet tab stops unless
   insertSnippet: is used. */
- (void)replaceRange:(NSRange)range
          withString:(NSString *)string
           selection:(NSRange)newSelection;

/* Insert a snippet template.  \001 marks the caret (first stop) and \002
   marks subsequent Tab stops.  Stops are recorded as absolute positions. */
- (void)insertSnippet:(NSString *)template replacingRange:(NSRange)range;

- (void)setEditorFont:(NSFont *)font;
- (void)setEditorWrapsLines:(BOOL)wrap font:(NSFont *)font;
- (void)setEditorLineSpacing:(float)spacing;
- (void)setIndentWidth:(int)width;
- (int)indentWidth;
- (void)setSnippetStops:(NSArray *)absoluteLocations;
- (void)clearSnippetStops;
- (BOOL)jumpToNextSnippetStop;
- (void)indentSelectedLines;
- (void)outdentSelectedLines;
- (void)refreshSyntaxHighlighting;
- (void)refreshCurrentLineHighlight;
- (int)lineNumberForLocation:(unsigned int)location;

@end

#endif /* AQX_EDITOR_TEXT_VIEW_H */
