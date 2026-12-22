#import "AppDelegate.h"
#import "WDBenchLogger.h"
#import "WDBookshelfViewController.h"

static UIColor *WDNavHexColor(unsigned rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

NSInteger WDCurrentReaderTheme(void) {
    NSInteger theme = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.reader.theme"];
    if (theme < 0 || theme > 2) return 0;
    return theme;
}

void WDApplyNavigationBarTheme(UINavigationBar * _Nullable bar, NSInteger theme) {
    if (!bar) return;
    UIBarStyle style = UIBarStyleDefault;
    UIColor *barTint = nil;
    UIColor *tint = nil;
    UIColor *titleColor = nil;
    if (theme == 2) {
        style = UIBarStyleBlack;
        barTint = WDNavHexColor(0x111827);
        tint = WDNavHexColor(0x93C5FD);
        titleColor = WDNavHexColor(0xF9FAFB);
    } else if (theme == 1) {
        style = UIBarStyleDefault;
        barTint = WDNavHexColor(0xFFFFFF);
        tint = WDNavHexColor(0x2563EB);
        titleColor = WDNavHexColor(0x111827);
    } else {
        style = UIBarStyleDefault;
        barTint = WDNavHexColor(0xF7F5EB);
        tint = WDNavHexColor(0x085954);
        titleColor = WDNavHexColor(0x1F2937);
    }
    bar.barStyle = style;
    bar.translucent = NO;
    bar.barTintColor = barTint;
    bar.backgroundColor = barTint;
    bar.tintColor = tint;
    bar.titleTextAttributes = @{ NSForegroundColorAttributeName: titleColor };
}

// Keep the iOS 9 status bar style and hidden state synchronized with theme and reader fullscreen.
@interface WDNavigationController : UINavigationController
@end

@implementation WDNavigationController
- (UIViewController *)childViewControllerForStatusBarHidden {
    return self.topViewController;
}

- (UIViewController *)childViewControllerForStatusBarStyle {
    return nil;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return WDCurrentReaderTheme() == 2 ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    WDApplyNavigationBarTheme(self.navigationBar, WDCurrentReaderTheme());
    [self setNeedsStatusBarAppearanceUpdate];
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
    NSInteger theme = WDCurrentReaderTheme();
    window.backgroundColor = WDNavHexColor(theme == 2 ? 0x111827 : (theme == 1 ? 0xFFFFFF : 0xF7F5EB));
    WDBookshelfViewController *shelf = [[WDBookshelfViewController alloc] init];
    WDNavigationController *nav = [[WDNavigationController alloc] initWithRootViewController:shelf];
    WDApplyNavigationBarTheme(nav.navigationBar, theme);
    window.rootViewController = nav;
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
