#import <UIKit/UIKit.h>

// Shared by the preference editor and the reader. Invalid colors yield nil;
// palette reads always return a complete, validated palette.
UIColor *WDSettingsColor(NSString *hex);
NSArray<NSString *> *WDSettingsCustomPalette(BOOL vocab);
NSArray<NSString *> *WDSettingsPalette(BOOL vocab, NSInteger index);

@interface WDSettingsViewController : UIViewController
- (instancetype)initWithCatalogQueue:(NSOperationQueue *)queue onLibraryChanged:(void (^)(void))onLibraryChanged;

// The exchange card reuses the shelf's serial queue for catalog and import work.
@property (nonatomic, strong, readonly) NSOperationQueue *catalogQueue;
@property (nonatomic, copy, readonly) void (^onLibraryChanged)(void);
@property (nonatomic) BOOL exchangeBusy;
@property (nonatomic, weak) UILabel *exchangeStatus;
@property (nonatomic, weak) UILabel *vocabExchangeStatus;
@property (nonatomic, readonly) BOOL night;
@property (nonatomic, readonly) UIColor *ink;
@property (nonatomic, readonly) UIColor *secondary;
- (UIStackView *)addCard:(NSString *)title toStack:(UIStackView *)stack;
@end
