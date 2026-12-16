#import "WDStorage.h"
#import <sqlite3.h>
#import <errno.h>
#import <sys/stat.h>
#import <limits.h>
#import <stddef.h>
#import <stdlib.h>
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

// Use a bounded scan so both text paths reject embedded NUL bytes on iOS 9.
static BOOL WDHasNUL(const unsigned char *bytes, size_t length)
{
    for (size_t i = 0; i < length; ++i) {
        if (bytes[i] == 0) return YES;
    }
    return NO;
}

static NSString *WDText(sqlite3_stmt *statement, int column)
{
    if (sqlite3_column_type(statement, column) != SQLITE_TEXT) return nil;
    const unsigned char *bytes = sqlite3_column_text(statement, column);
    int length = sqlite3_column_bytes(statement, column);
    if (bytes == NULL || WDHasNUL(bytes, (size_t)length)) return nil;
    return [[NSString alloc] initWithBytes:bytes length:(NSUInteger)length encoding:NSUTF8StringEncoding];
}

static BOOL WDBindText(sqlite3_stmt *statement, int index, NSString *text)
{
    if (!text) return sqlite3_bind_null(statement, index) == SQLITE_OK;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!data || data.length > INT_MAX || (data.length && WDHasNUL(data.bytes, data.length))) return NO;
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

static NSString *WDRealDirectoryPath(NSURL *url)
{
    if (WDKind(url) != WDDirectory) return nil;
    const char *rep = url.path.fileSystemRepresentation;
    if (!rep) return nil;
    char resolved[PATH_MAX];
    if (!realpath(rep, resolved)) return nil;
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
}

static NSURL *WDLibrary(void)
{
    NSURL *documents = [[NSFileManager defaultManager] URLForDirectory:NSDocumentDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:NULL];
    NSString *realDocuments = WDRealDirectoryPath(documents);
    if (!realDocuments.length) return nil;
    return WDFolder([NSURL fileURLWithPath:realDocuments isDirectory:YES], @"WordDrizzle");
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
        if (!books || !bookURL.isFileURL || !name.length || [bookURL.path hasSuffix:@"/"] ||
            [name isEqualToString:@"."] || [name isEqualToString:@".."] ||
            [name rangeOfString:@"/"].location != NSNotFound ||
            ![name.pathExtension.lowercaseString isEqualToString:@"sqlite"]) return NULL;
        // Compare POSIX realpath of the checked directories only (Foundation's
        // URLByResolvingSymlinksInPath strips /private from /private/var on iOS).
        // Never resolve symlinks on the book file itself so WDOpenExisting lstat-rejects symlinks.
        NSString *booksReal = WDRealDirectoryPath(books);
        NSString *parentReal = WDRealDirectoryPath([bookURL URLByDeletingLastPathComponent]);
        if (!booksReal.length || ![booksReal isEqualToString:parentReal]) return NULL;
        url = [NSURL fileURLWithPath:[booksReal stringByAppendingPathComponent:name] isDirectory:NO];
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

// The exchange layer validates the document envelope. Recheck the actual rows
// here too: a failed read must never become an apparently empty backup.
static BOOL WDStateNumber(id value)
{
    // Reject JSON booleans without excluding numeric 0 and 1.
    if (![value isKindOfClass:[NSNumber class]] ||
        [value isMemberOfClass:[[NSNumber numberWithBool:YES] class]]) return NO;
    sqlite3_int64 n = [value longLongValue];
    return n >= 0 && n <= WDMaxEpoch && [value isEqualToNumber:@(n)];
}

static BOOL WDStateRow(NSDictionary *row, BOOL vocab)
{
    if (![row isKindOfClass:[NSDictionary class]] || row.count != (vocab ? 7 : 5) ||
        !WDStateNumber(row[@"updated_at"])) return NO;
    if (vocab) {
        NSString *key = row[@"word_key"], *rating = row[@"rating"];
        id sentence = row[@"context_sentence"];
        if (![key isKindOfClass:[NSString class]] || !key.length ||
            [key compare:WDWordKey(key) options:NSLiteralSearch] != NSOrderedSame ||
            ![rating isKindOfClass:[NSString class]] || !WDRating(rating) ||
            (sentence != [NSNull null] && ![sentence isKindOfClass:[NSString class]])) return NO;
        if (row[@"book_id"] == [NSNull null])
            return row[@"chapter_index"] == [NSNull null] && row[@"char_offset"] == [NSNull null];
    } else if (!WDStateNumber(row[@"para_index"])) return NO;
    return [row[@"book_id"] isKindOfClass:[NSString class]] && WDBookID(row[@"book_id"]) &&
        WDStateNumber(row[@"chapter_index"]) && WDStateNumber(row[@"char_offset"]);
}

static NSArray *WDStateFields(BOOL vocab)
{
    return vocab ? @[@"word_key", @"rating", @"context_sentence", @"book_id", @"chapter_index",
                     @"char_offset", @"updated_at"] :
                   @[@"book_id", @"chapter_index", @"para_index", @"char_offset", @"updated_at"];
}

static NSArray *WDStateRows(sqlite3 *db, BOOL vocab)
{
    const char *query = vocab ?
        "SELECT word_key,rating,context_sentence,book_id,chapter_index,char_offset,updated_at FROM vocab ORDER BY word_key COLLATE BINARY" :
        "SELECT book_id,chapter_index,para_index,char_offset,updated_at FROM reading_progress ORDER BY book_id COLLATE BINARY";
    sqlite3_stmt *statement = NULL;
    NSArray *fields = WDStateFields(vocab);
    NSMutableArray *rows = [NSMutableArray array];
    int status = sqlite3_prepare_v2(db, query, -1, &statement, NULL);
    if (status == SQLITE_OK) {
        while ((status = sqlite3_step(statement)) == SQLITE_ROW) {
            @autoreleasepool {
                NSMutableDictionary *row = [NSMutableDictionary dictionary];
                for (int i = 0; i < (int)fields.count; ++i) {
                    id value;
                    if (sqlite3_column_type(statement, i) == SQLITE_NULL) value = [NSNull null];
                    else if (i < (vocab ? 4 : 1)) value = WDText(statement, i);
                    else value = WDInteger(statement, i);
                    if (!value) break;
                    row[fields[i]] = value;
                }
                if (!WDStateRow(row, vocab)) break;
                [rows addObject:[row copy]];
            }
        }
    }
    sqlite3_finalize(statement);
    return status == SQLITE_DONE ? [rows copy] : nil;
}

static NSDictionary *WDReadState(sqlite3 *db)
{
    NSArray *vocab = WDStateRows(db, YES);
    NSArray *progress = vocab ? WDStateRows(db, NO) : nil;
    return progress ? @{@"vocab": vocab, @"reading_progress": progress} : nil;
}

// Use two fixed prepared statements instead of SQLite 3.24's UPSERT (absent
// on iOS 9). Never replace/delete unrelated records on a constraint conflict.
static BOOL WDApplyRows(sqlite3 *db, BOOL vocab, NSArray *current, NSArray *merged)
{
    if (![merged isKindOfClass:[NSArray class]] || merged.count < current.count) return NO;
    NSArray *fields = WDStateFields(vocab);
    NSString *key = fields.firstObject;
    NSMutableDictionary *old = [NSMutableDictionary dictionaryWithCapacity:current.count];
    for (NSDictionary *row in current) old[row[key]] = row;
    if (old.count != current.count) return NO;
    const char *insert = vocab ?
        "INSERT INTO vocab(word_key,rating,context_sentence,book_id,chapter_index,char_offset,updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7)" :
        "INSERT INTO reading_progress(book_id,chapter_index,para_index,char_offset,updated_at) VALUES(?1,?2,?3,?4,?5)";
    const char *update = vocab ?
        "UPDATE vocab SET rating=?2,context_sentence=?3,book_id=?4,chapter_index=?5,char_offset=?6,updated_at=?7 WHERE word_key=?1" :
        "UPDATE reading_progress SET chapter_index=?2,para_index=?3,char_offset=?4,updated_at=?5 WHERE book_id=?1";
    sqlite3_stmt *add = NULL, *edit = NULL;
    BOOL ok = sqlite3_prepare_v2(db, insert, -1, &add, NULL) == SQLITE_OK &&
        sqlite3_prepare_v2(db, update, -1, &edit, NULL) == SQLITE_OK;
    for (NSDictionary *row in merged) {
        if (!ok || !WDStateRow(row, vocab)) { ok = NO; break; }
        NSDictionary *prior = old[row[key]];
        if (prior) {
            [old removeObjectForKey:row[key]];
            if ([prior isEqualToDictionary:row]) continue;
            // Ties keep local, and the caller cannot silently roll a key back.
            if ([row[@"updated_at"] longLongValue] <= [prior[@"updated_at"] longLongValue]) {
                ok = NO;
                break;
            }
        }
        sqlite3_stmt *statement = prior ? edit : add;
        ok = sqlite3_reset(statement) == SQLITE_OK;
        for (int i = 0; ok && i < (int)fields.count; ++i) {
            id value = row[fields[i]];
            if (value == [NSNull null]) ok = sqlite3_bind_null(statement, i + 1) == SQLITE_OK;
            else if (i < (vocab ? 4 : 1)) ok = WDBindText(statement, i + 1, value);
            else ok = sqlite3_bind_int64(statement, i + 1, [value longLongValue]) == SQLITE_OK;
        }
        ok = ok && sqlite3_step(statement) == SQLITE_DONE && sqlite3_changes(db) == 1;
    }
    sqlite3_finalize(add);
    sqlite3_finalize(edit);
    return ok && !old.count;
}

static void WDStateError(NSError **error, NSInteger code, NSString *message)
{
    if (error) *error = [NSError errorWithDomain:@"com.fuchenw.worddrizzle.storage" code:code
                                        userInfo:@{NSLocalizedDescriptionKey: message}];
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

+ (nullable NSDictionary *)stateSnapshotWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *folder = WDLibrary();
    sqlite3 *db = WDOpenState(folder, NO);
    // No reader has opened yet on a fresh installation. Only the existing
    // checked creation/migration path may initialize a missing learning DB.
    if (!db && WDKind([folder URLByAppendingPathComponent:@"user_state.sqlite"]) == WDMissing)
        db = WDOpenState(folder, YES);
    NSDictionary *state = nil;
    if (db && sqlite3_exec(db, "BEGIN", NULL, NULL, NULL) == SQLITE_OK) {
        state = WDReadState(db);
        if (!state || sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            state = nil;
        }
    }
    sqlite3_close(db);
    if (!state) WDStateError(error, 3, @"学习记录暂不可读，无法生成完整快照。");
    return state;
}

+ (BOOL)applyState:(NSDictionary *)merged ifUnchanged:(NSDictionary *)baseline error:(NSError **)error
{
    if (error) *error = nil;
    sqlite3 *db = WDOpenState(WDLibrary(), YES);
    BOOL ok = NO;
    if (db && [merged isKindOfClass:[NSDictionary class]] && [baseline isKindOfClass:[NSDictionary class]] &&
        sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) == SQLITE_OK) {
        // A reader may have saved between backup creation and the write lock.
        // Compare the raw snapshot from this storage layer, not a re-sorted wire document.
        NSDictionary *current = WDReadState(db);
        if (![current isEqualToDictionary:baseline]) {
            WDStateError(error, 4, @"学习记录已变化或无法读取，请重新导入。");
        } else {
            ok = WDApplyRows(db, YES, current[@"vocab"], merged[@"vocab"]) &&
                 WDApplyRows(db, NO, current[@"reading_progress"], merged[@"reading_progress"]) &&
                 sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
        }
        if (!ok) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    }
    sqlite3_close(db);
    if (!ok && error && !*error) WDStateError(error, 5, @"未能合并学习记录，未保存更改。");
    return ok;
}

+ (BOOL)updateRating:(NSString *)rating forWord:(NSString *)key error:(NSError **)error
{
    if (error) *error = nil;
    sqlite3 *db = WDOpenState(WDLibrary(), YES);
    sqlite3_stmt *statement = NULL;
    // Update only these two columns. Never fabricate an anchor from the review
    // screen or lose an existing one, even when its original book is offline.
    BOOL ok = db && WDRating(rating) && key.length &&
        sqlite3_prepare_v2(db, "UPDATE vocab SET rating=?1,updated_at=MAX(updated_at+1,?2) "
                               "WHERE word_key=?3 AND typeof(updated_at)='integer' AND updated_at BETWEEN 0 AND ?4",
                           -1, &statement, NULL) == SQLITE_OK &&
        WDBindText(statement, 1, rating) && sqlite3_bind_int64(statement, 2, WDNowMilliseconds()) == SQLITE_OK &&
        WDBindText(statement, 3, key) && sqlite3_bind_int64(statement, 4, WDMaxEpoch - 1) == SQLITE_OK &&
        sqlite3_step(statement) == SQLITE_DONE && sqlite3_changes(db) == 1;
    sqlite3_finalize(statement);
    sqlite3_close(db);
    if (!ok) WDStateError(error, 6, @"未能更新评级，请刷新生词本后重试。");
    return ok;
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
    NSDictionary *sample = WDCatalogEntry(nil, nil, state);
    sqlite3_close(state);
    NSArray *catalog = [byID.allValues sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"updatedAt" ascending:NO],
        [NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"bookID" ascending:YES]
    ]];
    // A recent sample must not outrank external books or replace a matching import.
    if (sample && !byID[sample[@"bookID"]]) catalog = [catalog arrayByAddingObject:sample];
    if (error && (!files || !catalog.count)) {
        *error = failure ?: [NSError errorWithDomain:@"com.fuchenw.worddrizzle.storage" code:2 userInfo:@{
            NSLocalizedDescriptionKey: catalog.count ? @"无法访问书架目录，暂时展示示例书。" : @"无法读取书架或示例书。"
        }];
    }
    return catalog;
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

- (NSDictionary<NSString *, NSString *> *)ratingsForPhraseKeys:(NSArray<NSString *> *)keys
{
    if (!_state || !keys.count) return @{};
    // Reuse one bounded primary-key query. Clear bindings so an incomplete last
    // batch cannot inherit earlier keys. No context or full vocabulary scan.
    NSUInteger width = MIN(keys.count, 128u);
    NSMutableString *sql = [NSMutableString stringWithString:@"SELECT word_key,rating FROM vocab WHERE word_key IN (?"];
    for (NSUInteger i = 1; i < width; ++i) [sql appendString:@",?"];
    [sql appendString:@") AND rating IN ('1','2','3','4','5')"];

    sqlite3_stmt *statement = NULL;
    BOOL ok = sqlite3_prepare_v2(_state, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK;
    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    for (NSUInteger base = 0; ok && base < keys.count; base += width) {
        @autoreleasepool {
            ok = sqlite3_reset(statement) == SQLITE_OK && sqlite3_clear_bindings(statement) == SQLITE_OK;
            NSUInteger count = MIN(width, keys.count - base);
            for (NSUInteger i = 0; ok && i < count; ++i) {
                NSString *key = keys[base + i];
                if ([key containsString:@" "]) ok = WDBindText(statement, (int)i + 1, key);
            }
            int status;
            while (ok && (status = sqlite3_step(statement)) == SQLITE_ROW) {
                NSString *key = WDText(statement, 0), *rating = WDText(statement, 1);
                if (key.length && rating.length) matches[key] = rating;
            }
            ok = ok && status == SQLITE_DONE;
        }
    }
    sqlite3_finalize(statement);
    return ok ? [matches copy] : @{};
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
