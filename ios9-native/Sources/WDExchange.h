#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Synchronous. Use the shelf's serial worker, not the UIKit thread.
// Exchange files stay in the app’s WordDrizzle folder. Never exchange SQLite files.
@interface WDExchange : NSObject
// Only version 3 learning data. The immutable reviewed plan contains a baseline;
// apply rechecks it inside BEGIN IMMEDIATE and verifies the full SQLite backup.
+ (nullable NSURL *)exportWithError:(NSError **)error;
+ (nullable NSDictionary *)previewImportFromURL:(nullable NSURL *)url error:(NSError **)error;
+ (nullable NSDictionary *)applyImportPlan:(NSDictionary *)plan error:(NSError **)error;
// Fixed basenames only; selection is explicit even when both files exist.
+ (NSArray<NSString *> *)availableImportFiles;
+ (nullable NSDictionary *)importWordbookWithError:(NSError * _Nullable * _Nullable)error;
// Exports vocabulary ratings in Web-compatible "words:" YAML format.
+ (nullable NSURL *)exportWordbookYAMLWithError:(NSError * _Nullable * _Nullable)error;
// nil exports the entire vocabulary, including entries with no source book.
+ (nullable NSURL *)exportCSVForBookID:(nullable NSString *)bookID error:(NSError * _Nullable * _Nullable)error;
// Anki-friendly filtered CSV export. incremental uses Unix ms stored in wd.export.lastCsvAt.
+ (nullable NSURL *)exportCSVForBookID:(nullable NSString *)bookID
                          learningOnly:(BOOL)learningOnly
                          stubbornOnly:(BOOL)stubbornOnly
                           incremental:(BOOL)incremental
                                 error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
