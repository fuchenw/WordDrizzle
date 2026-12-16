#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Run import on the shelf serial queue. nil URL scans the app's own inbox;
// a supplied URL is limited to an iOS Open In copy or that same inbox.
@interface WDBookInbox : NSObject
+ (BOOL)acceptsDocumentURL:(NSURL *)url;
+ (nullable NSString *)processURL:(nullable NSURL *)url
                         progress:(void (^)(NSString *message))progress
                         imported:(NSUInteger *)count;
@end

NS_ASSUME_NONNULL_END
