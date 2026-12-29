#import "WDBenchLogger.h"
#import <dispatch/dispatch.h>

static NSTimeInterval launchStartedAt = -1;

static BOOL BenchEnabled(void) {
    static dispatch_once_t onceToken;
    static BOOL enabled;
    dispatch_once(&onceToken, ^{
        NSString *setting = [NSProcessInfo processInfo].environment[@"WD_NATIVE_BENCH"];
        enabled = [setting isEqualToString:@"1"];
    });
    return enabled;
}

@implementation WDBenchLogger

+ (NSTimeInterval)now {
    return BenchEnabled() ? [NSProcessInfo processInfo].systemUptime : -1;
}

+ (void)logEvent:(NSString *)event startedAt:(NSTimeInterval)startedAt {
    if (!BenchEnabled() || startedAt < 0) return;
    if (![event isEqualToString:@"rating"] && ![event isEqualToString:@"launch"] && ![event isEqualToString:@"lookup"] &&
        ![event isEqualToString:@"page"] && ![event isEqualToString:@"chapter"]) return;
    NSTimeInterval elapsed = [self now] - startedAt;
    if (elapsed >= 0) NSLog(@"[WordDrizzleBench] %@ %.3f ms", event, elapsed * 1000);
}

+ (void)beginLaunch {
    launchStartedAt = [self now];
}

+ (void)finishLaunch {
    [self logEvent:@"launch" startedAt:launchStartedAt];
    launchStartedAt = -1;
}

@end
