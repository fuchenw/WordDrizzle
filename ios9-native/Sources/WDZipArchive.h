#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A serial, read-only EPUB container. No archive name is ever a disk path.
// Supply decoded, relative, slash-separated entry names (not URLs).
@interface WDZipArchive : NSObject
+ (nullable instancetype)archiveWithURL:(NSURL *)url error:(NSError **)error;
- (BOOL)containsEntry:(NSString *)path;
- (nullable NSData *)dataForEntry:(NSString *)path maximumBytes:(NSUInteger)limit error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
