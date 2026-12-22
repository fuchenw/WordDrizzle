#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Read-only view of one chapter. All offsets are UTF-16, including one LF between rows.
@interface WDTextLayout : NSObject

@property (nonatomic, copy, readonly) NSString *text;

- (nullable instancetype)initWithParagraphs:(NSArray<NSDictionary<NSString *, id> *> *)paragraphs
                            expectedLength:(NSUInteger)expectedLength NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Only the display string has attachment characters. Tokenization, phrases and
/// the saved chapter always use the unchanged source string above.
- (NSAttributedString *)displayTextWithPlacements:(NSArray<NSDictionary *> *)placements;
- (NSRange)displayRangeForSourceRange:(NSRange)range;
- (NSRange)sourceRangeForDisplayRange:(NSRange)range;
- (NSUInteger)displayIndexForSourceIndex:(NSUInteger)index includingPictures:(BOOL)include;
/// Enumerate only visible, display-indexed placeholders; image decoding is the reader's job.
- (void)enumeratePicturesInTextView:(UITextView *)view
                         usingBlock:(void (^)(NSUInteger displayIndex, NSString *assetID, CGRect frame))block;

/// Point is in UITextView's own coordinates, as returned by locationInView:.
- (NSUInteger)characterIndexClosestToPoint:(CGPoint)point inTextView:(UITextView *)view;
- (nullable NSString *)normalizedPhraseKeyForRange:(NSRange)range;
- (NSRange)wordRangeAtPoint:(CGPoint)point inTextView:(UITextView *)textView;
- (NSRange)wordRangeAtUTF16Index:(NSUInteger)index;
- (nullable NSString *)wordKeyForRange:(NSRange)range;
- (void)enumerateWordsUsingBlock:(void (^)(NSString *wordKey, NSRange range))block;
/// Absolute vertical offset for a tap turn; leaves scrolling and UTF-16 persistence to the reader.
- (CGFloat)pageOffsetInTextView:(UITextView *)textView forward:(BOOL)forward;
/// In-memory display anchors preserve the exact picture on rotation; convert before saving.
- (NSUInteger)firstVisibleDisplayIndexInTextView:(UITextView *)textView;
- (void)revealDisplayIndex:(NSUInteger)index inTextView:(UITextView *)textView;

@end

NS_ASSUME_NONNULL_END
