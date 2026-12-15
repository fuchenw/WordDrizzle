#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WDBenchLogger : NSObject
// Enable diagnostic logging only with WD_NATIVE_BENCH=1 at process launch.
// Entries contain only a fixed event name and elapsed milliseconds.
+ (NSTimeInterval)now;
+ (void)logEvent:(NSString *)event startedAt:(NSTimeInterval)startedAt;
+ (void)beginLaunch;
+ (void)finishLaunch;
@end

NS_ASSUME_NONNULL_END
