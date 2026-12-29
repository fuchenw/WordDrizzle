#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WDBookshelfViewController : UIViewController
// Main-thread entry for iOS 9 Open In (copied document, never in place).
- (BOOL)enqueueIncomingBookURL:(NSURL *)url;
- (void)scanBookInbox;
@end

NS_ASSUME_NONNULL_END
