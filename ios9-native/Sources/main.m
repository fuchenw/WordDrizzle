#import <UIKit/UIKit.h>
#import "AppDelegate.h"
#import "WDBenchLogger.h"

int main(int argc, char *argv[]) {
    @autoreleasepool {
        [WDBenchLogger beginLaunch];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
