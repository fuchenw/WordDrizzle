#import "AppDelegate.h"
#import "WDBenchLogger.h"
#import "WDReaderViewController.h"
#import "WDStorage.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    WDStorage *storage = [[WDStorage alloc] initWithError:NULL];
    if (storage) {
        WDReaderViewController *reader = [[WDReaderViewController alloc] initWithStorage:storage];
        window.rootViewController = [[UINavigationController alloc] initWithRootViewController:reader];
    } else {
        // Do not expose database paths or OS error details on the launch screen.
        UIViewController *fallback = [[UIViewController alloc] init];
        UILabel *message = [[UILabel alloc] initWithFrame:CGRectZero];
        message.backgroundColor = [UIColor whiteColor];
        message.text = @"无法打开 WordDrizzle 的本地数据库。\n请检查安装后重新打开应用。";
        message.textAlignment = NSTextAlignmentCenter;
        message.numberOfLines = 0;
        fallback.view = message;
        window.rootViewController = fallback;
    }
    self.window = window;
    [window makeKeyAndVisible];
    if (storage) [WDBenchLogger finishLaunch];
    return YES;
}

@end
