#import "AppDelegate.h"
#import "WDBenchLogger.h"
#import "WDBookshelfViewController.h"

// Pass the iOS 9 status bar decision to the currently visible child.
@interface WDNavigationController : UINavigationController
@end

@implementation WDNavigationController
- (UIViewController *)childViewControllerForStatusBarHidden {
    return self.topViewController;
}
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    WDBookshelfViewController *shelf = [[WDBookshelfViewController alloc] init];
    window.rootViewController = [[WDNavigationController alloc] initWithRootViewController:shelf];
    self.window = window;
    [window makeKeyAndVisible];
    [WDBenchLogger finishLaunch];
    return YES;
}

@end
