#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Read-only view of one chapter. All offsets are UTF-16, including one LF between rows.
@interface WDTextLayout : NSObject

@property (nonatomic, copy, readonly) NSString *text;

- (nullable instancetype)initWithParagraphs:(NSArray<NSDictionary<NSString *, id> *> *)paragraphs
                            expectedLength:(NSUInteger)expectedLength NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Point is in UITextView's own coordinates, as returned by locationInView:.
- (NSRange)wordRangeAtPoint:(CGPoint)point inTextView:(UITextView *)textView;
- (NSRange)wordRangeAtUTF16Index:(NSUInteger)index;
- (nullable NSString *)wordKeyForRange:(NSRange)range;
- (void)enumerateWordsUsingBlock:(void (^)(NSString *wordKey, NSRange range))block;
/// Absolute vertical offset for a tap turn; leaves scrolling and UTF-16 persistence to the reader.
- (CGFloat)pageOffsetInTextView:(UITextView *)textView forward:(BOOL)forward;
/// First visible UTF-16 anchor, not a page number or a scroll position.
- (NSUInteger)firstVisibleUTF16IndexInTextView:(UITextView *)textView;
- (void)revealUTF16Index:(NSUInteger)index inTextView:(UITextView *)textView;

@end

NS_ASSUME_NONNULL_END
