#import <UIKit/UIKit.h>

@class WDStorage;

NS_ASSUME_NONNULL_BEGIN

@interface WDImagePreviewViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onDismiss)(void);
// Show the reader thumbnail immediately; asynchronously replace it with a
// larger downsample (never the original) without resetting a zoom in progress.
- (instancetype)initWithImage:(UIImage *)image assetID:(NSString *)assetID storage:(WDStorage *)storage;
@end

NS_ASSUME_NONNULL_END
