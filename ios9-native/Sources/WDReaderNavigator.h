#import <UIKit/UIKit.h>
@class WDStorage;

NS_ASSUME_NONNULL_BEGIN

// All offsets refer to the chapter source, never TextKit attachment indices.
// NSNotFound denotes a chapter selection rather than an exact-position jump.
typedef void (^WDReaderJump)(NSUInteger chapter, NSUInteger offset, NSString * _Nullable query);

@interface WDReaderNavigator : UIViewController
- (instancetype)initWithStorage:(WDStorage *)storage chapters:(NSArray<NSDictionary *> *)chapters
                        current:(NSUInteger)current offset:(NSUInteger)offset
                        search:(BOOL)search choose:(WDReaderJump)choose;
@end

NS_ASSUME_NONNULL_END
