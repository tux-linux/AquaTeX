/*
 * AQXLineNumberRuler.h -- line-number gutter for the LaTeX editor.
 */
#ifndef AQX_LINE_NUMBER_RULER_H
#define AQX_LINE_NUMBER_RULER_H

#import <Cocoa/Cocoa.h>

@interface AQXLineNumberRulerView : NSRulerView
{
    NSTextView *textView; /* not retained */
    NSDictionary *normalAttrs;
    NSDictionary *currentAttrs;
    NSFont *numberFont;
    int currentLine;
}

- (id)initWithTextView:(NSTextView *)tv
             scrollView:(NSScrollView *)sv;
- (void)setCurrentLine:(int)line;
- (int)currentLine;

@end

#endif /* AQX_LINE_NUMBER_RULER_H */
