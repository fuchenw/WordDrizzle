#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A main-thread reader over the bundled content and the app-private learning state.
@interface WDStorage : NSObject

@property(nonatomic, readonly, copy) NSString *title;
@property(nonatomic, readonly, copy) NSString *bookID;
@property(nonatomic, readonly) BOOL canSaveState;

- (nullable instancetype)initWithError:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// Results use the schema v1 column names; empty means no result or a read error.
- (NSArray<NSDictionary<NSString *, id> *> *)chapters;
- (NSArray<NSDictionary<NSString *, id> *> *)paragraphsForChapterID:(NSInteger)chapterID;
- (NSArray<NSDictionary<NSString *, id> *> *)definitionsForWord:(NSString *)word;

- (nullable NSString *)ratingForWord:(NSString *)word;
- (BOOL)saveRating:(NSString *)rating
           forWord:(NSString *)word
   contextSentence:(nullable NSString *)contextSentence
         chapterID:(NSInteger)chapterID
        charOffset:(NSUInteger)charOffset;
// The paragraph index is derived from the chapter-relative UTF-16 offset, not a screen page.
- (nullable NSDictionary<NSString *, id> *)readingProgress;
- (BOOL)saveReadingProgressForChapterID:(NSInteger)chapterID charOffset:(NSUInteger)charOffset;

@end

NS_ASSUME_NONNULL_END
