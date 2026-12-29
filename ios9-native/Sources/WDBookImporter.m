#import "WDBookImporter.h"
#import "WDBookImportContent.h"
#import "WDStorage.h"
#import "WDZipArchive.h"
#import <CommonCrypto/CommonDigest.h>
#import <sqlite3.h>
#import <limits.h>
#import <sys/stat.h>
#import <errno.h>
#import <unistd.h>
#import <stdlib.h>

static NSURL *WDImportError(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"WordDrizzle.Import" code:1
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return nil;
}

static BOOL WDDirectoryOK(NSURL *url, BOOL create) {
    NSString *path = url.path;
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length-1];
    const char *name = path.fileSystemRepresentation;
    struct stat st;
    if (!url.isFileURL || !name) return NO;
    if (lstat(name,&st) != 0) {
        if (!create || errno != ENOENT || mkdir(name,0700) != 0 || lstat(name,&st) != 0) return NO;
    }
    return S_ISDIR(st.st_mode);
}

static NSURL *WDImportFolder(NSURL *source, BOOL epub) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *docs = [fm URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:NULL];
    char path[PATH_MAX];
    if (!WDDirectoryOK(docs,NO) || !realpath(docs.path.fileSystemRepresentation,path)) return nil;
    NSURL *base = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    NSURL *library = [base URLByAppendingPathComponent:@"WordDrizzle" isDirectory:YES];
    NSURL *books = [library URLByAppendingPathComponent:@"books" isDirectory:YES];
    NSURL *parent = source.URLByDeletingLastPathComponent;
    if (!WDDirectoryOK(library,YES) || !WDDirectoryOK(parent,NO) ||
        !realpath(parent.path.fileSystemRepresentation,path)) return nil;
    NSURL *realParent = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    if (![realParent.path isEqual:[library URLByAppendingPathComponent:@"inbox" isDirectory:YES].path] &&
        ![realParent.path isEqual:[base URLByAppendingPathComponent:@"Inbox" isDirectory:YES].path]) return nil;
    struct stat st;
    const char *input = source.path.fileSystemRepresentation;
    if (!input || lstat(input,&st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 ||
        st.st_size <= 0 || st.st_size > (epub ? 256 : 16)*1024*1024) return nil;
    return WDDirectoryOK(books,YES) ? books : nil;
}

// Keep v1 content tables byte-for-column compatible. Media never changes
// chapter length, paragraph indices, token offsets, or the book identity.
static const char WDImportSchema[] =
    "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA cache_size=-2048;"
    "BEGIN IMMEDIATE; PRAGMA application_id=1464091476; PRAGMA user_version=1;"
    "CREATE TABLE meta(key TEXT PRIMARY KEY NOT NULL,value TEXT NOT NULL);"
    "CREATE TABLE chapters(chapter_index INTEGER PRIMARY KEY,title TEXT NOT NULL,char_count INTEGER NOT NULL);"
    "CREATE TABLE paragraphs(chapter_index INTEGER NOT NULL REFERENCES chapters(chapter_index),"
    "para_index INTEGER NOT NULL,char_offset INTEGER NOT NULL,text TEXT NOT NULL,PRIMARY KEY(chapter_index,para_index));"
    "CREATE UNIQUE INDEX paragraph_offset ON paragraphs(chapter_index,char_offset);"
    "CREATE TABLE dictionary(headword TEXT PRIMARY KEY NOT NULL,lemma TEXT NOT NULL,freq_rank INTEGER,"
    "brief_zh TEXT NOT NULL,detail_json TEXT NOT NULL);"
    "CREATE INDEX dictionary_lemma ON dictionary(lemma);"
    "CREATE TABLE assets(asset_id TEXT PRIMARY KEY NOT NULL,mime_type TEXT NOT NULL,width INTEGER NOT NULL,"
    "height INTEGER NOT NULL,data BLOB NOT NULL);"
    "CREATE TABLE asset_placements(chapter_index INTEGER NOT NULL,char_offset INTEGER NOT NULL,"
    "ordinal INTEGER NOT NULL,asset_id TEXT NOT NULL,PRIMARY KEY(chapter_index,char_offset,ordinal));";

static BOOL WDWrite(sqlite3 *db, const char *sql, NSArray *values) {
    sqlite3_stmt *stmt = NULL;
    BOOL ok = sqlite3_prepare_v2(db,sql,-1,&stmt,NULL) == SQLITE_OK;
    int i = 1;
    for (id v in values) {
        if (!ok) break;
        if ([v isKindOfClass:NSString.class]) {
            const char *s = [v UTF8String];
            ok = s && sqlite3_bind_text(stmt,i++,s,-1,SQLITE_TRANSIENT) == SQLITE_OK;
        } else if ([v isKindOfClass:NSData.class]) {
            ok = sqlite3_bind_blob(stmt,i++,[v bytes],(int)[v length],SQLITE_TRANSIENT) == SQLITE_OK;
        } else ok = sqlite3_bind_int64(stmt,i++,[v longLongValue]) == SQLITE_OK;
    }
    ok = ok && sqlite3_step(stmt) == SQLITE_DONE;
    return sqlite3_finalize(stmt) == SQLITE_OK && ok;
}

static NSString *WDHex(const unsigned char *bytes) {
    static const char digits[] = "0123456789abcdef";
    char out[65];
    for (NSUInteger i = 0; i < 32; ++i) {
        out[i*2] = digits[bytes[i] >> 4];
        out[i*2+1] = digits[bytes[i] & 15];
    }
    out[64] = 0;
    return [NSString stringWithUTF8String:out];
}

// Stream compact JSON, matching JSON.stringify rather than NSJSONSerialization:
// URLs keep unescaped slashes and U+2028/U+2029 stay literal in UTF-8.
static BOOL WDHashParagraph(CC_SHA256_CTX *ctx, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return NO;
    const uint8_t *p = data.bytes;
    CC_SHA256_Update(ctx,"\"",1);
    NSUInteger start = 0;
    for (NSUInteger i = 0; i < data.length; ++i) {
        uint8_t ch = p[i];
        if (ch >= 32 && ch != '"' && ch != '\\') continue;
        if (i > start) CC_SHA256_Update(ctx,p+start,(CC_LONG)(i-start));
        const char *escape = NULL;
        switch (ch) {
            case 0: return NO;
            case '"': escape = "\\\""; break;
            case '\\': escape = "\\\\"; break;
            case '\b': escape = "\\b"; break;
            case '\f': escape = "\\f"; break;
            case '\n': escape = "\\n"; break;
            case '\r': escape = "\\r"; break;
            case '\t': escape = "\\t"; break;
        }
        if (escape) CC_SHA256_Update(ctx,escape,2);
        else {
            const char *hex = "0123456789abcdef";
            char seq[] = {'\\','u','0','0',hex[ch>>4],hex[ch&15]};
            CC_SHA256_Update(ctx,seq,6);
        }
        start = i+1;
    }
    if (start < data.length) CC_SHA256_Update(ctx,p+start,(CC_LONG)(data.length-start));
    CC_SHA256_Update(ctx,"\"",1);
    return YES;
}

static uint32_t WDBig16(const uint8_t *p) { return ((uint32_t)p[0]<<8) | p[1]; }
static uint32_t WDBig32(const uint8_t *p) { return WDBig16(p)<<16 | WDBig16(p+2); }

// Inspect only raster headers; never decode pixels in the import worker.
static NSString *WDRaster(NSData *data, uint32_t *w, uint32_t *h) {
    const uint8_t *p = data.bytes;
    NSUInteger n = data.length;
    if (n >= 33 && WDBig32(p) == 0x89504e47 && WDBig32(p+4) == 0x0d0a1a0a &&
        WDBig32(p+8) == 13 && WDBig32(p+12) == 0x49484452) {
        *w = WDBig32(p+16); *h = WDBig32(p+20);
        return @"image/png";
    }
    if (n >= 13 && WDBig32(p) == 0x47494638 && (p[4] == '7' || p[4] == '9') && p[5] == 'a') {
        *w = p[6] | (p[7]<<8); *h = p[8] | (p[9]<<8);
        return @"image/gif";
    }
    if (n < 12 || WDBig16(p) != 0xffd8) return nil;
    for (NSUInteger i = 2; i+3 < n && p[i] == 0xff;) {
        while (i < n && p[i] == 0xff) ++i;
        if (i+2 >= n) break;
        unsigned code = p[i++];
        if (code == 0xda || code == 0xd9) break;
        if (code == 1 || (code >= 0xd0 && code <= 0xd7)) continue;
        NSUInteger len = WDBig16(p+i);
        if (len < 2 || len > n-i) break;
        if (code >= 0xc0 && code <= 0xcf && code != 0xc4 && code != 0xc8 && code != 0xcc && len >= 8) {
            *w = WDBig16(p+i+5); *h = WDBig16(p+i+3);
            return @"image/jpeg";
        }
        i += len;
    }
    return nil;
}

@interface WDBookWriter : NSObject
@property(nonatomic) sqlite3 *db;
@property(nonatomic,strong) WDZipArchive *zip;
@property(nonatomic,strong) NSMutableDictionary *imageIDs;
@property(nonatomic,copy) NSString *cover, *mediaIdentity;
@property(nonatomic) NSUInteger bytes, placements;
@end

@implementation WDBookWriter {
    CC_SHA256_CTX _mediaHash;
}
- (BOOL)storeImage:(NSString *)ref chapter:(NSInteger)chapter offset:(NSUInteger)offset {
    if (!ref.length) return YES;
    if (++_placements > 12000) return NO;
    BOOL embedded = [ref hasPrefix:@"data:image/"];
    NSString *asset = embedded ? nil : _imageIDs[ref];
    if (!asset) {
        NSData *data;
        if (embedded) {
            NSRange comma = [ref rangeOfString:@","];
            if (comma.location == NSNotFound || comma.location > 64 || ref.length > 16*1024*1024 ||
                ![[ref substringToIndex:comma.location] hasSuffix:@";base64"]) return YES;
            NSString *payload = [ref substringFromIndex:NSMaxRange(comma)];
            NSCharacterSet *asciiSpace = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n"];
            if ([payload rangeOfCharacterFromSet:asciiSpace].location != NSNotFound) {
                NSMutableString *clean = [payload mutableCopy];
                [clean replaceOccurrencesOfString:@" " withString:@"" options:0 range:NSMakeRange(0, clean.length)];
                [clean replaceOccurrencesOfString:@"\t" withString:@"" options:0 range:NSMakeRange(0, clean.length)];
                [clean replaceOccurrencesOfString:@"\r" withString:@"" options:0 range:NSMakeRange(0, clean.length)];
                [clean replaceOccurrencesOfString:@"\n" withString:@"" options:0 range:NSMakeRange(0, clean.length)];
                payload = clean;
            }
            data = [[NSData alloc] initWithBase64EncodedString:payload options:0];
        } else {
            if (![_zip containsEntry:ref]) return YES;
            data = [_zip dataForEntry:ref maximumBytes:12*1024*1024 error:NULL];
        }
        if (!data.length) return YES;
        _bytes += data.length;
        if (_bytes > 256*1024*1024) return NO;
        uint32_t w = 0,h = 0;
        NSString *mime = WDRaster(data,&w,&h);
        if (!mime || !w || !h || w > 32768 || h > 32768 || (uint64_t)w*h > 80000000) return YES;
        unsigned char sha[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes,(CC_LONG)data.length,sha);
        asset = WDHex(sha);
        if (!WDWrite(_db,"INSERT OR IGNORE INTO assets VALUES (?,?,?,?,?)",@[asset,mime,@(w),@(h),data])) return NO;
        if (!embedded) _imageIDs[ref] = asset;
    }
    if (!_cover) _cover = asset;
    // Keep image identity separate from the v1 text identity. The first
    // image is the explicit OPF cover when available, otherwise a fallback.
    NSString *link = [NSString stringWithFormat:@"%@:%@:%@;",@(chapter),@(offset),asset];
    CC_SHA256_Update(&_mediaHash,link.UTF8String,(CC_LONG)link.length);
    return chapter < 0 || WDWrite(_db,"INSERT INTO asset_placements VALUES (?,?,?,?)",
                                    @[@(chapter),@(offset),@(_placements),asset]);
}

- (BOOL)writeChapter:(WDImportChapter *)chapter index:(NSUInteger)idx hash:(CC_SHA256_CTX *)hash {
    if (!chapter) return NO;
    NSUInteger count = 0;
    for (NSString *text in chapter.paragraphs) count += text.length + (count != 0);
    if (!WDWrite(_db,"INSERT INTO chapters VALUES (?,?,?)",@[@(idx),chapter.title,@(count)])) return NO;
    if (idx) CC_SHA256_Update(hash,",",1);
    CC_SHA256_Update(hash,"[",1);
    sqlite3_stmt *stmt = NULL;
    BOOL ok = sqlite3_prepare_v2(_db,"INSERT INTO paragraphs VALUES (?,?,?,?)",-1,&stmt,NULL) == SQLITE_OK;
    NSUInteger i=0, offset=0;
    for (NSString *text in chapter.paragraphs) @autoreleasepool {
        if (!ok) break;
        if (i) CC_SHA256_Update(hash,",",1);
        ok = WDHashParagraph(hash,text) && sqlite3_reset(stmt) == SQLITE_OK &&
            sqlite3_bind_int64(stmt,1,idx) == SQLITE_OK && sqlite3_bind_int64(stmt,2,i) == SQLITE_OK &&
            sqlite3_bind_int64(stmt,3,offset) == SQLITE_OK &&
            sqlite3_bind_text(stmt,4,text.UTF8String,-1,SQLITE_TRANSIENT) == SQLITE_OK &&
            sqlite3_step(stmt) == SQLITE_DONE;
        offset += text.length + 1; ++i;
    }
    ok = sqlite3_finalize(stmt) == SQLITE_OK && ok;
    CC_SHA256_Update(hash,"]",1);
    for (NSDictionary *item in chapter.images) @autoreleasepool {
        if (!ok) break;
        ok = [self storeImage:item[@"ref"] chapter:idx offset:MIN(count,[item[@"offset"] unsignedIntegerValue])];
    }
    return ok;
}

- (NSString *)write:(WDBookImportContent *)book progress:(void (^)(NSUInteger,NSUInteger))progress {
    if (sqlite3_exec(_db,WDImportSchema,NULL,NULL,NULL) != SQLITE_OK) return nil;
    self.imageIDs = [NSMutableDictionary dictionary];
    CC_SHA256_Init(&_mediaHash);
    @autoreleasepool { if (![self storeImage:book.cover chapter:-1 offset:0]) return nil; }
    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
    static const char prefix[] = "worddrizzle.epub-text.v1\n[";
    CC_SHA256_Update(&hash,prefix,sizeof(prefix)-1);
    BOOL hasText = NO;
    for (NSUInteger i = 0; i < book.chapterCount; ++i) @autoreleasepool {
        WDImportChapter *chapter = [book chapter:i];
        if (![self writeChapter:chapter index:i hash:&hash]) return nil;
        if (chapter.paragraphs.count) hasText = YES;
        if (progress) progress(i+1,book.chapterCount+1);
    }
    if (!hasText) return nil;
    CC_SHA256_Update(&hash,"]",1);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest,&hash);
    NSString *identity = WDHex(digest);
    NSMutableDictionary *meta = [@{@"book_id":identity,@"schema_version":@"1",
                                    @"title":book.title,@"author":book.author} mutableCopy];
    if (_cover) {
        meta[@"cover_asset_id"] = _cover;
        CC_SHA256_Final(digest,&_mediaHash);
        self.mediaIdentity = WDHex(digest);
        meta[@"media_id"] = self.mediaIdentity;
    }
    for (NSString *key in meta)
        if (!WDWrite(_db,"INSERT INTO meta VALUES (?,?)",@[key,meta[key]])) return nil;
    return sqlite3_exec(_db,"COMMIT",NULL,NULL,NULL) == SQLITE_OK ? identity : nil;
}
@end

static BOOL WDNoJournal(NSURL *file) {
    struct stat st;
    for (NSString *suffix in @[@"-journal",@"-wal",@"-shm"]) {
        const char *path = [file.path stringByAppendingString:suffix].fileSystemRepresentation;
        if (!path || !lstat(path,&st) || errno != ENOENT) return NO;
    }
    return YES;
}

static BOOL WDAlreadyInstalled(NSURL *target, NSString *identity, NSString *media, BOOL *mediaConflict) {
    struct stat st;
    const char *path = target.path.fileSystemRepresentation;
    if (!path || lstat(path,&st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 || !WDNoJournal(target)) return NO;
    sqlite3 *db = NULL;
    BOOL ok = sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY,NULL) == SQLITE_OK;
    for (NSString *query in @[@"PRAGMA application_id",@"PRAGMA user_version",
         @"SELECT value FROM meta WHERE key='book_id' AND EXISTS(SELECT 1 FROM chapters) AND EXISTS(SELECT 1 FROM paragraphs)"]) {
        if (!ok) break;
        sqlite3_stmt *stmt = NULL;
        ok = sqlite3_prepare_v2(db,query.UTF8String,-1,&stmt,NULL) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW;
        if (ok && [query hasPrefix:@"SELECT"]) {
            const unsigned char *text = sqlite3_column_text(stmt,0);
            ok = text && sqlite3_column_bytes(stmt,0) == 64 && [identity isEqual:[NSString stringWithUTF8String:(const char *)text]];
        } else if (ok) ok = sqlite3_column_int(stmt,0) == ([query hasSuffix:@"application_id"] ? 1464091476 : 1);
        sqlite3_finalize(stmt);
    }
    if (ok && media) {
        sqlite3_stmt *stmt = NULL;
        ok = sqlite3_prepare_v2(db,"SELECT value FROM meta WHERE key='media_id'",-1,&stmt,NULL) == SQLITE_OK &&
            sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_bytes(stmt,0) == 64;
        const unsigned char *stored = ok ? sqlite3_column_text(stmt,0) : NULL;
        ok = stored && [media isEqual:[NSString stringWithUTF8String:(const char *)stored]];
        *mediaConflict = !ok;
        sqlite3_finalize(stmt);
    }
    sqlite3_close(db);
    return ok;
}

@implementation WDBookImporter
+ (NSURL *)importBookAtURL:(NSURL *)source progress:(void (^)(NSUInteger, NSUInteger))progress error:(NSError **)error {
    NSString *ext = source.pathExtension.lowercaseString;
    BOOL epub = [ext isEqual:@"epub"];
    if (!source.isFileURL || source.hasDirectoryPath || !ext.length ||
        (!epub && ![@[@"html",@"htm",@"md"] containsObject:ext]))
        return WDImportError(error,@"请选择 EPUB、HTML 或 Markdown 文稿。");
    NSURL *books = WDImportFolder(source,epub);
    if (!books) return WDImportError(error,@"请检查收件箱、文件大小或书架路径。");
    WDZipArchive *zip = epub ? [WDZipArchive archiveWithURL:source error:error] : nil;
    if (epub && !zip) return nil;
    WDBookImportContent *book = [WDBookImportContent contentAtURL:source archive:zip];
    if (!book) return WDImportError(error,@"无法读取图书目录或正文，请检查格式与编码。");
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *temp = [books URLByAppendingPathComponent:[@"." stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    if (![fm createDirectoryAtURL:temp withIntermediateDirectories:NO attributes:nil error:NULL])
        return WDImportError(error,@"无法创建临时书库，请检查可用空间。");
    NSURL *file = [temp URLByAppendingPathComponent:@"content.sqlite" isDirectory:NO];
    sqlite3 *db = NULL;
    NSString *identity = nil, *media = nil;
    BOOL mediaConflict = NO;
    if (file.path.fileSystemRepresentation && sqlite3_open_v2(file.path.fileSystemRepresentation,&db,
            SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE,NULL) == SQLITE_OK) {
        WDBookWriter *writer = [WDBookWriter new];
        writer.db = db;
        writer.zip = zip;
        identity = [writer write:book progress:progress];
        media = writer.mediaIdentity;
        if (!identity) sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL);
        writer.db = NULL;
    }
    BOOL ok = sqlite3_close(db) == SQLITE_OK && identity.length == 64 && WDNoJournal(file);
    NSURL *target = nil;
    BOOL duplicateOtherError = NO;
    if (ok) {
        NSURL *existing = [WDStorage existingBookURLForBookID:identity];
        if (existing) {
            target = existing;
            ok = WDAlreadyInstalled(existing, identity, media, &mediaConflict);
            if (!ok && !mediaConflict) duplicateOtherError = YES;
        } else {
            target = [books URLByAppendingPathComponent:[identity stringByAppendingString:@".sqlite"] isDirectory:NO];
            const char *from = file.path.fileSystemRepresentation, *to = target.path.fileSystemRepresentation;
            // Atomic, no replacement; the temporary link is removed before catalog
            // readers validate st_nlink == 1. Never replace a PC-generated book.
            ok = from && to && WDDirectoryOK(books,NO) && WDNoJournal(target);
            if (ok && link(from,to) == 0) {
                // The book is already atomically installed at `target`; if unlinking
                // `from` fails here, leave cleanup to `removeItemAtURL:temp` below.
                if (unlink(from) != 0) NSLog(@"WordDrizzle import: unlink temp link failed (%d)", errno);
            } else {
                ok = ok && errno == EEXIST && WDAlreadyInstalled(target,identity,media,&mediaConflict);
            }
        }
    }
    [fm removeItemAtURL:temp error:NULL];
    if (mediaConflict) return WDImportError(error,@"相同正文的书已存在，但插图不同。已保留原书和进度，未替换插图。");
    if (duplicateOtherError) return WDImportError(error,@"书库中已存在相同正文的书，但无法安全校验。已保留原书，未重复导入。");
    if (!ok) return WDImportError(error,@"图书无有效正文、内容过大或无法安全写入。原有书籍未被替换。");
    if (progress) progress(book.chapterCount+1,book.chapterCount+1);
    return target;
}
@end
