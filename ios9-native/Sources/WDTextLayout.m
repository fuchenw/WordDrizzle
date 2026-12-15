#import "WDTextLayout.h"
#import <math.h>

static NSRange WDNoWord(void) {
    return NSMakeRange(NSNotFound, 0);
}

static BOOL WDSplitsSurrogate(NSString *text, NSUInteger index) {
    if (index == 0 || index >= text.length) return NO;
    unichar before = [text characterAtIndex:index - 1];
    unichar after = [text characterAtIndex:index];
    return before >= 0xD800 && before <= 0xDBFF && after >= 0xDC00 && after <= 0xDFFF;
}

static BOOL WDValidRange(NSString *text, NSRange range) {
    if (range.location >= text.length || range.length == 0 ||
        range.length > text.length - range.location) return NO;
    return !WDSplitsSurrogate(text, range.location) && !WDSplitsSurrogate(text, NSMaxRange(range));
}

// Query just one viewport. Fragment geometry includes variable line spacing;
// the text container inset is a content origin, not a per-page margin.
static CGRect WDPageLine(UITextView *view, CGFloat y, BOOL last) {
    CGRect box = view.bounds;
    UIEdgeInsets inset = view.textContainerInset;
    box.origin = CGPointMake(box.origin.x - inset.left, y - inset.top);
    NSLayoutManager *layout = view.layoutManager;
    NSRange glyphs = [layout glyphRangeForBoundingRect:box inTextContainer:view.textContainer];
    if (!glyphs.length || glyphs.location == NSNotFound) return CGRectNull;

    __block CGRect match = CGRectNull;
    [layout enumerateLineFragmentsForGlyphRange:glyphs usingBlock:
        ^(CGRect line, CGRect used, NSTextContainer *container, NSRange range, BOOL *stop) {
            if (CGRectIsEmpty(line) || CGRectGetMinY(line) < CGRectGetMinY(box) ||
                CGRectGetMaxY(line) > CGRectGetMaxY(box)) return;
            match = CGRectOffset(line, 0, inset.top);
            if (!last) *stop = YES;
        }];
    return match;
}

@implementation WDTextLayout

- (nullable instancetype)initWithParagraphs:(NSArray<NSDictionary<NSString *, id> *> *)paragraphs
                            expectedLength:(NSUInteger)expectedLength {
    self = [super init];
    if (!self) return nil;

    NSMutableString *joined = [NSMutableString string];
    for (NSUInteger i = 0; i < paragraphs.count; ++i) {
        NSDictionary<NSString *, id> *row = paragraphs[i];
        NSNumber *paragraphIndex = row[@"para_index"];
        NSNumber *offset = row[@"char_offset"];
        NSString *text = row[@"text"];
        if (![paragraphIndex isKindOfClass:[NSNumber class]] ||
            ![offset isKindOfClass:[NSNumber class]] ||
            ![text isKindOfClass:[NSString class]] || paragraphIndex.unsignedIntegerValue != i ||
            text.length == 0) return nil;

        if (i != 0) [joined appendString:@"\n"];
        if (offset.unsignedIntegerValue != joined.length || joined.length > expectedLength ||
            text.length > expectedLength - joined.length) return nil;
        [joined appendString:text];
    }
    if (joined.length != expectedLength) return nil;
    _text = [joined copy];
    return self;
}

- (NSRange)wordRangeAtPoint:(CGPoint)point inTextView:(UITextView *)textView {
    NSLayoutManager *layout = textView.layoutManager;
    NSTextContainer *container = textView.textContainer;
    if (self.text.length == 0 || layout.textStorage.length != self.text.length) return WDNoWord();

    // UITextView is a scroll view. locationInView: already includes its bounds origin.
    // Subtract the container inset exactly once (not the scroll offset or line-fragment padding).
    point.x -= textView.textContainerInset.left;
    point.y -= textView.textContainerInset.top;
    if (!isfinite(point.x) || !isfinite(point.y) || point.x < 0 || point.y < 0) return WDNoWord();

    NSUInteger glyph = [layout glyphIndexForPoint:point inTextContainer:container];
    if (glyph >= layout.numberOfGlyphs ||
        [layout textContainerForGlyphAtIndex:glyph effectiveRange:NULL] != container) return WDNoWord();

    // TextKit returns the nearest glyph even when a finger landed in the margins.
    CGRect ink = [layout boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:container];
    if (CGRectIsEmpty(ink) || !CGRectContainsPoint(ink, point)) return WDNoWord();
    return [self wordRangeAtUTF16Index:[layout characterIndexForGlyphAtIndex:glyph]];
}

- (NSRange)wordRangeAtUTF16Index:(NSUInteger)index {
    if (index >= self.text.length || WDSplitsSurrogate(self.text, index)) return WDNoWord();

    // Limit the lexical search to the touched paragraph. NSString's word boundaries
    // handle Unicode text without mixing UTF-8 bytes with TextKit's indices.
    NSRange paragraph = [self.text paragraphRangeForRange:NSMakeRange(index, 0)];
    __block NSRange result = WDNoWord();
    [self.text enumerateSubstringsInRange:paragraph
                                  options:NSStringEnumerationByWords | NSStringEnumerationSubstringNotRequired
                               usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
        (void)substring;
        (void)enclosing;
        if (NSLocationInRange(index, range)) {
            if (WDValidRange(self.text, range)) result = range;
            *stop = YES;
        } else if (range.location > index) {
            *stop = YES;
        }
    }];
    return result;
}

- (nullable NSString *)wordKeyForRange:(NSRange)range {
    if (!WDValidRange(self.text, range)) return nil;
    NSString *raw = [[self.text substringWithRange:range] precomposedStringWithCanonicalMapping];
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? [[trimmed lowercaseString] precomposedStringWithCanonicalMapping] : nil;
}

- (void)enumerateWordsUsingBlock:(void (^)(NSString *, NSRange))block {
    [self.text enumerateSubstringsInRange:NSMakeRange(0, self.text.length)
                                  options:NSStringEnumerationByWords | NSStringEnumerationSubstringNotRequired
                               usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
        (void)substring;
        (void)enclosing;
        (void)stop;
        NSString *key = [self wordKeyForRange:range];
        if (key) block(key, range);
    }];
}

- (CGFloat)pageOffsetInTextView:(UITextView *)textView forward:(BOOL)forward {
    CGFloat y = textView.contentOffset.y;
    CGFloat height = CGRectGetHeight(textView.bounds);
    if (!self.text.length || textView.textStorage.length != self.text.length ||
        CGRectIsEmpty(textView.bounds)) return y;

    // A restored anchor may have temporary bottom padding. Never page into
    // that padding, or snap backwards on a forward tap from an existing pad.
    CGFloat end = MAX(0, textView.contentSize.height - height);
    if (forward ? y >= end : y <= 0) return y;

    // Next: repeat the last whole line. Previous: the earliest line that
    // still leaves room for the current first whole line at the bottom.
    CGRect line = WDPageLine(textView, y, forward);
    if (!forward && !CGRectIsNull(line)) {
        CGFloat start = CGRectGetMaxY(line) - height;
        if (start <= 0) return 0;
        line = WDPageLine(textView, start, NO);
    }
    CGFloat target = CGRectIsNull(line) ? y : CGRectGetMinY(line);
    // An oversized line or a very short viewport must still make progress.
    if ((forward ? target - y : y - target) < 1)
        target = y + (forward ? height : -height) * 0.5;
    return MAX(0, MIN(target, end));
}

- (NSUInteger)firstVisibleUTF16IndexInTextView:(UITextView *)textView {
    if (self.text.length == 0 || textView.textStorage.length != self.text.length) return NSNotFound;
    UIEdgeInsets inset = textView.textContainerInset;
    CGRect visible = CGRectOffset(textView.bounds, -inset.left, -inset.top);
    NSRange glyphs = [textView.layoutManager glyphRangeForBoundingRect:visible
                                                       inTextContainer:textView.textContainer];
    if (glyphs.length == 0 || glyphs.location >= textView.layoutManager.numberOfGlyphs) return NSNotFound;
    NSUInteger index = [textView.layoutManager characterIndexForGlyphAtIndex:glyphs.location];
    return index < self.text.length && !WDSplitsSurrogate(self.text, index) ? index : NSNotFound;
}

- (void)revealUTF16Index:(NSUInteger)index inTextView:(UITextView *)textView {
    if (index >= self.text.length || textView.textStorage.length != self.text.length) return;
    NSRange range = [self.text rangeOfComposedCharacterSequenceAtIndex:index];
    [textView scrollRangeToVisible:range];
    NSLayoutManager *layout = textView.layoutManager;
    NSRange glyphs = [layout glyphRangeForCharacterRange:range actualCharacterRange:NULL];
    if (glyphs.length == 0 || glyphs.location >= layout.numberOfGlyphs) return;
    CGRect line = [layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
    CGFloat top = CGRectGetMinY(line);
    CGFloat maxOffset = MAX(0, textView.contentSize.height - CGRectGetHeight(textView.bounds));
    [textView setContentOffset:CGPointMake(0, MAX(0, MIN(top, maxOffset))) animated:NO];
}

@end
