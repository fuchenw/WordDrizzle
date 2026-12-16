#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WDBookImporter : NSObject
// Run on the serial catalog worker. Progress is delivered on that same worker.
// The returned URL points to a closed WDCT database. Never deletes the source.
+ (nullable NSURL *)importBookAtURL:(NSURL *)source
                           progress:(void (^ _Nullable)(NSUInteger completed, NSUInteger total))progress
                              error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
