#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Synchronous. Use the shelf's serial worker, not the UIKit thread.
// Only JSON in the app's WordDrizzle folder is exchanged, never a SQLite file.
@interface WDExchange : NSObject
+ (nullable NSURL *)exportWithError:(NSError * _Nullable * _Nullable)error;
// On success: conflicts, incomingWins, localWins, ties (counts), backup (basename).
+ (nullable NSDictionary *)importWithError:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
