#import "WDBookMedia.h"
#import "WDStorage.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>

// Content-addressed assets keep the same v1 text ID even when illustrations
// change. Never let a replaced or corrupt file poison the thumbnail cache.
static BOOL WDMatchesAsset(NSData *data, NSString *assetID)
{
    if (data.length < 8 || assetID.length != 64) return NO;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    const char *hex = "0123456789abcdef";
    for (NSUInteger i = 0; i < sizeof(hash); ++i) {
        if ([assetID characterAtIndex:2*i] != hex[hash[i] >> 4] ||
            [assetID characterAtIndex:2*i+1] != hex[hash[i] & 15]) return NO;
    }
    return YES;
}

static UIImage *WDThumbnail(NSData *data, NSUInteger pixels)
{
    // The SQL metadata cannot be trusted to bound decoded dimensions. Check
    // the actual raster header without decoding a full-size source image.
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceShouldCache:@NO};
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
                                                         (__bridge CFDictionaryRef)options);
    if (!source) return nil;
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    UIImage *result = nil;
    if (([type isEqual:@"public.jpeg"] || [type isEqual:@"public.png"] ||
        [type isEqual:@"com.compuserve.gif"]) && CGImageSourceGetCount(source)) {
        NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0,
                                                              (__bridge CFDictionaryRef)options));
        NSUInteger width = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        NSUInteger height = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        if (width && height && width <= 32768 && height <= 32768 && width * height <= 80000000) {
            NSDictionary *thumbnail = @{
                (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
                (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES,
                (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(pixels)
            };
            CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                                                 (__bridge CFDictionaryRef)thumbnail);
            if (image) {
                if (CGImageGetWidth(image) <= pixels && CGImageGetHeight(image) <= pixels)
                    result = [UIImage imageWithCGImage:image];
                CGImageRelease(image);
            }
        }
    }
    CFRelease(source);
    return result;
}

@implementation WDBookMedia

static NSOperationQueue *WDImageQueue;
static NSCache *WDThumbnails;
static NSMutableOrderedSet<NSString *> *WDRecency;

static NSUInteger WDImageCost(UIImage *image)
{
    return CGImageGetBytesPerRow(image.CGImage) * CGImageGetHeight(image.CGImage);
}

// NSCache may discard objects under pressure in any order. Keep only keys for
// LRU, trimming before insertion so explicit budget evictions are oldest-first.
// All recency changes run on the serial worker; keys never retain image data.
static void WDRemember(NSString *key, UIImage *image)
{
    NSUInteger cost = WDImageCost(image);
    if (cost > WDThumbnails.totalCostLimit) return;
    NSUInteger used = cost, count = 1;
    for (NSUInteger index = WDRecency.count; index > 0; --index) {
        NSString *olderKey = WDRecency[index - 1];
        UIImage *older = [WDThumbnails objectForKey:olderKey];
        if (older) { used += WDImageCost(older); ++count; }
        if (!older || used > WDThumbnails.totalCostLimit || count > WDThumbnails.countLimit) {
            [WDRecency removeObjectAtIndex:index - 1];
            [WDThumbnails removeObjectForKey:olderKey];
        }
    }
    [WDRecency addObject:key];
    [WDThumbnails setObject:image forKey:key cost:cost];
}

+ (void)initialize
{
    if (self != WDBookMedia.class) return;
    // Bound transient compressed data and decoder memory to a single job.
    WDImageQueue = [NSOperationQueue new];
    WDImageQueue.maxConcurrentOperationCount = 1;
    WDThumbnails = [NSCache new];
    WDRecency = [NSMutableOrderedSet orderedSet];
    WDThumbnails.countLimit = 64;
    WDThumbnails.totalCostLimit = 24 * 1024 * 1024;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(clearThumbnails:)
        name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
}

+ (void)clearThumbnails:(NSNotification *)notification
{
    [WDThumbnails removeAllObjects];
    // Mutate WDRecency solely on WDImageQueue to preserve single-thread access.
    [WDImageQueue addOperationWithBlock:^{
        for (NSUInteger index = WDRecency.count; index > 0; --index) {
            NSString *key = WDRecency[index - 1];
            if (![WDThumbnails objectForKey:key]) {
                [WDRecency removeObjectAtIndex:index - 1];
            }
        }
    }];
}

+ (NSArray<NSDictionary *> *)placementsInStorage:(WDStorage *)storage chapter:(NSInteger)chapter
{
    return [storage assetPlacementsForChapterID:chapter];
}

+ (NSOperation *)enqueueAsset:(NSString *)assetID
                       bookID:(NSString *)bookID
                      bookURL:(NSURL *)bookURL
                 maxPixelSize:(NSUInteger)pixels
                   completion:(void (^)(UIImage *))completion
{
    NSUInteger edge = MIN(MAX(pixels, 1), 2048);
    NSBlockOperation *operation = [NSBlockOperation new];
    __weak NSOperation *weakOperation = operation;
    [operation addExecutionBlock:^{
        @autoreleasepool {
            NSOperation *task = weakOperation;
            if (!task || task.cancelled) return;
            UIImage *image = nil;
            if ([assetID isKindOfClass:NSString.class] && assetID.length == 64 &&
                [bookID isKindOfClass:NSString.class] && bookID.length == 64 &&
                [bookURL isKindOfClass:NSURL.class]) {
                NSString *key = [NSString stringWithFormat:@"%@:%@:%@", bookID, assetID, @(edge)];
                image = [WDThumbnails objectForKey:key];
                if (image) {
                    [WDRecency removeObject:key];
                    [WDRecency addObject:key];
                } else {
                    NSData *bytes = [WDStorage assetDataWithID:assetID bookID:bookID bookURL:bookURL];
                    if (!task.cancelled && WDMatchesAsset(bytes, assetID)) image = WDThumbnail(bytes, edge);
                    if (image && !task.cancelled) WDRemember(key, image);
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!task.cancelled && completion) completion(image);
            });
        }
    }];
    [WDImageQueue addOperation:operation];
    return operation;
}

+ (NSOperation *)loadAsset:(NSString *)assetID storage:(WDStorage *)storage
              maxPixelSize:(NSUInteger)pixels completion:(void (^)(UIImage *))completion
{
    // Capture immutable identity only; no storage instance or SQLite handle
    // passes from the reader thread to the worker.
    return [self enqueueAsset:[assetID copy] bookID:storage.bookID bookURL:storage.bookURL
                 maxPixelSize:pixels completion:completion];
}

+ (NSOperation *)loadCoverForBook:(NSDictionary *)row maxPixelSize:(NSUInteger)pixels
                      completion:(void (^)(UIImage *))completion
{
    return [self enqueueAsset:row[@"coverAssetID"] bookID:row[@"bookID"] bookURL:row[@"bookURL"]
                 maxPixelSize:pixels completion:completion];
}

@end
