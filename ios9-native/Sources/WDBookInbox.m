#import "WDBookInbox.h"
#import "WDBookImporter.h"
#import <errno.h>
#import <limits.h>
#import <stdlib.h>
#import <sys/stat.h>

static BOOL WDInboxDirectory(NSURL *folder, BOOL create) {
    NSString *path = folder.path;
    // lstat("link/") would follow the link.
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    const char *bytes = path.fileSystemRepresentation;
    if (!folder.isFileURL || !path.length || !bytes) return NO;
    struct stat st;
    if (lstat(bytes, &st) != 0) {
        if (!create || errno != ENOENT ||
            ![[NSFileManager defaultManager] createDirectoryAtURL:folder withIntermediateDirectories:NO
                                                        attributes:nil error:NULL] || lstat(bytes, &st) != 0) return NO;
    }
    return S_ISDIR(st.st_mode);
}

static NSString *WDInboxStamp(NSURL *file) {
    struct stat st;
    const char *path = file.path.fileSystemRepresentation;
    if (!path || lstat(path, &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size <= 0) return nil;
    // Receipt keys do not store titles, paths, or book text. An ordinary edit
    // or replacement invalidates the stamp. Importer still checks the file.
    return [NSString stringWithFormat:@"%@:%@:%@:%@:%@:%@:%@", @(st.st_dev), @(st.st_ino), @(st.st_size),
        @(st.st_mtimespec.tv_sec), @(st.st_mtimespec.tv_nsec), @(st.st_ctimespec.tv_sec), @(st.st_ctimespec.tv_nsec)];
}

static BOOL WDInboxInstalled(NSURL *books, NSString *name) {
    if (![name isKindOfClass:NSString.class] || name.length != 71 || ![name hasSuffix:@".sqlite"]) return NO;
    if ([[name substringToIndex:64] rangeOfCharacterFromSet:
         [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location != NSNotFound)
        return NO;
    return WDInboxDirectory(books, NO) && WDInboxStamp([books URLByAppendingPathComponent:name isDirectory:NO]) != nil;
}

@implementation WDBookInbox

+ (BOOL)acceptsDocumentURL:(NSURL *)url {
    if (!url.isFileURL || url.query || url.fragment || url.user || url.password || url.port ||
        (url.host.length && ![url.host.lowercaseString isEqualToString:@"localhost"]) ||
        url.hasDirectoryPath || !url.lastPathComponent.length || [url.lastPathComponent hasPrefix:@"."]) return NO;
    return [@[@"epub", @"html", @"htm", @"md"] containsObject:url.pathExtension.lowercaseString];
}

+ (NSString *)processURL:(NSURL *)url progress:(void (^)(NSString *))progress imported:(NSUInteger *)count {
    *count = 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *documents = [fm URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask
                        appropriateForURL:nil create:YES error:NULL];
    char resolved[PATH_MAX];
    if (!WDInboxDirectory(documents, NO) || !realpath(documents.path.fileSystemRepresentation, resolved))
        return @"无法打开文稿目录。";
    NSURL *base = [NSURL fileURLWithFileSystemRepresentation:resolved isDirectory:YES relativeToURL:nil];
    NSURL *library = [base URLByAppendingPathComponent:@"WordDrizzle" isDirectory:YES];
    NSURL *inbox = [library URLByAppendingPathComponent:@"inbox" isDirectory:YES];
    NSURL *books = [library URLByAppendingPathComponent:@"books" isDirectory:YES];
    if (!WDInboxDirectory(library, YES) || !WDInboxDirectory(inbox, YES)) return @"无法打开图书收件箱。";

    // Keep the OS-level Inbox private: accept only the exact document the
    // system handed us. Never enumerate other files there or resolve a child.
    if (url) {
        if (![self acceptsDocumentURL:url]) return @"请使用 EPUB、HTML 或 Markdown 文件。";
        NSURL *parent = url.URLByDeletingLastPathComponent;
        BOOL known = NO;
        for (NSURL *root in @[documents, base]) {
            if ([parent.path isEqualToString:[root URLByAppendingPathComponent:@"Inbox" isDirectory:YES].path] ||
                [parent.path isEqualToString:[root URLByAppendingPathComponent:@"WordDrizzle/inbox" isDirectory:YES].path]) {
                known = YES;
                break;
            }
        }
        if (!known || !WDInboxDirectory(parent, NO)) return @"请从收件箱打开图书。";
    }

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *key = @"wd.inbox.completed";
    NSDictionary *saved = [defaults dictionaryForKey:key];
    NSMutableDictionary *receipts = [NSMutableDictionary dictionary];
    NSMutableArray *incoming = [NSMutableArray array];
    __block BOOL incomplete = NO;
    if (url) {
        [incoming addObject:url];
    } else {
        NSDirectoryEnumerator *files = [fm enumeratorAtURL:inbox includingPropertiesForKeys:@[]
            options:NSDirectoryEnumerationSkipsSubdirectoryDescendants | NSDirectoryEnumerationSkipsHiddenFiles
            errorHandler:^BOOL(NSURL *failed, NSError *error) { incomplete = YES; return NO; }];
        if (!files) return @"扫描图书收件箱失败。";
        NSUInteger scanned = 0;
        for (NSURL *file in files) {
            if (++scanned > 2048) { incomplete = YES; break; }
            if (![self acceptsDocumentURL:file]) continue;
            NSString *stamp = WDInboxStamp(file);
            if (!stamp) continue;
            if (WDInboxInstalled(books, saved[stamp])) {
                receipts[stamp] = saved[stamp];
            } else {
                [incoming addObject:file];
            }
        }
    }

    NSString *problem = nil;
    NSUInteger failures = 0;
    // Bound each serial pass so shelf actions are not starved by a large
    // incoming batch. Track failed file stamps instead of a shifting array
    // index so new or edited files are prioritized deterministically.
    NSString *failedKey = @"wd.inbox.failedStamps";
    NSUInteger maxFailedStamps = 512;
    NSMutableOrderedSet<NSString *> *failedStamps = [NSMutableOrderedSet orderedSet];
    NSArray *savedFailed = url ? nil : [defaults arrayForKey:failedKey];
    for (id item in savedFailed) {
        if ([item isKindOfClass:[NSString class]] && ((NSString *)item).length && failedStamps.count < maxFailedStamps)
            [failedStamps addObject:item];
    }
    NSMutableOrderedSet<NSString *> *nextFailed = [NSMutableOrderedSet orderedSet];
    NSArray<NSURL *> *queue = incoming;
    if (!url && incoming.count) {
        NSMutableArray<NSDictionary *> *fresh = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *retrying = [NSMutableArray array];
        for (NSURL *file in incoming) {
            NSString *stamp = WDInboxStamp(file);
            if (!stamp) continue;
            NSDictionary *entry = @{@"url": file, @"name": file.lastPathComponent ?: @"", @"stamp": stamp};
            if ([failedStamps containsObject:stamp]) {
                [nextFailed addObject:stamp];
                [retrying addObject:entry];
            } else {
                [fresh addObject:entry];
            }
        }
        NSComparator byName = ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSString *nameA = a[@"name"];
            NSString *nameB = b[@"name"];
            NSComparisonResult r = [nameA localizedCaseInsensitiveCompare:nameB];
            if (r != NSOrderedSame) return r;
            r = [nameA compare:nameB];
            if (r != NSOrderedSame) return r;
            NSString *stampA = a[@"stamp"];
            NSString *stampB = b[@"stamp"];
            return [stampA compare:stampB];
        };
        [fresh sortUsingComparator:byName];
        [retrying sortUsingComparator:byName];
        NSMutableArray<NSURL *> *ordered = [NSMutableArray arrayWithCapacity:fresh.count + retrying.count];
        for (NSDictionary *entry in fresh) [ordered addObject:entry[@"url"]];
        for (NSDictionary *entry in retrying) [ordered addObject:entry[@"url"]];
        queue = ordered;
    }
    NSUInteger attempts = MIN(queue.count, 16u);
    for (NSUInteger i = 0; i < attempts; ++i) {
        NSURL *source = queue[i];
        @autoreleasepool {
            NSString *stamp = WDInboxStamp(source);
            if (!stamp) { ++failures; continue; }
            NSString *name = source.lastPathComponent;
            if (progress) progress([@"正在导入 · " stringByAppendingString:name]);
            __block NSUInteger last = 0;
            NSError *error = nil;
            NSURL *output = [WDBookImporter importBookAtURL:source progress:^(NSUInteger done, NSUInteger total) {
                if (!total) return;
                NSUInteger percent = (NSUInteger)(100.0 * MIN(done, total) / total);
                if (percent < last + 5 && percent != 100) return;
                if (percent == last) return;
                last = percent;
                if (progress) progress([NSString stringWithFormat:@"正在导入 %@%% · %@", @(percent), name]);
            } error:&error];
            if (!output) {
                ++failures;
                if (!url) {
                    [nextFailed removeObject:stamp];
                    [nextFailed addObject:stamp];
                }
                if (!problem) problem = error.localizedDescription;
            } else {
                ++*count;
                if (!url) {
                    [nextFailed removeObject:stamp];
                    if ([stamp isEqualToString:WDInboxStamp(source)] && WDInboxInstalled(books, output.lastPathComponent))
                        receipts[stamp] = output.lastPathComponent;
                }
            }
        }
    }
    if (!url) {
        if (![receipts isEqualToDictionary:saved ?: @{}]) [defaults setObject:receipts forKey:key];
        while (nextFailed.count > maxFailedStamps) [nextFailed removeObjectAtIndex:0];
        if (nextFailed.count) [defaults setObject:nextFailed.array forKey:failedKey];
        else [defaults removeObjectForKey:failedKey];
        [defaults removeObjectForKey:@"wd.inbox.pendingOffset"];
    }
    if (attempts < queue.count) return [NSString stringWithFormat:@"已入库 %@ 本，失败 %@ 本；还有 %@ 本待处理，请刷新继续。",
        @(*count), @(failures), @(queue.count - attempts)];
    if (failures) return [NSString stringWithFormat:@"已入库 %@ 本，%@ 本未导入：%@",
        @(*count), @(failures), problem ?: @"请检查文件。"];
    if (incomplete) return @"收件箱扫描未完成，请检查目录或分批放入文件。";
    return *count ? [NSString stringWithFormat:@"已入库 %@ 本，原文件保留。", @(*count)] : nil;
}

@end
