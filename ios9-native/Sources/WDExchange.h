#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Synchronous. Use the shelf's serial worker, not the UIKit thread.
// Exchange files stay in the app’s WordDrizzle folder. Never exchange SQLite files.
@interface WDExchange : NSObject
// Default export and import backups always include the full v2 state.
+ (nullable NSURL *)exportWithError:(NSError * _Nullable * _Nullable)error;
// Version 1 is an explicit compatibility projection: no extensions or lookup counts.
+ (nullable NSURL *)exportVersion:(NSUInteger)version error:(NSError * _Nullable * _Nullable)error;
// Accepts both strict v1 and v2. Missing rows and tables never imply deletion.
// On success: conflicts, incomingWins, localWins, ties (counts), backup (basename).
+ (nullable NSDictionary *)importWithError:(NSError * _Nullable * _Nullable)error;
// Fixed basenames only; selection is explicit even when both files exist.
+ (NSArray<NSString *> *)availableImportFiles;
+ (nullable NSDictionary *)importWordbookWithError:(NSError * _Nullable * _Nullable)error;
// nil exports the entire vocabulary, including entries with no source book.
+ (nullable NSURL *)exportCSVForBookID:(nullable NSString *)bookID error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
