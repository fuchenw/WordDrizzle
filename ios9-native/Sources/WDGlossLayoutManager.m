#import "WDGlossLayoutManager.h"
#import <math.h>

NSString * const WDGlossAttributeName = @"WordDrizzle.Gloss";

@interface WDGlossLayoutManager ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSValue *> *sizeCache;
@end

@implementation WDGlossLayoutManager

- (instancetype)init {
    self = [super init];
    if (self) {
        _showsGloss = YES;
        _glossFont = [UIFont systemFontOfSize:12];
        _glossColor = [UIColor darkGrayColor];
        _sizeCache = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)refreshGlossDisplay {
    NSUInteger length = self.textStorage.length;
    if (length) [self invalidateDisplayForCharacterRange:NSMakeRange(0, length)];
}

- (void)setShowsGloss:(BOOL)showsGloss {
    if (_showsGloss == showsGloss) return;
    _showsGloss = showsGloss;
    [self refreshGlossDisplay];
}

- (void)setGlossFont:(UIFont *)glossFont {
    if (!glossFont || [_glossFont isEqual:glossFont]) return;
    _glossFont = glossFont;
    [self.sizeCache removeAllObjects];
    [self refreshGlossDisplay];
}

- (void)setGlossColor:(UIColor *)glossColor {
    if (!glossColor || [_glossColor isEqual:glossColor]) return;
    _glossColor = glossColor;
    [self refreshGlossDisplay];
}

- (void)drawGlyphsForGlyphRange:(NSRange)glyphsToShow atPoint:(CGPoint)origin {
    [super drawGlyphsForGlyphRange:glyphsToShow atPoint:origin];
    CGContextRef context = UIGraphicsGetCurrentContext();
    NSTextStorage *storage = self.textStorage;
    if (!self.showsGloss || !context || !storage.length || !glyphsToShow.length ||
        glyphsToShow.location == NSNotFound || !self.glossFont || !self.glossColor) return;

    NSDictionary *style = @{NSFontAttributeName: self.glossFont,
                            NSForegroundColorAttributeName: self.glossColor};
    CGRect clip = CGContextGetClipBoundingBox(context);
    // A tile or rating edit can dirty just part of a line. Reconstruct placement
    // from its first word, including off-clip winners, never from the tile edge.
    NSUInteger cursor = glyphsToShow.location;
    while (cursor < NSMaxRange(glyphsToShow)) {
        NSRange line;
        CGRect fragment = [self lineFragmentRectForGlyphAtIndex:cursor effectiveRange:&line];
        if (!line.length || !NSLocationInRange(cursor, line)) break;
        cursor = NSMaxRange(line);
        NSTextContainer *container = [self textContainerForGlyphAtIndex:line.location effectiveRange:NULL];
        if (!container || CGRectIsEmpty(fragment)) continue;
        NSRange chars = [self characterRangeForGlyphRange:line actualGlyphRange:NULL];
        if (!chars.length || chars.location >= storage.length || chars.length > storage.length - chars.location) continue;

        // Look one unit beyond each edge solely to detect an attribute split
        // across a wrap. Never draw a translation for half a word or ligature.
        NSUInteger start = chars.location ? chars.location - 1 : 0;
        NSUInteger end = NSMaxRange(chars);
        CGFloat bottom = CGRectGetMaxY(fragment);
        // Paragraph spacing can lie between line fragments. Consult the next
        // already laid-out fragment without forcing layout beyond this draw.
        if (end < storage.length && cursor < self.firstUnlaidGlyphIndex) {
            NSTextContainer *nextContainer = [self textContainerForGlyphAtIndex:cursor
                                                               effectiveRange:NULL
                                                       withoutAdditionalLayout:YES];
            CGRect next = [self lineFragmentRectForGlyphAtIndex:cursor effectiveRange:NULL
                                        withoutAdditionalLayout:YES];
            if (nextContainer == container && !CGRectIsEmpty(next) &&
                CGRectGetMinY(next) > CGRectGetMinY(fragment)) bottom = CGRectGetMinY(next);
        }
        NSRange search = NSMakeRange(start, end - start + (end < storage.length ? 1 : 0));
        CGFloat minX = CGRectGetMinX(fragment) + container.lineFragmentPadding;
        CGFloat maxX = CGRectGetMaxX(fragment) - container.lineFragmentPadding;
        CGFloat nextX = minX;
        for (NSUInteger pos = chars.location; pos < end; ) {
            NSRange word;
            NSString *label = [storage attribute:WDGlossAttributeName atIndex:pos
                           longestEffectiveRange:&word inRange:search];
            if (!word.length || !NSLocationInRange(pos, word)) break;
            pos = NSMaxRange(word);
            if (word.location < chars.location || pos > end ||
                ![label isKindOfClass:[NSString class]] || !label.length || label.length > 64 ||
                [label rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) continue;
            NSRange actual;
            NSRange glyphs = [self glyphRangeForCharacterRange:word actualCharacterRange:&actual];
            if (!NSEqualRanges(word, actual) || !glyphs.length || glyphs.location < line.location ||
                NSMaxRange(glyphs) > cursor) continue;
            CGRect bounds = [self boundingRectForGlyphRange:glyphs inTextContainer:container];
            if (CGRectIsEmpty(bounds)) continue;

            // The glyph bounding box can include line spacing. Use the body
            // baseline and descender rather than drawing below that whole box.
            UIFont *font = [storage attribute:NSFontAttributeName atIndex:word.location effectiveRange:NULL];
            if (!font) continue;
            CGFloat baseline = CGRectGetMinY(fragment) + [self locationForGlyphAtIndex:glyphs.location].y;
            CGFloat y = ceil(baseline - font.descender + 1);
            CGSize size;
            NSValue *cachedSize = self.sizeCache[label];
            if (cachedSize) {
                size = [cachedSize CGSizeValue];
            } else {
                size = [label sizeWithAttributes:style];
                if (self.sizeCache.count >= 1024) [self.sizeCache removeAllObjects];
                self.sizeCache[label] = [NSValue valueWithCGSize:size];
            }
            CGFloat width = ceil(size.width), height = ceil(size.height);
            CGFloat x = CGRectGetMidX(bounds) - width * 0.5;
            if (x < minX && nextX == minX) x = minX;
            if (width <= 0 || height <= 0 || x < nextX || x + width > maxX) continue;
            // The last fragment can omit trailing spacing; its inset is reserved
            // by the reader. Otherwise never intrude into the following line.
            if (end < storage.length && y + height > bottom) continue;
            nextX = x + width + 4;
            CGRect box = CGRectMake(origin.x + x, origin.y + y, width, height);
            if (CGRectIntersectsRect(clip, box)) [label drawAtPoint:box.origin withAttributes:style];
        }
    }
}

@end
