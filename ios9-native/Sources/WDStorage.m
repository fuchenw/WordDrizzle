#import "WDStorage.h"
#import <sqlite3.h>
#import <errno.h>
#import <sys/stat.h>
#import <limits.h>
#import <string.h>

static const int WDContentID = 1464091476; // WDCT
static const int WDDictionaryID = 0x57444449; // WDDI
static const int WDStateID = 1464095572;   // WDST
static const sqlite3_int64 WDMaxEpoch = 9007199254740991LL;

static NSNumber *WDInteger(sqlite3_stmt *statement, int column)
{
    if (sqlite3_column_type(statement, column) != SQLITE_INTEGER) return nil;
    sqlite3_int64 value = sqlite3_column_int64(statement, column);
    return value < 0 ? nil : @(value);
}

static NSString *WDText(sqlite3_stmt *statement, int column)
{
    if (sqlite3_column_type(statement, column) != SQLITE_TEXT) return nil;
    const unsigned char *bytes = sqlite3_column_text(statement, column);
    int length = sqlite3_column_bytes(statement, column);
    if (bytes == NULL || memchr(bytes, 0, (size_t)length) != NULL) return nil;
    return [[NSString alloc] initWithBytes:bytes length:(NSUInteger)length encoding:NSUTF8StringEncoding];
}

static BOOL WDBindText(sqlite3_stmt *statement, int index, NSString *text)
{
    if (!text) return sqlite3_bind_null(statement, index) == SQLITE_OK;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!data || data.length > INT_MAX || (data.length && memchr(data.bytes, 0, data.length))) return NO;
    const char *bytes = data.length ? data.bytes : "";
    return sqlite3_bind_text(statement, index, bytes, (int)data.length, SQLITE_TRANSIENT) == SQLITE_OK;
}

static NSNumber *WDScalar(sqlite3 *db, const char *query)
{
    sqlite3_stmt *statement = NULL;
    NSNumber *value = nil;
    if (sqlite3_prepare_v2(db, query, -1, &statement, NULL) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW) {
        value = WDInteger(statement, 0);
    }
    sqlite3_finalize(statement);
    return value;
}

static NSString *WDMeta(sqlite3 *db, NSString *key)
{
    sqlite3_stmt *statement = NULL;
    NSString *value = nil;
    if (sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key=?1", -1, &statement, NULL) == SQLITE_OK &&
        WDBindText(statement, 1, key) && sqlite3_step(statement) == SQLITE_ROW) {
        value = WDText(statement, 0);
    }
    sqlite3_finalize(statement);
    return value;
}

static BOOL WDBookID(NSString *bookID)
{
    return bookID.length == 64 &&
        [bookID rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location
            == NSNotFound;
}

static NSString *WDWordKey(NSString *word)
{
    // The trim set matches the ECMAScript v1 wire contract (including BOM, not U+0085).
    NSCharacterSet *trim = [NSCharacterSet characterSetWithCharactersInString:
        @"\t\n\v\f\r \u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"];
    return [[[[word precomposedStringWithCanonicalMapping] stringByTrimmingCharactersInSet:trim]
        lowercaseString] precomposedStringWithCanonicalMapping];
}

static BOOL WDRating(NSString *rating)
{
    return rating.length == 1 && [@"12345wi" rangeOfString:rating options:NSLiteralSearch].location != NSNotFound;
}

static NSArray<NSDictionary<NSString *, id> *> *WDReadChapters(sqlite3 *db)
{
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(db, "SELECT chapter_index,title,char_count FROM chapters ORDER BY chapter_index",
                           -1, &statement, NULL) != SQLITE_OK) {
        sqlite3_finalize(statement);
        return @[];
    }
    NSMutableArray *rows = [NSMutableArray array];
    int status;
    while ((status = sqlite3_step(statement)) == SQLITE_ROW) {
        NSNumber *index = WDInteger(statement, 0), *count = WDInteger(statement, 2);
        NSString *title = WDText(statement, 1);
        if (!index || !count || !title.length || index.unsignedLongLongValue != rows.count ||
            count.unsignedLongLongValue > NSUIntegerMax) break;
        [rows addObject:@{@"chapter_index": index, @"title": title, @"char_count": count}];
    }
    sqlite3_finalize(statement);
    return status == SQLITE_DONE ? [rows copy] : @[];
}

/* M3 v1 schema in iOS 9-compatible SQL. This never runs on an existing file. */
static const char WDStateSchema[] =
    "BEGIN IMMEDIATE;"
    "CREATE TABLE vocab ("
    "word_key TEXT PRIMARY KEY NOT NULL, rating TEXT NOT NULL CHECK(rating IN ('1','2','3','4','5','w','i')),"
    "context_sentence TEXT, book_id TEXT, chapter_index INTEGER, char_offset INTEGER,"
    "updated_at INTEGER NOT NULL CHECK(typeof(updated_at) = 'integer' AND updated_at BETWEEN 0 AND 9007199254740991),"
    "CHECK ((book_id IS NULL AND chapter_index IS NULL AND char_offset IS NULL)"
    "OR (book_id IS NOT NULL AND length(book_id) = 64 AND book_id NOT GLOB '*[^0-9a-f]*'"
    " AND typeof(chapter_index) = 'integer' AND chapter_index >= 0"
    " AND typeof(char_offset) = 'integer' AND char_offset >= 0)));"
    "CREATE TABLE reading_progress ("
    "book_id TEXT PRIMARY KEY NOT NULL CHECK(length(book_id) = 64 AND book_id NOT GLOB '*[^0-9a-f]*'),"
    "chapter_index INTEGER NOT NULL CHECK(typeof(chapter_index) = 'integer' AND chapter_index >= 0),"
    "para_index INTEGER NOT NULL CHECK(typeof(para_index) = 'integer' AND para_index >= 0),"
    "char_offset INTEGER NOT NULL CHECK(typeof(char_offset) = 'integer' AND char_offset >= 0),"
    "updated_at INTEGER NOT NULL CHECK(typeof(updated_at) = 'integer' AND updated_at BETWEEN 0 AND 9007199254740991));"
    "PRAGMA application_id = 1464095572; PRAGMA user_version = 1; COMMIT;";

static BOOL WDTableShape(sqlite3 *db, const char *pragma, NSArray<NSString *> *expected)
{
    sqlite3_stmt *statement = NULL;
    BOOL matches = sqlite3_prepare_v2(db, pragma, -1, &statement, NULL) == SQLITE_OK;
    NSUInteger index = 0;
    if (matches) {
        int status;
        while ((status = sqlite3_step(statement)) == SQLITE_ROW) {
            NSString *name = WDText(statement, 1), *type = WDText(statement, 2);
            NSNumber *notNull = WDInteger(statement, 3), *pk = WDInteger(statement, 5);
            if (index >= expected.count || !name || !type || !notNull || !pk ||
                ![[NSString stringWithFormat:@"%@:%@:%@:%@", name, type, notNull, pk] isEqualToString:expected[index++]]) {
                break;
            }
        }
        matches = status == SQLITE_DONE && index == expected.count;
    }
    sqlite3_finalize(statement);
    return matches;
}

// Never use an outside URL as a SQLite filename. Examine each component under
// the system-provided sandbox directory, including dangling links and sidecars.
typedef NS_ENUM(NSInteger, WDFileKind) { WDInvalid, WDMissing, WDDirectory, WDRegular };

static WDFileKind WDKind(NSURL *url)
{
    NSString *path = url.path;
    // A trailing slash makes lstat follow a directory symlink on POSIX.
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    if (!url.isFileURL || !path.length || !path.fileSystemRepresentation) return WDInvalid;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return errno == ENOENT ? WDMissing : WDInvalid;
    if (S_ISDIR(st.st_mode)) return WDDirectory;
    if (S_ISREG(st.st_mode) && st.st_nlink == 1) return WDRegular;
    return WDInvalid;
}

static NSURL *WDFolder(NSURL *parent, NSString *name)
{
    NSURL *folder = [parent URLByAppendingPathComponent:name isDirectory:YES];
    if (WDKind(folder) == WDMissing)
        [[NSFileManager defaultManager] createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:NULL];
    return WDKind(folder) == WDDirectory ? folder : nil;
}

static NSURL *WDLibrary(void)
{
    NSURL *documents = [[NSFileManager defaultManager] URLForDirectory:NSDocumentDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:NULL];
    return WDKind(documents) == WDDirectory ? WDFolder(documents, @"WordDrizzle") : nil;
}

static BOOL WDNoSidecars(NSURL *url)
{
    for (NSString *suffix in @[@"-wal", @"-shm", @"-journal"]) {
        if (WDKind([NSURL fileURLWithPath:[url.path stringByAppendingString:suffix] isDirectory:NO]) != WDMissing) return NO;
    }
    return YES;
}

static sqlite3 *WDOpenExisting(NSURL *url, int appID, BOOL writable)
{
    if (WDKind(url) != WDRegular || !WDNoSidecars(url) || !url.path.fileSystemRepresentation) return NULL;
    sqlite3 *db = NULL;
    int flags = writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY;
    if (sqlite3_open_v2(url.path.fileSystemRepresentation, &db, flags, NULL) != SQLITE_OK ||
        WDScalar(db, "PRAGMA application_id").intValue != appID ||
        WDScalar(db, "PRAGMA user_version").intValue != 1) {
        sqlite3_close(db);
        return NULL;
    }
    return db;
}

static BOOL WDStateShape(sqlite3 *db)
{
    return WDTableShape(db, "PRAGMA table_info(vocab)", @[
            @"word_key:TEXT:1:1", @"rating:TEXT:1:0", @"context_sentence:TEXT:0:0", @"book_id:TEXT:0:0",
            @"chapter_index:INTEGER:0:0", @"char_offset:INTEGER:0:0", @"updated_at:INTEGER:1:0"]) &&
        WDTableShape(db, "PRAGMA table_info(reading_progress)", @[
            @"book_id:TEXT:1:1", @"chapter_index:INTEGER:1:0", @"para_index:INTEGER:1:0",
            @"char_offset:INTEGER:1:0", @"updated_at:INTEGER:1:0"]) &&
        [WDScalar(db, "SELECT count(*) FROM sqlite_master WHERE type IN ('trigger','view')") isEqual:@0];
}

// Publish a complete new state file with a non-replacing move. A prior MVP
// database stays untouched. Never infer "new installation" from a failed read.
static BOOL WDCreateState(NSURL *folder, NSURL *target, sqlite3 *legacy)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *tmp = [folder URLByAppendingPathComponent:[NSUUID UUID].UUIDString isDirectory:YES];
    if (![fm createDirectoryAtURL:tmp withIntermediateDirectories:NO attributes:nil error:NULL]) return NO;
    NSURL *file = [tmp URLByAppendingPathComponent:@"user_state.sqlite" isDirectory:NO];
    sqlite3 *db = NULL;
    BOOL ok = file.path.fileSystemRepresentation &&
        sqlite3_open_v2(file.path.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE, NULL) == SQLITE_OK;
    if (ok && legacy) {
        sqlite3_backup *backup = sqlite3_backup_init(db, "main", legacy, "main");
        ok = backup && sqlite3_backup_step(backup, -1) == SQLITE_DONE;
        if (backup && sqlite3_backup_finish(backup) != SQLITE_OK) ok = NO;
    } else if (ok) {
        ok = sqlite3_exec(db, WDStateSchema, NULL, NULL, NULL) == SQLITE_OK;
    }
    if (sqlite3_close(db) != SQLITE_OK) ok = NO;
    ok = ok && WDNoSidecars(file) && WDKind(target) == WDMissing && WDNoSidecars(target) &&
        [fm moveItemAtURL:file toURL:target error:NULL];
    [fm removeItemAtURL:tmp error:NULL];
    return ok;
}

static sqlite3 *WDOpenState(NSURL *folder, BOOL writable)
{
    NSURL *target = [folder URLByAppendingPathComponent:@"user_state.sqlite" isDirectory:NO];
    if (WDKind(target) == WDMissing) {
        NSURL *support = [[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                                 inDomains:NSUserDomainMask] firstObject];
        WDFileKind supportKind = WDKind(support);
        if (supportKind != WDDirectory && supportKind != WDMissing) return NULL;
        NSURL *oldFolder = [support URLByAppendingPathComponent:@"com.fuchenw.worddrizzle" isDirectory:YES];
        NSURL *old = [oldFolder URLByAppendingPathComponent:@"user_state.sqlite" isDirectory:NO];
        WDFileKind kind = WDKind(oldFolder);
        if (kind != WDDirectory && kind != WDMissing) return NULL;
        sqlite3 *legacy = NULL;
        if (WDKind(old) != WDMissing) {
            legacy = WDOpenExisting(old, WDStateID, NO);
            if (!legacy || !WDStateShape(legacy)) {
                sqlite3_close(legacy);
                return NULL;
            }
        } else if (!WDNoSidecars(old)) return NULL;
        if (!writable) return legacy;
        BOOL created = WDCreateState(folder, target, legacy);
        sqlite3_close(legacy);
        if (!created) return NULL;
    }
    sqlite3 *db = WDOpenExisting(target, WDStateID, writable);
    if (db && !WDStateShape(db)) {
        sqlite3_close(db);
        return NULL;
    }
    return db;
}

static BOOL WDDictionaryShape(sqlite3 *db, BOOL shared)
{
    return WDTableShape(db, "PRAGMA table_info(dictionary)", @[
        @"headword:TEXT:1:1", @"lemma:TEXT:1:0", @"freq_rank:INTEGER:0:0",
        @"brief_zh:TEXT:1:0", shared ? @"detail_text:TEXT:1:0" : @"detail_json:TEXT:1:0"]);
}

static sqlite3 *WDOpenBook(NSURL *books, NSURL *bookURL)
{
    NSURL *url;
    if (bookURL) {
        NSString *name = bookURL.lastPathComponent;
        if (!books || !bookURL.isFileURL || ![name.pathExtension.lowercaseString isEqualToString:@"sqlite"]) return NULL;
        url = [books URLByAppendingPathComponent:name isDirectory:NO];
        if (![url.path isEqualToString:bookURL.path]) return NULL;
    } else {
        url = [[NSBundle mainBundle] URLForResource:@"sample_content" withExtension:@"sqlite"];
    }
    sqlite3 *db = WDOpenExisting(url, WDContentID, NO);
    if (!db) return NULL;
    if (!WDTableShape(db, "PRAGMA table_info(meta)", @[@"key:TEXT:1:1", @"value:TEXT:1:0"]) ||
        !WDTableShape(db, "PRAGMA table_info(chapters)", @[
            @"chapter_index:INTEGER:0:1", @"title:TEXT:1:0", @"char_count:INTEGER:1:0"]) ||
        !WDTableShape(db, "PRAGMA table_info(paragraphs)", @[
            @"chapter_index:INTEGER:1:1", @"para_index:INTEGER:1:2", @"char_offset:INTEGER:1:0", @"text:TEXT:1:0"]) ||
        !WDDictionaryShape(db, NO) || ![WDMeta(db, @"schema_version") isEqualToString:@"1"] ||
        !WDBookID(WDMeta(db, @"book_id")) || !WDMeta(db, @"title").length) {
        sqlite3_close(db);
        return NULL;
    }
    return db;
}

static sqlite3_int64 WDNowMilliseconds(void)
{
    NSTimeInterval ms = [[NSDate date] timeIntervalSince1970] * 1000.0;
    if (ms <= 0) return 0;
    return ms >= (double)WDMaxEpoch ? WDMaxEpoch : (sqlite3_int64)ms;
}

static NSDictionary *WDCatalogEntry(NSURL *books, NSURL *bookURL, sqlite3 *state)
{
    sqlite3 *db = WDOpenBook(books, bookURL);
    if (!db) return nil;
    NSString *bookID = WDMeta(db, @"book_id"), *title = WDMeta(db, @"title");
    NSString *author = WDMeta(db, @"author");
    NSArray *chapters = WDReadChapters(db);
    sqlite3_close(db);
    if (!WDBookID(bookID) || !title.length || !chapters.count) return nil;
    NSMutableDictionary *row = [@{@"bookID": bookID, @"title": title, @"author": author ?: @"",
                                   @"chapterCount": @(chapters.count)} mutableCopy];
    if (bookURL) row[@"bookURL"] = bookURL;
    sqlite3_stmt *statement = NULL;
    if (state && sqlite3_prepare_v2(state,
        "SELECT chapter_index,char_offset,updated_at FROM reading_progress WHERE book_id=?1",
        -1, &statement, NULL) == SQLITE_OK && WDBindText(statement, 1, bookID) && sqlite3_step(statement) == SQLITE_ROW) {
        NSNumber *index = WDInteger(statement, 0), *offset = WDInteger(statement, 1), *updated = WDInteger(statement, 2);
        if (index && offset && updated && updated.longLongValue <= WDMaxEpoch &&
            index.unsignedLongLongValue < chapters.count &&
            offset.unsignedLongLongValue <= [chapters[index.unsignedIntegerValue][@"char_count"] unsignedLongLongValue]) {
            row[@"chapterIndex"] = index;
            row[@"updatedAt"] = updated;
        }
    }
    sqlite3_finalize(statement);
    return [row copy];
}

// Exact spelling always wins within each source. Derive a handful of English
// alternatives only; keep the original normalized word as the user's rating key.
static NSArray<NSString *> *WDHeadwords(NSString *key)
{
    if (key.length < 3 || key.length > 64 ||
        [key rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyz’'"] invertedSet]].location != NSNotFound) return @[key];

    NSMutableOrderedSet *words = [NSMutableOrderedSet orderedSetWithObject:key];
    NSString *irregular = @{@"went": @"go", @"gone": @"go", @"was": @"be", @"were": @"be",
        @"had": @"have", @"did": @"do", @"children": @"child", @"mice": @"mouse",
        @"men": @"man", @"women": @"woman", @"feet": @"foot", @"teeth": @"tooth"}[key];
    if (irregular) [words addObject:irregular];
    if ([key hasSuffix:@"'s"] || [key hasSuffix:@"’s"]) {
        [words addObject:[key substringToIndex:key.length - 2]];
    } else if ([key hasSuffix:@"s"] && ![key hasSuffix:@"ss"]) {
        if (key.length > 4 && [key hasSuffix:@"ies"])
            [words addObject:[[key substringToIndex:key.length - 3] stringByAppendingString:@"y"]];
        [words addObject:[key substringToIndex:key.length - 1]];
        if (key.length > 3 && [key hasSuffix:@"es"]) [words addObject:[key substringToIndex:key.length - 2]];
    } else if ([key hasSuffix:@"ed"] || [key hasSuffix:@"ing"]) {
        NSUInteger suffix = [key hasSuffix:@"ed"] ? 2 : 3;
        if (key.length >= suffix + 2) {
            NSString *stem = [key substringToIndex:key.length - suffix];
            if (suffix == 2 && [stem hasSuffix:@"i"])
                [words addObject:[[stem substringToIndex:stem.length - 1] stringByAppendingString:@"y"]];
            [words addObject:stem];
            [words addObject:[stem stringByAppendingString:@"e"]];
            if (stem.length > 2 && [stem characterAtIndex:stem.length - 1] == [stem characterAtIndex:stem.length - 2])
                [words addObject:[stem substringToIndex:stem.length - 1]];
        }
    }
    return words.array;
}

static NSDictionary *WDLookup(sqlite3 *db, BOOL shared, BOOL includeDetail, NSArray<NSString *> *words)
{
    const char *query = !includeDetail ?
        "SELECT headword,lemma,freq_rank,brief_zh FROM dictionary WHERE headword=?1" : shared ?
        "SELECT headword,lemma,freq_rank,brief_zh,detail_text FROM dictionary WHERE headword=?1" :
        "SELECT headword,lemma,freq_rank,brief_zh,detail_json FROM dictionary WHERE headword=?1";
    sqlite3_stmt *statement = NULL;
    NSDictionary *result = nil;
    if (db && sqlite3_prepare_v2(db, query, -1, &statement, NULL) == SQLITE_OK) {
        for (NSString *word in words) {
            if (sqlite3_reset(statement) != SQLITE_OK || !WDBindText(statement, 1, word)) break;
            if (sqlite3_step(statement) != SQLITE_ROW) continue;
            NSString *headword = WDText(statement, 0), *lemma = WDText(statement, 1);
            id rank = sqlite3_column_type(statement, 2) == SQLITE_NULL ? [NSNull null] : WDInteger(statement, 2);
            NSString *brief = WDText(statement, 3);
            if (![headword isEqualToString:word] || !lemma.length || !rank || !brief) continue;
            if (!includeDetail) {
                result = @{@"headword": headword, @"lemma": lemma, @"freq_rank": rank, @"brief_zh": brief};
            } else {
                NSString *detail = WDText(statement, 4);
                if (!detail) continue;
                result = @{@"headword": headword, @"lemma": lemma, @"freq_rank": rank,
                           @"brief_zh": brief, (shared ? @"detail_text" : @"detail_json"): detail};
            }
            break;
        }
    }
    sqlite3_finalize(statement);
    return result;
}

@interface WDStorage ()
- (BOOL)validChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
- (nullable NSNumber *)paragraphIndexForChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
@end

@implementation WDStorage {
    sqlite3 *_content;
    sqlite3 *_state;
    sqlite3 *_dictionary;
    BOOL _triedDictionary;
    NSArray<NSDictionary<NSString *, id> *> *_chapters;
}

+ (NSArray<NSDictionary<NSString *, id> *> *)bookCatalogWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *folder = WDLibrary(), *books = WDFolder(folder, @"books");
    NSError *failure = nil;
    NSArray *files = books ? [[NSFileManager defaultManager] contentsOfDirectoryAtURL:books
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:&failure] : nil;
    sqlite3 *state = WDOpenState(folder, NO);
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (NSURL *file in files) {
        @autoreleasepool {
            NSDictionary *item = WDCatalogEntry(books, file, state);
            if (item) {
                NSString *key = item[@"bookID"];
                NSURL *old = byID[key][@"bookURL"];
                if (!old || [file.lastPathComponent compare:old.lastPathComponent] == NSOrderedAscending)
                    byID[key] = item;
            }
        }
    }
    if (!byID.count) {
        NSDictionary *sample = WDCatalogEntry(nil, nil, state);
        if (sample) byID[sample[@"bookID"]] = sample;
    }
    sqlite3_close(state);
    if (error && (!files || !byID.count)) {
        *error = failure ?: [NSError errorWithDomain:@"com.fuchenw.worddrizzle.storage" code:2 userInfo:@{
            NSLocalizedDescriptionKey: byID.count ? @"无法访问书架目录，暂时展示示例书。" : @"无法读取书架或示例书。"
        }];
    }
    return [byID.allValues sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"updatedAt" ascending:NO],
        [NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"bookID" ascending:YES]
    ]];
}

- (instancetype)initWithError:(NSError **)error
{
    return [self initWithBookURL:nil error:error];
}

- (instancetype)initWithBookURL:(NSURL *)bookURL error:(NSError **)error
{
    self = [super init];
    if (!self) return nil;
    if (error) *error = nil;
    NSURL *folder = WDLibrary();
    _content = WDOpenBook(bookURL ? WDFolder(folder, @"books") : nil, bookURL);
    if (_content) {
        _bookID = [WDMeta(_content, @"book_id") copy];
        _title = [WDMeta(_content, @"title") copy];
        _chapters = WDReadChapters(_content);
        if (WDBookID(_bookID) && _title.length && _chapters.count) {
            _state = WDOpenState(folder, YES); // State failure must not block reading.
            return self;
        }
    }
    if (error) {
        *error = [NSError errorWithDomain:@"com.fuchenw.worddrizzle.storage" code:1 userInfo:@{
            NSLocalizedDescriptionKey: bookURL ? @"书籍已移动或格式无效，请刷新书架。" : @"无法读取内置示例书。"
        }];
    }
    return nil;
}

- (void)dealloc
{
    sqlite3_close(_dictionary);
    sqlite3_close(_state);
    sqlite3_close(_content);
}

- (BOOL)canSaveState { return _state != NULL; }

- (NSArray<NSDictionary<NSString *, id> *> *)chapters { return _chapters; }

- (BOOL)validChapter:(NSInteger)chapterID offset:(NSUInteger)offset
{
    return chapterID >= 0 && (NSUInteger)chapterID < _chapters.count &&
        offset <= [_chapters[(NSUInteger)chapterID][@"char_count"] unsignedLongLongValue];
}

- (NSArray<NSDictionary<NSString *, id> *> *)paragraphsForChapterID:(NSInteger)chapterID
{
    if (![self validChapter:chapterID offset:0]) return @[];
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(_content,
            "SELECT para_index,char_offset,text FROM paragraphs WHERE chapter_index=?1 ORDER BY para_index",
            -1, &statement, NULL) != SQLITE_OK || sqlite3_bind_int64(statement, 1, chapterID) != SQLITE_OK) {
        sqlite3_finalize(statement);
        return @[];
    }
    NSMutableArray *rows = [NSMutableArray array];
    const NSUInteger total = [_chapters[(NSUInteger)chapterID][@"char_count"] unsignedIntegerValue];
    NSUInteger endOffset = 0;
    int status;
    while ((status = sqlite3_step(statement)) == SQLITE_ROW) {
        NSNumber *index = WDInteger(statement, 0), *offset = WDInteger(statement, 1);
        NSString *text = WDText(statement, 2);
        if (rows.count && endOffset == total) break;
        const NSUInteger startOffset = endOffset + (rows.count ? 1 : 0);
        if (!index || !offset || !text.length || index.unsignedLongLongValue != rows.count ||
            offset.unsignedLongLongValue != startOffset || text.length > total - startOffset) break;
        endOffset = startOffset + text.length; // NSString.length counts UTF-16, as do v1 offsets.
        [rows addObject:@{@"chapter_index": @(chapterID), @"para_index": index, @"char_offset": offset, @"text": text}];
    }
    sqlite3_finalize(statement);
    return status == SQLITE_DONE && endOffset == total ? [rows copy] : @[];
}

- (nullable NSDictionary<NSString *, id> *)lookupWord:(NSString *)word includeDetail:(BOOL)includeDetail
{
    NSString *key = WDWordKey(word);
    if (!key.length) return nil;
    if (!_triedDictionary) {
        _triedDictionary = YES;
        NSURL *url = [WDLibrary() URLByAppendingPathComponent:@"dictionary.sqlite" isDirectory:NO];
        _dictionary = WDOpenExisting(url, WDDictionaryID, NO);
        if (_dictionary && !WDDictionaryShape(_dictionary, YES)) {
            sqlite3_close(_dictionary);
            _dictionary = NULL;
        }
    }
    NSArray *words = WDHeadwords(key);
    return WDLookup(_dictionary, YES, includeDetail, words) ?: WDLookup(_content, NO, includeDetail, words);
}

- (NSArray<NSDictionary<NSString *, id> *> *)definitionsForWord:(NSString *)word
{
    NSDictionary *entry = [self lookupWord:word includeDetail:YES];
    return entry ? @[entry] : @[];
}

- (nullable NSDictionary<NSString *, id> *)summaryForWord:(NSString *)word
{
    return [self lookupWord:word includeDetail:NO];
}

- (NSString *)ratingForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!_state || !key.length) return nil;
    sqlite3_stmt *statement = NULL;
    NSString *result = nil;
    if (sqlite3_prepare_v2(_state, "SELECT rating FROM vocab WHERE word_key=?1", -1, &statement, NULL) == SQLITE_OK &&
        WDBindText(statement, 1, key) && sqlite3_step(statement) == SQLITE_ROW) {
        NSString *rating = WDText(statement, 0);
        if (WDRating(rating)) result = rating;
    }
    sqlite3_finalize(statement);
    return result;
}

- (BOOL)saveRating:(NSString *)rating forWord:(NSString *)word contextSentence:(NSString *)contextSentence
         chapterID:(NSInteger)chapterID charOffset:(NSUInteger)charOffset
{
    NSString *key = WDWordKey(word);
    if (!_state || !key.length || !WDRating(rating) || ![self validChapter:chapterID offset:charOffset]) return NO;
    sqlite3_stmt *statement = NULL;
    BOOL saved = sqlite3_prepare_v2(_state,
        "INSERT OR REPLACE INTO vocab (word_key,rating,context_sentence,book_id,chapter_index,char_offset,updated_at)"
        "VALUES (?1,?2,?3,?4,?5,?6,?7)", -1, &statement, NULL) == SQLITE_OK &&
        WDBindText(statement, 1, key) && WDBindText(statement, 2, rating) &&
        WDBindText(statement, 3, contextSentence) && WDBindText(statement, 4, _bookID) &&
        sqlite3_bind_int64(statement, 5, chapterID) == SQLITE_OK &&
        sqlite3_bind_int64(statement, 6, (sqlite3_int64)charOffset) == SQLITE_OK &&
        sqlite3_bind_int64(statement, 7, WDNowMilliseconds()) == SQLITE_OK &&
        sqlite3_step(statement) == SQLITE_DONE;
    sqlite3_finalize(statement);
    return saved;
}

- (NSNumber *)paragraphIndexForChapter:(NSInteger)chapterID offset:(NSUInteger)offset
{
    if (![self validChapter:chapterID offset:offset]) return nil;
    if ([_chapters[(NSUInteger)chapterID][@"char_count"] unsignedIntegerValue] == 0) return @0;
    sqlite3_stmt *statement = NULL;
    NSNumber *index = nil;
    if (sqlite3_prepare_v2(_content,
            "SELECT para_index FROM paragraphs WHERE chapter_index=?1 AND char_offset<=?2 ORDER BY char_offset DESC LIMIT 1",
            -1, &statement, NULL) == SQLITE_OK && sqlite3_bind_int64(statement, 1, chapterID) == SQLITE_OK &&
        sqlite3_bind_int64(statement, 2, (sqlite3_int64)offset) == SQLITE_OK &&
        sqlite3_step(statement) == SQLITE_ROW) {
        index = WDInteger(statement, 0);
    }
    sqlite3_finalize(statement);
    return index;
}

- (NSDictionary<NSString *, id> *)readingProgress
{
    if (!_state) return nil;
    sqlite3_stmt *statement = NULL;
    NSDictionary *result = nil;
    if (sqlite3_prepare_v2(_state,
            "SELECT chapter_index,char_offset,updated_at FROM reading_progress WHERE book_id=?1",
            -1, &statement, NULL) == SQLITE_OK && WDBindText(statement, 1, _bookID) &&
        sqlite3_step(statement) == SQLITE_ROW) {
        NSNumber *chapter = WDInteger(statement, 0), *offset = WDInteger(statement, 1);
        NSNumber *updated = WDInteger(statement, 2);
        if (chapter && offset && updated && chapter.unsignedLongLongValue <= NSIntegerMax &&
            offset.unsignedLongLongValue <= NSUIntegerMax && updated.longLongValue <= WDMaxEpoch) {
            NSNumber *paragraph = [self paragraphIndexForChapter:chapter.integerValue offset:offset.unsignedIntegerValue];
            if (paragraph) {
                result = @{@"book_id": _bookID, @"chapter_index": chapter, @"para_index": paragraph,
                           @"char_offset": offset, @"updated_at": updated};
            }
        }
    }
    sqlite3_finalize(statement);
    return result;
}

- (BOOL)saveReadingProgressForChapterID:(NSInteger)chapterID charOffset:(NSUInteger)charOffset
{
    if (!_state) return NO;
    NSNumber *paragraph = [self paragraphIndexForChapter:chapterID offset:charOffset];
    if (!paragraph) return NO;
    sqlite3_stmt *statement = NULL;
    BOOL saved = sqlite3_prepare_v2(_state,
        "INSERT OR REPLACE INTO reading_progress (book_id,chapter_index,para_index,char_offset,updated_at)"
        "VALUES (?1,?2,?3,?4,?5)", -1, &statement, NULL) == SQLITE_OK &&
        WDBindText(statement, 1, _bookID) && sqlite3_bind_int64(statement, 2, chapterID) == SQLITE_OK &&
        sqlite3_bind_int64(statement, 3, paragraph.longLongValue) == SQLITE_OK &&
        sqlite3_bind_int64(statement, 4, (sqlite3_int64)charOffset) == SQLITE_OK &&
        sqlite3_bind_int64(statement, 5, WDNowMilliseconds()) == SQLITE_OK &&
        sqlite3_step(statement) == SQLITE_DONE;
    sqlite3_finalize(statement);
    return saved;
}
@end
