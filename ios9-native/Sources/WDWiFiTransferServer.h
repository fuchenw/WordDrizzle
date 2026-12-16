#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Foreground, explicitly enabled, upload-only. Controls and callbacks are on
// main. The recipient owns deletion of each completed file after handoff.
@interface WDWiFiTransferServer : NSObject
@property (nonatomic, copy, nullable) void (^onUpload)(NSURL *temporaryFile, NSString *name);
@property (nonatomic, copy, nullable) void (^onStop)(void);
// Display the entire returned URL, including its private session fragment.
- (nullable NSURL *)startWithError:(NSError * _Nullable * _Nullable)error;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
