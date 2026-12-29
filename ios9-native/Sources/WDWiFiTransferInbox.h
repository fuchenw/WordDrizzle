#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Takes ownership of one completed, read-only server staging file. Discarding
// the object (including a declined sync) discards its unconsumed upload.
@interface WDWiFiTransferInbox : NSObject
- (nullable instancetype)initWithTemporaryFile:(NSURL *)file name:(NSString *)name;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) BOOL requiresConfirmation;
@property (nonatomic, readonly) BOOL dictionary;
@property (atomic) BOOL cancelled;
- (nullable NSDictionary *)previewLearningImportWithError:(NSError **)error;
// Run once on the shelf's serial catalog queue. Returns an on-device status.
- (NSString *)installConfirmed:(BOOL)confirmed changed:(BOOL *)changed;
@end

NS_ASSUME_NONNULL_END
