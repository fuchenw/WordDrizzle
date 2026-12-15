#import "AppDelegate.h"
#import "WDBenchLogger.h"
#import "WDBookshelfViewController.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    WDBookshelfViewController *shelf = [[WDBookshelfViewController alloc] init];
    window.rootViewController = [[UINavigationController alloc] initWithRootViewController:shelf];
    self.window = window;
    [window makeKeyAndVisible];
    [WDBenchLogger finishLaunch];
    return YES;
}

@end
