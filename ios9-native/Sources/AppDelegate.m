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

@interface AppDelegate ()
@property (nonatomic, weak) WDBookshelfViewController *shelf;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    WDBookshelfViewController *shelf = [[WDBookshelfViewController alloc] init];
    window.rootViewController = [[WDNavigationController alloc] initWithRootViewController:shelf];
    self.shelf = shelf;
    self.window = window;
    [window makeKeyAndVisible];
    [WDBenchLogger finishLaunch];
    // iOS delivers launchOptions' URL to openURL:options: after launch.
    return YES;
}

- (BOOL)application:(UIApplication *)app openURL:(NSURL *)url options:(NSDictionary<NSString *, id> *)options {
    return [self.shelf enqueueIncomingBookURL:url];
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    [self.shelf scanBookInbox];
}

@end
