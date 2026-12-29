#import <UIKit/UIKit.h>

// Shared iOS 9 navigation bar theme helpers (0 = paper, 1 = pure white, 2 = night).
NSInteger WDCurrentReaderTheme(void);
void WDApplyNavigationBarTheme(UINavigationBar * _Nullable bar, NSInteger theme);

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nullable, nonatomic, strong) UIWindow *window;
@end
