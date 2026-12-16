#import <Foundation/Foundation.h>
@class WDZipArchive;

// A single chapter lives only until its database rows have been written.
// Images have independent anchors: adding a cover never changes the book ID.
@interface WDImportChapter : NSObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic, strong) NSMutableArray<NSString *> *paragraphs;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *images; // ref, offset (UTF-16)
@end

@interface WDBookImportContent : NSObject
@property(nonatomic, readonly) NSString *title;
@property(nonatomic, readonly) NSString *author;
@property(nonatomic, readonly) NSString *cover;
@property(nonatomic, readonly) NSUInteger chapterCount;
+ (instancetype)contentAtURL:(NSURL *)source archive:(WDZipArchive *)archive;
- (WDImportChapter *)chapter:(NSUInteger)index;
@end
