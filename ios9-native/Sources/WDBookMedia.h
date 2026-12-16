#import <UIKit/UIKit.h>

@class WDStorage;
NS_ASSUME_NONNULL_BEGIN

// Optional V4 illustration layer; never rewrites the underlying UTF-16 book text.
@interface WDBookMedia : NSObject

// On the reader's storage thread. Rows: asset_id, char_offset, ordinal, width, height.
// Metadata only. Text-only or unreadable books yield an empty array.
+ (NSArray<NSDictionary *> *)placementsInStorage:(WDStorage *)storage chapter:(NSInteger)chapter;

// Supply the visible longest edge in physical pixels (maximum 2048). Completion
// runs asynchronously on main unless cancelled. Check view identity before reuse.
+ (NSOperation *)loadAsset:(NSString *)assetID
                   storage:(WDStorage *)storage
              maxPixelSize:(NSUInteger)pixels
                completion:(void (^)(UIImage * _Nullable image))completion;
+ (NSOperation *)loadCoverForBook:(NSDictionary *)row
                    maxPixelSize:(NSUInteger)pixels
                      completion:(void (^)(UIImage * _Nullable image))completion;

@end

NS_ASSUME_NONNULL_END
