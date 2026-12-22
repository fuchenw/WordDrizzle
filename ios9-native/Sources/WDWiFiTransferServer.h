#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Foreground, explicitly enabled, upload-only. Controls and callbacks are on
// main. The recipient owns deletion of each completed file after handoff.
@interface WDWiFiTransferServer : NSObject
@property (nonatomic) BOOL passwordless;
@property (nonatomic, readonly, copy, nullable) NSString *sessionPIN;
@property (nonatomic, readonly, copy, nullable) NSString *serverAddress;
@property (nonatomic, copy, nullable) void (^onUpload)(NSURL *temporaryFile, NSString *name);
@property (nonatomic, copy, nullable) void (^onStop)(void);
// Starts the foreground transfer session. Returns the base http://ip:port URL.
// In default mode, pair with sessionPIN (4 digits); in passwordless mode,
// sessionPIN is nil.
- (nullable NSURL *)startWithError:(NSError * _Nullable * _Nullable)error;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
