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

// A width-tracking spacer, never a full-size bitmap. Reserve a complete line so
// the preceding word's gloss and the following text retain their own baselines.
@interface WDPictureSpace : NSTextAttachment
@property(nonatomic, copy) NSString *assetID;
@property(nonatomic) NSUInteger sourceIndex;
@property(nonatomic) CGFloat aspect;
@end

@implementation WDPictureSpace
- (CGRect)attachmentBoundsForTextContainer:(NSTextContainer *)container proposedLineFragment:(CGRect)line
                           glyphPosition:(CGPoint)position characterIndex:(NSUInteger)index {
    CGFloat width = MAX(1, floor(container.size.width - 2 * container.lineFragmentPadding));
    return CGRectMake(0, 0, width, MAX(60, MIN(420, ceil(width / self.aspect))));
}
@end

@interface WDTextLayout ()
@property(nonatomic, copy) NSArray<WDPictureSpace *> *pictures;
@property(nonatomic, copy) NSIndexSet *picturePositions;
@end

@implementation WDTextLayout

- (NSAttributedString *)displayTextWithPlacements:(NSArray<NSDictionary *> *)placements {
    if (!placements.count) {
        self.pictures = @[];
        self.picturePositions = [NSIndexSet indexSet];
        return [[NSAttributedString alloc] initWithString:self.text];
    }
    NSMutableArray *pictures = [NSMutableArray array];
    NSMutableIndexSet *positions = [NSMutableIndexSet indexSet];
    NSMutableAttributedString *display = [[NSMutableAttributedString alloc] init];
    NSUInteger cursor = 0;
    for (NSDictionary *row in placements) {
        NSUInteger at = [row[@"char_offset"] unsignedIntegerValue];
        CGFloat width = [row[@"width"] doubleValue], height = [row[@"height"] doubleValue];
        if (at > self.text.length || !row[@"char_offset"] || ![row[@"asset_id"] length] ||
            !(width > 0 && height > 0) || WDSplitsSurrogate(self.text, at)) continue;
        // A placement in a word must not split the token (or a combining cluster)
        // across two lines. Shift only its spacer to the end of that word.
        if (at > cursor && at < self.text.length) {
            NSRange cluster = [self.text rangeOfComposedCharacterSequenceAtIndex:at];
            if (cluster.location < at) at = NSMaxRange(cluster);
            // Visit only the local word, never every preceding word of a
            // multi-megabyte chapter. Punctuation and CJK stay in place.
            NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
            if (at < self.text.length && ![space characterIsMember:[self.text characterAtIndex:at - 1]] &&
                ![space characterIsMember:[self.text characterAtIndex:at]]) {
                NSUInteger start = at - MIN(32, at);
                NSRange scan = [self.text rangeOfComposedCharacterSequencesForRange:
                    NSMakeRange(start, MIN(self.text.length - start, 160))];
                __block NSUInteger boundary = at;
                [self.text enumerateSubstringsInRange:scan
                    options:NSStringEnumerationByWords | NSStringEnumerationSubstringNotRequired
                    usingBlock:^(NSString *word, NSRange range, NSRange enclosing, BOOL *stop) {
                        if (NSMaxRange(range) <= at) return;
                        if (range.location < at) boundary = NSMaxRange(range);
                        *stop = YES;
                    }];
                at = boundary;
            }
        }
        at = MAX(cursor, at); // preserve ordinal order for repeated placements
        if (cursor < at)
            [display appendAttributedString:[[NSAttributedString alloc] initWithString:
                [self.text substringWithRange:NSMakeRange(cursor, at - cursor)]]];
        cursor = at;
        WDPictureSpace *picture = [[WDPictureSpace alloc] initWithData:nil ofType:nil];
        picture.sourceIndex = at;
        picture.assetID = row[@"asset_id"];
        picture.aspect = width / height;
        [pictures addObject:picture];
        [positions addIndex:display.length];
        [display appendAttributedString:[NSAttributedString attributedStringWithAttachment:picture]];
    }
    if (cursor < self.text.length)
        [display appendAttributedString:[[NSAttributedString alloc] initWithString:[self.text substringFromIndex:cursor]]];
    self.pictures = pictures;
    self.picturePositions = positions;
    return display;
}

// Equal source offsets are legal (e.g. a gallery). A saved reading position
// can include the gallery, but a word/annotation must start AFTER its spacers.
- (NSUInteger)displayIndexForSourceIndex:(NSUInteger)index includingPictures:(BOOL)include {
    if (index > self.text.length) return NSNotFound;
    NSUInteger lo = 0, hi = self.pictures.count;
    while (lo < hi) {
        NSUInteger mid = lo + (hi - lo) / 2;
        NSUInteger src = self.pictures[mid].sourceIndex;
        if (src < index || (src == index && !include)) lo = mid + 1;
        else hi = mid;
    }
    return index + lo;
}

- (NSRange)displayRangeForSourceRange:(NSRange)range {
    if (!self.pictures.count) return range;
    NSUInteger start = [self displayIndexForSourceIndex:range.location includingPictures:NO];
    NSUInteger end = [self displayIndexForSourceIndex:NSMaxRange(range) includingPictures:YES];
    return NSMakeRange(start, end > start ? end - start : 0);
}

- (NSRange)sourceRangeForDisplayRange:(NSRange)range {
    if (!self.pictures.count) return range;
    NSUInteger prior = [self.picturePositions countOfIndexesInRange:NSMakeRange(0, range.location)];
    NSUInteger within = [self.picturePositions countOfIndexesInRange:range];
    return NSMakeRange(range.location - prior, range.length - within);
}

- (void)enumeratePicturesInTextView:(UITextView *)view
                         usingBlock:(void (^)(NSUInteger, NSString *, CGRect))block {
    if (!self.pictures.count || view.textStorage.length != self.text.length + self.pictures.count) return;
    UIEdgeInsets inset = view.textContainerInset;
    NSLayoutManager *layout = view.layoutManager;
    CGRect viewport = CGRectOffset(view.bounds, -inset.left, -inset.top);
    NSRange glyphs = [layout glyphRangeForBoundingRect:viewport inTextContainer:view.textContainer];
    if (!glyphs.length || glyphs.location == NSNotFound) return;
    NSRange visible = [layout characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    [self.picturePositions enumerateIndexesInRange:visible options:0 usingBlock:^(NSUInteger index, BOOL *stop) {
        WDPictureSpace *picture = [view.textStorage attribute:NSAttachmentAttributeName atIndex:index effectiveRange:NULL];
        if (![picture isKindOfClass:[WDPictureSpace class]]) return;
        NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:index];
        if (!NSLocationInRange(glyph, glyphs)) return;
        CGRect line = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
        CGPoint position = [layout locationForGlyphAtIndex:glyph];
        CGRect slot = [picture attachmentBoundsForTextContainer:view.textContainer proposedLineFragment:line
                                                 glyphPosition:position characterIndex:index];
        CGFloat width = MIN(slot.size.width, MAX(44, ceil(slot.size.height * picture.aspect)));
        CGFloat x = inset.left + line.origin.x + position.x + (slot.size.width - width) / 2;
        CGFloat y = inset.top + line.origin.y + position.y - slot.size.height;
        CGRect frame = CGRectMake(floor(x), floor(y), width, slot.size.height);
        if (CGRectIntersectsRect(frame, view.bounds)) block(index, picture.assetID, frame);
    }];
}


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

- (NSUInteger)characterIndexClosestToPoint:(CGPoint)point inTextView:(UITextView *)view {
    NSLayoutManager *layout = view.layoutManager;
    if (!self.text.length || layout.textStorage.length != self.text.length + self.pictures.count ||
        !isfinite(point.x) || !isfinite(point.y)) return NSNotFound;
    point.x = MAX(0, point.x - view.textContainerInset.left);
    point.y = MAX(0, point.y - view.textContainerInset.top);
    NSUInteger glyph = [layout glyphIndexForPoint:point inTextContainer:view.textContainer];
    if (glyph >= layout.numberOfGlyphs) return NSNotFound;
    NSRange source = [self sourceRangeForDisplayRange:NSMakeRange([layout characterIndexForGlyphAtIndex:glyph], 1)];
    return source.length ? source.location : NSNotFound;
}

- (NSString *)normalizedPhraseKeyForRange:(NSRange)range {
    if (range.length > 512 || !WDValidRange(self.text, range)) return nil;
    NSString *raw = [self wordKeyForRange:range];
    for (NSUInteger i = 0; i < raw.length; i++) if (![raw characterAtIndex:i]) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [raw componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        if (part.length) [parts addObject:part];
    NSString *key = [parts componentsJoinedByString:@" "];
    return key.length && key.length <= 512 ? key : nil;
}

- (NSRange)wordRangeAtPoint:(CGPoint)point inTextView:(UITextView *)textView {
    NSLayoutManager *layout = textView.layoutManager;
    NSTextContainer *container = textView.textContainer;
    if (self.text.length == 0 || layout.textStorage.length != self.text.length + self.pictures.count) return WDNoWord();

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
    NSUInteger display = [layout characterIndexForGlyphAtIndex:glyph];
    NSRange source = [self sourceRangeForDisplayRange:NSMakeRange(display, 1)];
    return source.length ? [self wordRangeAtUTF16Index:source.location] : WDNoWord();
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
    if (!textView.textStorage.length || textView.textStorage.length != self.text.length + self.pictures.count ||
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

- (NSUInteger)firstVisibleDisplayIndexInTextView:(UITextView *)textView {
    if (!textView.textStorage.length || textView.textStorage.length != self.text.length + self.pictures.count) return NSNotFound;
    UIEdgeInsets inset = textView.textContainerInset;
    CGRect visible = CGRectOffset(textView.bounds, -inset.left, -inset.top);
    NSRange glyphs = [textView.layoutManager glyphRangeForBoundingRect:visible
                                                       inTextContainer:textView.textContainer];
    if (glyphs.length == 0 || glyphs.location >= textView.layoutManager.numberOfGlyphs) return NSNotFound;
    NSUInteger index = [textView.layoutManager characterIndexForGlyphAtIndex:glyphs.location];
    return index < textView.textStorage.length && !WDSplitsSurrogate(textView.textStorage.string, index) ? index : NSNotFound;
}

- (void)revealDisplayIndex:(NSUInteger)index inTextView:(UITextView *)textView {
    if (index >= textView.textStorage.length || textView.textStorage.length != self.text.length + self.pictures.count) return;
    NSRange range = [textView.textStorage.string rangeOfComposedCharacterSequenceAtIndex:index];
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
