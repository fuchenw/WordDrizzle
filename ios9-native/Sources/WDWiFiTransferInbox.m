#import "WDWiFiTransferInbox.h"
#import "WDBookInbox.h"
#import "WDExchange.h"
#import "WDStorage.h"
#import <errno.h>
#import <sys/stat.h>
#import <unistd.h>

// Resolve only the app-provided roots. Never follow a link in a receiving
// directory or in an uploaded filename, even a dangling link or a sidecar.
static BOOL WDReceiveDirectory(NSURL *url, BOOL create) {
    NSString *path = url.path;
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length-1];
    const char *rep = path.fileSystemRepresentation;
    if (!url.isFileURL || !rep || !path.length) return NO;
    struct stat st;
    if (lstat(rep, &st) != 0) {
        if (!create || errno != ENOENT || mkdir(rep, 0700) || lstat(rep, &st)) return NO;
    }
    return S_ISDIR(st.st_mode);
}

static NSURL *WDReceiveFolder(NSString *subfolder) {
    NSURL *docs = [NSFileManager.defaultManager URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask
                                            appropriateForURL:nil create:YES error:NULL];
    if (!WDReceiveDirectory(docs, NO)) return nil;
    NSURL *library = [docs URLByAppendingPathComponent:@"WordDrizzle" isDirectory:YES];
    if (!WDReceiveDirectory(library, YES)) return nil;
    if (!subfolder) return library;
    NSURL *folder = [library URLByAppendingPathComponent:subfolder isDirectory:YES];
    return WDReceiveDirectory(folder, YES) ? folder : nil;
}

static BOOL WDReceiveNoSidecars(NSURL *url) {
    for (NSString *suffix in @[@"-journal", @"-wal", @"-shm"]) {
        const char *path = [url.path stringByAppendingString:suffix].fileSystemRepresentation;
        struct stat st;
        if (!path || lstat(path, &st) == 0 || errno != ENOENT) return NO;
    }
    return YES;
}

static BOOL WDSameUpload(NSURL *url, const struct stat *original, BOOL singleLink) {
    struct stat st;
    const char *path = url.path.fileSystemRepresentation;
    return path && !lstat(path, &st) && S_ISREG(st.st_mode) && (!singleLink || st.st_nlink == 1) &&
        st.st_ino == original->st_ino && st.st_dev == original->st_dev && st.st_size == original->st_size &&
        st.st_mtimespec.tv_sec == original->st_mtimespec.tv_sec &&
        st.st_mtimespec.tv_nsec == original->st_mtimespec.tv_nsec && (st.st_mode & 0777) == 0400;
}

static void WDRemoveUpload(NSURL *url, const struct stat *original) {
    if (WDSameUpload(url, original, NO)) unlink(url.path.fileSystemRepresentation);
}

@implementation WDWiFiTransferInbox {
    NSURL *_file;
    struct stat _identity;
    NSDictionary *_learningPlan;
}

- (instancetype)initWithTemporaryFile:(NSURL *)file name:(NSString *)name {
    if (!(self = [super init])) return nil;
    NSString *temporary = NSTemporaryDirectory();
    NSString *base = file.lastPathComponent.stringByDeletingPathExtension;
    NSString *ext = file.pathExtension;
    if (!temporary.length || !file.isFileURL || file.hasDirectoryPath || ![base hasPrefix:@"wdwifi-"] ||
        ![[NSUUID alloc] initWithUUIDString:[base substringFromIndex:7]] ||
        ![file.path isEqual:[temporary stringByAppendingPathComponent:file.lastPathComponent]] ||
        !file.path.fileSystemRepresentation || lstat(file.path.fileSystemRepresentation, &_identity) ||
        !S_ISREG(_identity.st_mode) || _identity.st_nlink != 1) return nil;
    _file = file;
    if (!name.length || [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 240 ||
        ![name isEqual:name.lastPathComponent] || [name hasPrefix:@"."] ||
        ![name isEqual:[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:"]].location != NSNotFound ||
        ![ext isEqual:name.pathExtension.lowercaseString]) return nil;
    _name = [name copy];
    BOOL isFrequency = [name isEqual:@"frequency.json"] || [name isEqual:@"coca20000.json"];
    _requiresConfirmation = [name isEqual:@"wordbook.yaml"] || [name isEqual:@"import.json"] || isFrequency;
    _dictionary = [ext isEqual:@"sqlite"];
    if (!_requiresConfirmation && !_dictionary && ![WDBookInbox acceptsDocumentURL:file]) return nil;
    off_t limit = isFrequency ? 32 : _requiresConfirmation ? 16 : (_dictionary || [ext isEqual:@"epub"]) ? 256 : 8;
    if (_identity.st_size <= 0 || _identity.st_size > limit * 1024 * 1024 ||
        (_identity.st_mode & 0777) != 0400) return nil;
    return self;
}

- (void)dealloc {
    if (_file) WDRemoveUpload(_file, &_identity);
}

- (NSDictionary *)previewLearningImportWithError:(NSError **)error {
    if(self.cancelled||![_name isEqual:@"import.json"]||!WDSameUpload(_file,&_identity,YES))return nil;
    _learningPlan=[WDExchange previewImportFromURL:_file error:error];
    if(self.cancelled||!WDSameUpload(_file,&_identity,YES))_learningPlan=nil;
    return _learningPlan;
}
- (NSString *)installConfirmed:(BOOL)confirmed changed:(BOOL *)changed {
    *changed = NO;
    if (self.cancelled || !WDSameUpload(_file, &_identity, YES)) return @"未导入，文件已失效。";
    if (_requiresConfirmation && !confirmed) return @"未确认，未合并。";
    if([_name isEqual:@"import.json"]){
        if(!_learningPlan)return @"未完成 V3 预览，未合并。";
        if(self.cancelled||!WDSameUpload(_file,&_identity,YES))return @"已取消。";
        NSError *error=nil;NSDictionary *result=[WDExchange applyImportPlan:_learningPlan error:&error];
        _learningPlan=nil;WDRemoveUpload(_file,&_identity);_file=nil;
        *changed=result!=nil;
        return result?[@"已合并，完整备份：" stringByAppendingString:result[@"backup"]]:(error.localizedDescription?:@"未合并。");
    }
    BOOL isFrequency = [_name isEqual:@"frequency.json"] || [_name isEqual:@"coca20000.json"];
    if (isFrequency) {
        if (self.cancelled || !WDSameUpload(_file, &_identity, YES)) return @"已取消。";
        NSError *error = nil;
        BOOL ok = [WDStorage installFrequencyJSONFromURL:_file error:&error];
        WDRemoveUpload(_file, &_identity);
        _file = nil;
        if (!ok) return error.localizedDescription ?: @"词频表格式无效，未更新。";
        *changed = YES;
        NSDictionary *status = [WDStorage frequencyTableStatus];
        NSNumber *count = status[@"count"];
        return [NSString stringWithFormat:@"已更新独立词频表（%@ 词）。", count ?: @0];
    }
    NSArray *before = nil;
    if (_dictionary) {
        if (![WDStorage validateWiFiDictionaryAtURL:_file])
            return @"仅支持转换好的 WDDI 词典，不接收书库或学习记录数据库。";
        before = [WDStorage dictionaryCatalog];
        if (before.count >= 16) return @"已有 16 本词典，未添加。";
    }
    NSString *subfolder = _requiresConfirmation ? nil : _dictionary ? @"dictionaries" : @"inbox";
    NSURL *folder = WDReceiveFolder(subfolder);
    NSURL *url = [folder URLByAppendingPathComponent:_name isDirectory:NO];
    if (!folder || ![url.URLByDeletingLastPathComponent.path isEqual:folder.path] ||
        ![url.lastPathComponent isEqual:_name] || !url.path.fileSystemRepresentation ||
        (_dictionary && (!WDReceiveNoSidecars(url) || !WDReceiveNoSidecars(_file))))
        return @"接收目录或文件名无效，未写入。";

    // Publish without replacement and retire the private staging link before
    // handing a single-link regular file to the existing importers.
    if (self.cancelled || !WDSameUpload(_file, &_identity, YES)) return @"已取消。";
    if (link(_file.path.fileSystemRepresentation, url.path.fileSystemRepresentation))
        return errno == EEXIST ? @"同名文件已存在，未覆盖。" : @"无法安全写入文件。";
    WDRemoveUpload(_file, &_identity);
    if (self.cancelled || !WDSameUpload(url, &_identity, YES)) {
        WDRemoveUpload(url, &_identity);
        return @"文件已失效或传输已关闭。";
    }
    _file = nil;
    if (_dictionary) {
        NSArray *after = [WDStorage dictionaryCatalog];
        NSString *key = [@"file:" stringByAppendingString:_name.precomposedStringWithCanonicalMapping];
        NSArray *keys = [after valueForKey:@"dictionaryID"];
        if (after.count == before.count + 1 && [keys containsObject:key] &&
            [[NSSet setWithArray:[before valueForKey:@"dictionaryID"]] isSubsetOfSet:[NSSet setWithArray:keys]] && WDReceiveNoSidecars(url)) {
            *changed = YES;
            return @"词典已添加，请在词典区选择。";
        }
        WDRemoveUpload(url, &_identity);
        return @"词典目录已满或无法验证，未添加。";
    }

    NSString *status;
    if (_requiresConfirmation) {
        NSError *error = nil;
        NSDictionary *result = [WDExchange importWordbookWithError:&error];
        *changed = result != nil;
        status = result ? [@"已合并，完整备份：" stringByAppendingString:result[@"backup"]] :
                          (error.localizedDescription ?: @"未合并，请检查格式与空间。");
    } else {
        NSUInteger count = 0;
        NSString *result = [WDBookInbox processURL:url progress:^(NSString *message) {} imported:&count];
        *changed = count > 0;
        status = *changed ? @"已入库。" : (result ?: @"未能导入图书。");
    }
    // Only transient Wi-Fi copies are removed, never pre-existing inputs.
    WDRemoveUpload(url, &_identity);
    return status;
}
@end
