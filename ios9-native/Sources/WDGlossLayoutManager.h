#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Attach a short, single-line NSString to each complete word in NSTextStorage.
// No extra characters are inserted into the chapter or its saved UTF-16 offsets.
FOUNDATION_EXPORT NSString * const WDGlossAttributeName;

// Reserve ceil(glossFont.lineHeight) + 4 points after every body line, including
// paragraph breaks and the final line, independently of the visibility switch.
@interface WDGlossLayoutManager : NSLayoutManager
@property(nonatomic) BOOL showsGloss;
@property(nonatomic, strong) UIFont *glossFont;
@property(nonatomic, strong) UIColor *glossColor;
@end

NS_ASSUME_NONNULL_END
