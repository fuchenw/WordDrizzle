#import <UIKit/UIKit.h>

@class WDStorage;

NS_ASSUME_NONNULL_BEGIN

@interface WDReaderViewController : UIViewController

- (instancetype)initWithStorage:(WDStorage *)storage NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)name bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
