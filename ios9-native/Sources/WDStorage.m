#import "WDLearningStore.h"
#import "WDStorage.h"
#import <UIKit/UIKit.h>
#import <sqlite3.h>
#import <errno.h>
#import <fcntl.h>
#import <math.h>
#import <pthread.h>
#import <sys/stat.h>
#import <unistd.h>
#import <limits.h>
#import <stddef.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

NSString * const WDDictionaryCatalogChangedNotification = @"WD.dictionary.catalogChanged";

static pthread_mutex_t WDGenerationLock = PTHREAD_MUTEX_INITIALIZER;
static uint64_t WDCatalogGeneration = 1;
static uint64_t WDMemoryWarningGeneration = 1;

static uint64_t WDBumpCatalogGeneration(void)
{
    pthread_mutex_lock(&WDGenerationLock);
    uint64_t next = ++WDCatalogGeneration;
    pthread_mutex_unlock(&WDGenerationLock);
    return next;
}

static uint64_t WDCurrentCatalogGeneration(void)
{
    pthread_mutex_lock(&WDGenerationLock);
    uint64_t current = WDCatalogGeneration;
    pthread_mutex_unlock(&WDGenerationLock);
    return current;
}

static uint64_t WDBumpMemoryWarningGeneration(void)
{
    pthread_mutex_lock(&WDGenerationLock);
    uint64_t next = ++WDMemoryWarningGeneration;
    pthread_mutex_unlock(&WDGenerationLock);
    return next;
}

static uint64_t WDCurrentMemoryWarningGeneration(void)
{
    pthread_mutex_lock(&WDGenerationLock);
    uint64_t current = WDMemoryWarningGeneration;
    pthread_mutex_unlock(&WDGenerationLock);
    return current;
}

static const NSUInteger WDMaxDetailPoolSize = 3;

typedef struct {
    dev_t dev;
    ino_t ino;
    off_t size;
    time_t mtimeSec;
    long mtimeNsec;
} WDFileStamp;

static BOOL WDReadFileStamp(NSURL *url, WDFileStamp *stampOut)
{
    NSString *path = url.path;
    // A trailing slash makes lstat follow a directory symlink on POSIX.
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    if (!url.isFileURL || !path.length || !path.fileSystemRepresentation) return NO;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode) || st.st_nlink != 1) return NO;
    if (stampOut) {
        stampOut->dev = st.st_dev;
        stampOut->ino = st.st_ino;
        stampOut->size = st.st_size;
        stampOut->mtimeSec = st.st_mtimespec.tv_sec;
        stampOut->mtimeNsec = st.st_mtimespec.tv_nsec;
    }
    return YES;
}

static BOOL WDFileStampEqual(WDFileStamp a, WDFileStamp b)
{
    return a.dev == b.dev && a.ino == b.ino && a.size == b.size &&
           a.mtimeSec == b.mtimeSec && a.mtimeNsec == b.mtimeNsec;
}

@interface WDDetailConnection : NSObject
@property (nonatomic, copy) NSString *dictionaryID;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) WDFileStamp stamp;
@property (nonatomic) sqlite3 *db;
- (void)close;
@end

@implementation WDDetailConnection
- (void)close
{
    if (_db) {
        sqlite3_close(_db);
        _db = NULL;
    }
}
- (void)dealloc
{
    [self close];
}
@end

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

// Additive extension of the WDST database; JSON v2 is NOT a new book or
// dictionary schema version. Never rebuild vocab or copy user rows to migrate.
static const char WDLookupMigration[] =
    "ALTER TABLE vocab ADD COLUMN lookup_count INTEGER NOT NULL DEFAULT 0 "
    "CHECK(typeof(lookup_count)='integer' AND lookup_count BETWEEN 0 AND 9007199254740991);";

static const char WDExtensionSchema[] =
    "CREATE TABLE IF NOT EXISTS folders ("
    "folder_id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, sort_order INTEGER NOT NULL DEFAULT 0,"
    "created_at INTEGER NOT NULL);"
    "CREATE TABLE IF NOT EXISTS book_meta ("
    "book_id TEXT PRIMARY KEY NOT NULL, folder_id TEXT, cover_cached INTEGER NOT NULL DEFAULT 0 CHECK(cover_cached IN (0,1)),"
    "last_opened_at INTEGER NOT NULL DEFAULT 0, vocab_rate REAL CHECK(vocab_rate BETWEEN 0 AND 1));"
    "CREATE TABLE IF NOT EXISTS vocab_events ("
    "id INTEGER PRIMARY KEY AUTOINCREMENT, word_key TEXT NOT NULL, old_rating TEXT, new_rating TEXT NOT NULL,"
    "book_id TEXT, created_at INTEGER NOT NULL);"
    "CREATE TABLE IF NOT EXISTS reading_sessions ("
    "id INTEGER PRIMARY KEY AUTOINCREMENT, book_id TEXT NOT NULL, date_key TEXT NOT NULL,"
    "duration_sec INTEGER NOT NULL, chars_read INTEGER NOT NULL);"
    "CREATE TABLE IF NOT EXISTS bookmarks ("
    "bookmark_id TEXT PRIMARY KEY NOT NULL, book_id TEXT NOT NULL, chapter_id INTEGER NOT NULL,"
    "char_offset INTEGER NOT NULL, note TEXT, created_at INTEGER NOT NULL);"
    "CREATE TABLE IF NOT EXISTS pending_lookups (word_key TEXT PRIMARY KEY NOT NULL,"
    "lookup_count INTEGER NOT NULL CHECK(typeof(lookup_count)='integer' AND lookup_count BETWEEN 1 AND 9007199254740991));";

static const char WDTitleMigration[] = "ALTER TABLE vocab ADD COLUMN book_title TEXT;";

static BOOL WDHasTitle(sqlite3 *db)
{
    sqlite3_stmt *stmt = NULL;
    BOOL found = NO;
    if (sqlite3_prepare_v2(db, "PRAGMA table_info(vocab)", -1, &stmt, NULL) == SQLITE_OK)
        while (sqlite3_step(stmt) == SQLITE_ROW)
            if ([WDText(stmt, 1) isEqual:@"book_title"]) { found = YES; break; }
    sqlite3_finalize(stmt);
    return found;
}

static BOOL WDStateShape(sqlite3 *db, BOOL hasLookup)
{
    NSArray *columns = @[@"word_key:TEXT:1:1", @"rating:TEXT:1:0", @"context_sentence:TEXT:0:0", @"book_id:TEXT:0:0",
                         @"chapter_index:INTEGER:0:0", @"char_offset:INTEGER:0:0", @"updated_at:INTEGER:1:0"];
    if (hasLookup) columns = [columns arrayByAddingObject:@"lookup_count:INTEGER:1:0"];
    if (hasLookup && WDHasTitle(db)) columns = [columns arrayByAddingObject:@"book_title:TEXT:0:0"];
    return WDTableShape(db, "PRAGMA table_info(vocab)", columns) &&
        WDTableShape(db, "PRAGMA table_info(reading_progress)", @[
            @"book_id:TEXT:1:1", @"chapter_index:INTEGER:1:0", @"para_index:INTEGER:1:0",
            @"char_offset:INTEGER:1:0", @"updated_at:INTEGER:1:0"]) &&
        [WDScalar(db, "SELECT count(*) FROM sqlite_master WHERE type IN ('trigger','view')") isEqual:@0];
}

static BOOL WDExtensionsReady(sqlite3 *db)
{
    return WDTableShape(db, "PRAGMA table_info(folders)", @[
        @"folder_id:TEXT:1:1", @"name:TEXT:1:0", @"sort_order:INTEGER:1:0", @"created_at:INTEGER:1:0"]) &&
        WDTableShape(db, "PRAGMA table_info(book_meta)", @[
        @"book_id:TEXT:1:1", @"folder_id:TEXT:0:0", @"cover_cached:INTEGER:1:0",
        @"last_opened_at:INTEGER:1:0", @"vocab_rate:REAL:0:0"]) &&
        WDTableShape(db, "PRAGMA table_info(vocab_events)", @[
        @"id:INTEGER:0:1", @"word_key:TEXT:1:0", @"old_rating:TEXT:0:0", @"new_rating:TEXT:1:0",
        @"book_id:TEXT:0:0", @"created_at:INTEGER:1:0"]) &&
        WDTableShape(db, "PRAGMA table_info(reading_sessions)", @[
        @"id:INTEGER:0:1", @"book_id:TEXT:1:0", @"date_key:TEXT:1:0", @"duration_sec:INTEGER:1:0", @"chars_read:INTEGER:1:0"]) &&
        WDTableShape(db, "PRAGMA table_info(bookmarks)", @[
        @"bookmark_id:TEXT:1:1", @"book_id:TEXT:1:0", @"chapter_id:INTEGER:1:0", @"char_offset:INTEGER:1:0",
        @"note:TEXT:0:0", @"created_at:INTEGER:1:0"]);
}

static BOOL WDPrepareState(sqlite3 *db, BOOL writable)
{
    BOOL extended = WDStateShape(db, YES);
    NSArray *pending = @[@"word_key:TEXT:1:1", @"lookup_count:INTEGER:1:0"];
    if (extended && (!writable || WDHasTitle(db)) && WDExtensionsReady(db) &&
        (!writable || WDTableShape(db, "PRAGMA table_info(pending_lookups)", pending))) return YES;
    // A read-only shelf lookup or the old support-directory source must not
    // mutate a database. The first writable open upgrades it under one lock.
    if (!writable) return WDStateShape(db, NO);
    if (sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) return NO;
    // Recheck under the lock: another connection may already have upgraded.
    BOOL ok = (WDStateShape(db, YES) || (WDStateShape(db, NO) &&
               sqlite3_exec(db, WDLookupMigration, NULL, NULL, NULL) == SQLITE_OK)) &&
        (WDHasTitle(db) || sqlite3_exec(db, WDTitleMigration, NULL, NULL, NULL) == SQLITE_OK) &&
        sqlite3_exec(db, WDExtensionSchema, NULL, NULL, NULL) == SQLITE_OK &&
        WDStateShape(db, YES) && WDExtensionsReady(db) &&
        WDTableShape(db, "PRAGMA table_info(pending_lookups)", pending) &&
        sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    return ok;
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
    if (ok) ok = WDPrepareState(db, YES);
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
            if (!legacy || !WDPrepareState(legacy, NO)) {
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
    if (db && (!WDPrepareState(db, writable) || (writable && !WDLearningPrepare(db)))) {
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

// Device-local choices are opaque keys, not paths or synced user-state fields.
// A directory entry can never alias the legacy root, even with the same name.
static NSString *const WDBriefChoice = @"WD.dictionary.brief";
static NSString *const WDDetailChoices = @"WD.dictionary.details";
static const NSUInteger WDMaxDictionaries = 16;

static sqlite3 *WDOpenDictionary(NSURL *file)
{
    // Recheck both the library and dictionaries/ before reopening a cached URL.
    NSURL *folder = file.URLByDeletingLastPathComponent;
    if (WDKind(folder.URLByDeletingLastPathComponent) != WDDirectory || WDKind(folder) != WDDirectory) return NULL;
    sqlite3 *db = WDOpenExisting(file, WDDictionaryID, NO);
    if (!db) return NULL;
    // WDDI permits 8 MiB definitions. Leave room for the other columns while
    // bounding a malformed text field even before Objective-C materializes it.
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 9 * 1024 * 1024);
    if (!WDDictionaryShape(db, YES)) {
        sqlite3_close(db);
        return NULL;
    }
    return db;
}

// Inspect direct children only. Never construct a path from defaults or from
// an untrusted dictionary's own metadata. Keep the validated URLs private.
static NSArray *WDDictionaryFiles(void)
{
    NSURL *library = WDLibrary();
    if (!library) return @[];
    NSMutableArray *files = [NSMutableArray array];
    NSURL *legacy = [library URLByAppendingPathComponent:@"dictionary.sqlite" isDirectory:NO];
    sqlite3 *db = WDOpenDictionary(legacy);
    if (db) {
        [files addObject:@{@"dictionaryID": @"legacy", @"title": @"dictionary（根目录）", @"url": legacy}];
        sqlite3_close(db);
    }
    NSURL *folder = [library URLByAppendingPathComponent:@"dictionaries" isDirectory:YES];
    if (WDKind(folder) != WDDirectory) return [files copy];
    NSDirectoryEnumerator *entries = [[NSFileManager defaultManager] enumeratorAtURL:folder
        includingPropertiesForKeys:@[] options:NSDirectoryEnumerationSkipsSubdirectoryDescendants |
            NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
    NSMutableArray *names = [NSMutableArray array];
    NSUInteger scanned = 0;
    for (NSURL *entry in entries) {
        if (++scanned > 256) break;
        NSString *name = entry.lastPathComponent;
        if ([name hasPrefix:@"."] || ![name.pathExtension.lowercaseString isEqualToString:@"sqlite"] ||
            [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound ||
            [name rangeOfString:@"/"].location != NSNotFound || [name rangeOfString:@"\\"].location != NSNotFound) continue;
        [names addObject:name];
    }
    [names sortUsingSelector:@selector(compare:)];
    NSUInteger attempted = 0;
    for (NSString *name in names) {
        if (files.count >= WDMaxDictionaries || ++attempted > 64) break;
        NSURL *url = [folder URLByAppendingPathComponent:name isDirectory:NO];
        db = WDOpenDictionary(url);
        if (!db) continue;
        sqlite3_close(db);
        NSString *key = [@"file:" stringByAppendingString:name.precomposedStringWithCanonicalMapping];
        [files addObject:@{@"dictionaryID": key, @"title": name.stringByDeletingPathExtension, @"url": url}];
    }
    return [files copy];
}

static NSDictionary *WDDictionaryForID(NSArray *files, id key)
{
    if (![key isKindOfClass:[NSString class]]) return nil;
    for (NSDictionary *file in files) if ([file[@"dictionaryID"] isEqualToString:key]) return file;
    return nil;
}

static const NSUInteger WDMaxShelfSubdirs = 128;
static const NSUInteger WDMaxShelfEntriesPerDir = 1024;

static BOOL WDIsValidFolderComponent(NSString *name)
{
    if (![name isKindOfClass:[NSString class]] || !name.length) return NO;
    if ([name hasPrefix:@"."]) return NO;
    if ([name rangeOfString:@"/"].location != NSNotFound ||
        [name rangeOfString:@"\\"].location != NSNotFound ||
        [name rangeOfString:@":"].location != NSNotFound ||
        [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) return NO;
    if ([name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) return NO;
    NSData *utf8 = [name dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    if (!utf8 || !utf8.length || utf8.length > 240 || WDHasNUL(utf8.bytes, utf8.length)) return NO;
    return YES;
}

static BOOL WDIsValidSQLiteFilename(NSString *name)
{
    if (![name isKindOfClass:[NSString class]] || !name.length) return NO;
    if ([name hasPrefix:@"."]) return NO;
    if ([name rangeOfString:@"/"].location != NSNotFound ||
        [name rangeOfString:@"\\"].location != NSNotFound ||
        [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) return NO;
    if (![name.pathExtension.lowercaseString isEqualToString:@"sqlite"]) return NO;
    NSData *utf8 = [name dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return utf8 && utf8.length > 0 && utf8.length <= 240 && !WDHasNUL(utf8.bytes, utf8.length);
}

static BOOL WDURLHasTraversalComponent(NSURL *url)
{
    if (!url.isFileURL || !url.path.length) return YES;
    for (NSString *component in url.path.pathComponents) {
        if ([component isEqualToString:@"."] || [component isEqualToString:@".."]) return YES;
    }
    return NO;
}

static NSString *WDVerifiedBookFilePath(NSURL *books, NSURL *bookURL,
                                        NSString * __autoreleasing *parentRealOut,
                                        NSString * __autoreleasing *booksRealOut)
{
    if (parentRealOut) *parentRealOut = nil;
    if (booksRealOut) *booksRealOut = nil;
    NSString *name = bookURL.lastPathComponent;
    if (!books || !bookURL || !bookURL.isFileURL || !name.length || [bookURL.path hasSuffix:@"/"] ||
        WDURLHasTraversalComponent(bookURL) || !WDIsValidSQLiteFilename(name)) return nil;
    // Compare POSIX realpath of the checked directories only (Foundation's
    // URLByResolvingSymlinksInPath strips /private from /private/var on iOS).
    // Never resolve symlinks on the book file itself so WDOpenExisting lstat-rejects symlinks.
    NSString *booksReal = WDRealDirectoryPath(books);
    NSURL *parentURL = [bookURL URLByDeletingLastPathComponent];
    NSString *parentReal = WDRealDirectoryPath(parentURL);
    if (!booksReal.length || !parentReal.length) return nil;
    NSString *verifiedParentPath = nil;
    if ([booksReal isEqualToString:parentReal]) {
        verifiedParentPath = booksReal;
    } else {
        NSString *subdirName = parentURL.lastPathComponent;
        NSURL *grandparentURL = [parentURL URLByDeletingLastPathComponent];
        NSString *grandparentReal = WDRealDirectoryPath(grandparentURL);
        if (WDIsValidFolderComponent(subdirName) && [booksReal isEqualToString:grandparentReal]) {
            NSURL *candidateDir = [NSURL fileURLWithPath:[booksReal stringByAppendingPathComponent:subdirName] isDirectory:YES];
            NSString *candidateReal = WDRealDirectoryPath(candidateDir);
            if (candidateReal.length && [candidateReal isEqualToString:parentReal]) {
                verifiedParentPath = candidateReal;
            }
        }
    }
    if (!verifiedParentPath.length) return nil;
    if (parentRealOut) *parentRealOut = verifiedParentPath;
    if (booksRealOut) *booksRealOut = booksReal;
    return [verifiedParentPath stringByAppendingPathComponent:name];
}

static NSString *WDFindBookSubdirectoryName(NSString *booksReal, NSString *folderName)
{
    if (!booksReal.length || ![folderName isKindOfClass:[NSString class]] || !folderName.length) return nil;
    NSString *targetNorm = folderName.precomposedStringWithCanonicalMapping;
    NSString *targetLower = targetNorm.lowercaseString;
    if (!WDIsValidFolderComponent(targetNorm)) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSURL *> *entries = [fm contentsOfDirectoryAtURL:[NSURL fileURLWithPath:booksReal isDirectory:YES]
                                includingPropertiesForKeys:nil
                                                   options:NSDirectoryEnumerationSkipsHiddenFiles
                                                     error:NULL];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSURL *entry in entries) {
        NSString *name = entry.lastPathComponent;
        if (!WDIsValidFolderComponent(name)) continue;
        [names addObject:name];
    }
    [names sortUsingSelector:@selector(compare:)];
    NSString *caseMatch = nil;
    NSUInteger scanned = 0;
    for (NSString *name in names) {
        if (++scanned > WDMaxShelfEntriesPerDir) break;
        NSURL *dirURL = [NSURL fileURLWithPath:[booksReal stringByAppendingPathComponent:name] isDirectory:YES];
        if (WDKind(dirURL) != WDDirectory) continue;
        NSString *norm = name.precomposedStringWithCanonicalMapping;
        if ([norm isEqualToString:targetNorm]) return name;
        if (!caseMatch && [norm.lowercaseString isEqualToString:targetLower]) caseMatch = name;
    }
    return caseMatch;
}

static NSString *WDTruncateUTF8Prefix(NSString *text, NSUInteger maxBytes)
{
    NSUInteger length = text.length;
    while (length > 0) {
        NSString *prefix = [text substringToIndex:length];
        NSData *data = [prefix dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if (data && data.length <= maxBytes) return prefix;
        NSRange prev = [text rangeOfComposedCharacterSequenceAtIndex:length - 1];
        length = prev.location;
    }
    return @"";
}

static NSString *WDUniqueDestinationPath(NSString *dirPath, NSString *fileName)
{
    if (!dirPath.length || !WDIsValidSQLiteFilename(fileName)) return nil;
    NSString *direct = [dirPath stringByAppendingPathComponent:fileName];
    NSURL *directURL = [NSURL fileURLWithPath:direct isDirectory:NO];
    if (WDKind(directURL) == WDMissing && WDNoSidecars(directURL)) return direct;
    NSString *base = [fileName stringByDeletingPathExtension];
    NSString *ext = fileName.pathExtension;
    if (!base.length || !ext.length) return nil;
    NSString *suffixTail = [@"." stringByAppendingString:ext];
    NSUInteger tailBytes = [suffixTail dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO].length;
    NSUInteger maxBaseBytes = 240 > (tailBytes + 9) ? (240 - tailBytes - 9) : 1;
    NSString *trimmedBase = WDTruncateUTF8Prefix(base, maxBaseBytes);
    if (!trimmedBase.length) trimmedBase = @"book";
    for (NSUInteger attempt = 0; attempt < 16; ++attempt) {
        NSString *tag = [[[NSUUID UUID].UUIDString substringToIndex:8] lowercaseString];
        NSString *candidateName = [NSString stringWithFormat:@"%@-%@.%@", trimmedBase, tag, ext];
        if (!WDIsValidSQLiteFilename(candidateName)) continue;
        NSString *candidate = [dirPath stringByAppendingPathComponent:candidateName];
        NSURL *candidateURL = [NSURL fileURLWithPath:candidate isDirectory:NO];
        if (WDKind(candidateURL) == WDMissing && WDNoSidecars(candidateURL)) return candidate;
    }
    return nil;
}

static BOOL WDScanBooksDirectory(NSURL *books,
                                 NSArray<NSString *> * __autoreleasing *subdirsOut,
                                 NSArray<NSDictionary<NSString *, id> *> * __autoreleasing *candidatesOut,
                                 NSError * __autoreleasing *errorOut)
{
    if (subdirsOut) *subdirsOut = @[];
    if (candidatesOut) *candidatesOut = @[];
    if (errorOut) *errorOut = nil;
    NSString *booksReal = books ? WDRealDirectoryPath(books) : nil;
    if (!booksReal.length) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *booksRealURL = [NSURL fileURLWithPath:booksReal isDirectory:YES];
    NSArray<NSURL *> *entries = [fm contentsOfDirectoryAtURL:booksRealURL
                                includingPropertiesForKeys:nil
                                                   options:NSDirectoryEnumerationSkipsHiddenFiles
                                                     error:errorOut];
    if (!entries) return NO;
    NSMutableArray<NSString *> *topNames = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSURL *entry in entries) {
        NSString *name = entry.lastPathComponent;
        if (!name.length || [name hasPrefix:@"."]) continue;
        [topNames addObject:name];
    }
    [topNames sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSLiteralSearch];
    }];
    NSMutableArray<NSString *> *subdirs = [NSMutableArray array];
    NSMutableArray<NSDictionary<NSString *, id> *> *candidates = [NSMutableArray array];
    NSUInteger topScanned = 0;
    for (NSString *name in topNames) {
        if (++topScanned > WDMaxShelfEntriesPerDir) break;
        @autoreleasepool {
            NSString *childPath = [booksReal stringByAppendingPathComponent:name];
            NSURL *childURL = [NSURL fileURLWithPath:childPath isDirectory:NO];
            WDFileKind kind = WDKind(childURL);
            if (kind == WDRegular) {
                if (WDIsValidSQLiteFilename(name)) {
                    [candidates addObject:@{@"url": childURL, @"relativePath": name}];
                }
            } else if (kind == WDDirectory) {
                if (!WDIsValidFolderComponent(name) || subdirs.count >= WDMaxShelfSubdirs) continue;
                NSString *normFolder = name.precomposedStringWithCanonicalMapping;
                [subdirs addObject:normFolder];
                NSURL *subdirURL = [NSURL fileURLWithPath:childPath isDirectory:YES];
                NSArray<NSURL *> *subEntries = [fm contentsOfDirectoryAtURL:subdirURL
                                               includingPropertiesForKeys:nil
                                                                  options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                    error:NULL];
                if (!subEntries.count) continue;
                NSMutableArray<NSString *> *subNames = [NSMutableArray arrayWithCapacity:subEntries.count];
                for (NSURL *subEntry in subEntries) {
                    NSString *subName = subEntry.lastPathComponent;
                    if (WDIsValidSQLiteFilename(subName)) [subNames addObject:subName];
                }
                [subNames sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                    return [a compare:b options:NSLiteralSearch];
                }];
                NSUInteger subScanned = 0;
                for (NSString *subName in subNames) {
                    if (++subScanned > WDMaxShelfEntriesPerDir) break;
                    NSString *filePath = [childPath stringByAppendingPathComponent:subName];
                    NSURL *fileURL = [NSURL fileURLWithPath:filePath isDirectory:NO];
                    if (WDKind(fileURL) != WDRegular) continue;
                    NSString *relPath = [NSString stringWithFormat:@"%@/%@", name, subName];
                    [candidates addObject:@{@"url": fileURL, @"relativePath": relPath, @"folderName": normFolder}];
                }
            }
        }
    }
    if (subdirsOut) *subdirsOut = [subdirs copy];
    if (candidatesOut) *candidatesOut = [candidates copy];
    return YES;
}

static sqlite3 *WDOpenBook(NSURL *books, NSURL *bookURL)
{
    NSURL *url;
    if (bookURL) {
        NSString *verified = WDVerifiedBookFilePath(books, bookURL, NULL, NULL);
        if (!verified.length) return NULL;
        url = [NSURL fileURLWithPath:verified isDirectory:NO];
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

// Reuse a single indexed lookup per book. A book may have metadata but no
// reading anchor (or vice versa). A read-only v1 shelf still shows progress.
static sqlite3_stmt *WDShelfQuery(sqlite3 *state)
{
    if (!state) return NULL;
    const char *query = WDStateShape(state, NO) ?
        "SELECT chapter_index,char_offset,updated_at,NULL,NULL,NULL FROM reading_progress WHERE book_id=?1" :
        "SELECT p.chapter_index,p.char_offset,p.updated_at,f.folder_id,m.cover_cached,m.vocab_rate "
        "FROM (SELECT ?1 AS id) AS b LEFT JOIN reading_progress AS p ON p.book_id=b.id "
        "LEFT JOIN book_meta AS m ON m.book_id=b.id LEFT JOIN folders AS f ON f.folder_id=m.folder_id";
    sqlite3_stmt *statement = NULL;
    sqlite3_prepare_v2(state, query, -1, &statement, NULL);
    return statement;
}

static void WDAttachShelfRow(NSMutableDictionary *row, NSArray *chapters, sqlite3_stmt *statement)
{
    NSString *bookID = row[@"bookID"];
    if (!statement || !WDBookID(bookID)) return;
    if (WDBindText(statement, 1, bookID) && sqlite3_step(statement) == SQLITE_ROW) {
        NSString *folderID = WDText(statement, 3);
        if (folderID.length) row[@"folderID"] = folderID;
        NSNumber *cover = WDInteger(statement, 4);
        if (cover && cover.longLongValue <= 1) row[@"coverCached"] = cover;
        int type = sqlite3_column_type(statement, 5);
        if (type == SQLITE_FLOAT || type == SQLITE_INTEGER) {
            double rate = sqlite3_column_double(statement, 5);
            if (rate >= 0 && rate <= 1) row[@"vocabRate"] = @(rate);
        }
        NSNumber *index = WDInteger(statement, 0), *offset = WDInteger(statement, 1), *updated = WDInteger(statement, 2);
        if (index && offset && updated && updated.longLongValue <= WDMaxEpoch &&
            index.unsignedLongLongValue < chapters.count &&
            offset.unsignedLongLongValue <= [chapters[index.unsignedIntegerValue][@"char_count"] unsignedLongLongValue]) {
            row[@"chapterIndex"] = index;
            row[@"updatedAt"] = updated;
            double total = 0, read = offset.doubleValue;
            for (NSUInteger i = 0; i < chapters.count; ++i) {
                double length = [chapters[i][@"char_count"] doubleValue];
                total += length;
                if (i < index.unsignedIntegerValue) read += length;
            }
            if (total > 0) row[@"progressFraction"] = @(MIN(1.0, read / total));
        }
    }
    sqlite3_reset(statement);
}

static NSDictionary *WDReadBookDescriptor(NSURL *books, NSURL *bookURL, NSArray **chaptersOut)
{
    sqlite3 *db = WDOpenBook(books, bookURL);
    if (!db) return nil;
    NSString *bookID = WDMeta(db, @"book_id"), *title = WDMeta(db, @"title");
    NSString *author = WDMeta(db, @"author");
    NSString *coverID = WDMeta(db, @"cover_asset_id");
    NSArray *chapters = WDReadChapters(db);
    sqlite3_close(db);
    if (!WDBookID(bookID) || !title.length || !chapters.count) return nil;
    NSMutableDictionary *row = [@{@"bookID": bookID, @"title": title, @"author": author ?: @"",
                                   @"chapterCount": @(chapters.count)} mutableCopy];
    if (bookURL) row[@"bookURL"] = bookURL;
    if (bookURL && WDBookID(coverID)) row[@"coverAssetID"] = coverID;
    if (chaptersOut) *chaptersOut = chapters;
    return row;
}

static BOOL WDIsWordKey(NSString *key)
{
    return key.length > 0 &&
        [key rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound;
}

static BOOL WDHasASCIILetter(NSString *text)
{
    for (NSUInteger i = 0; i < text.length; ++i) {
        unichar c = [text characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return YES;
    }
    return NO;
}

static BOOL WDIsASCIIVowel(unichar c)
{
    return c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u';
}

static NSDictionary<NSString *, id> *WDIrregularHeadwords(void)
{
    static NSDictionary<NSString *, id> *table = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = @{
            // Irregular verbs (past / past participle / irregular 3rd-person)
            @"am": @"be", @"is": @"be", @"are": @"be", @"was": @"be", @"were": @"be", @"been": @"be",
            @"arose": @"arise", @"arisen": @"arise",
            @"awoke": @"awake", @"awoken": @"awake",
            @"bore": @"bear", @"born": @"bear", @"borne": @"bear",
            @"beaten": @"beat",
            @"became": @"become",
            @"began": @"begin", @"begun": @"begin",
            @"beheld": @"behold",
            @"bent": @"bend",
            @"bestrode": @"bestride",
            @"bound": @"bind",
            @"bit": @"bite", @"bitten": @"bite",
            @"bled": @"bleed",
            @"blew": @"blow", @"blown": @"blow",
            @"broke": @"break", @"broken": @"break",
            @"bred": @"breed",
            @"brought": @"bring",
            @"built": @"build",
            @"burnt": @"burn",
            @"bought": @"buy",
            @"caught": @"catch",
            @"chose": @"choose", @"chosen": @"choose",
            @"clung": @"cling",
            @"came": @"come",
            @"crept": @"creep",
            @"dealt": @"deal",
            @"dug": @"dig",
            @"dove": @"dive",
            @"does": @"do", @"did": @"do", @"done": @"do",
            @"drew": @"draw", @"drawn": @"draw",
            @"dreamt": @"dream",
            @"drank": @"drink", @"drunk": @"drink",
            @"drove": @"drive", @"driven": @"drive",
            @"dwelt": @"dwell",
            @"ate": @"eat", @"eaten": @"eat",
            @"fell": @"fall", @"fallen": @"fall",
            @"fed": @"feed",
            @"felt": @"feel",
            @"fought": @"fight",
            @"found": @"find",
            @"fled": @"flee",
            @"flung": @"fling",
            @"flew": @"fly", @"flown": @"fly",
            @"forbade": @"forbid", @"forbad": @"forbid", @"forbidden": @"forbid",
            @"forwent": @"forgo", @"forgone": @"forgo",
            @"foresaw": @"foresee", @"foreseen": @"foresee",
            @"foregone": @"forego",
            @"forgot": @"forget", @"forgotten": @"forget",
            @"forgave": @"forgive", @"forgiven": @"forgive",
            @"forsook": @"forsake", @"forsaken": @"forsake",
            @"froze": @"freeze", @"frozen": @"freeze",
            @"got": @"get", @"gotten": @"get",
            @"gave": @"give", @"given": @"give",
            @"goes": @"go", @"went": @"go", @"gone": @"go",
            @"ground": @"grind",
            @"grew": @"grow", @"grown": @"grow",
            @"hung": @"hang",
            @"has": @"have", @"had": @"have",
            @"heard": @"hear",
            @"hewn": @"hew",
            @"hid": @"hide", @"hidden": @"hide",
            @"held": @"hold",
            @"inlaid": @"inlay",
            @"kept": @"keep",
            @"knelt": @"kneel",
            @"knew": @"know", @"known": @"know",
            @"laid": @"lay",
            @"led": @"lead",
            @"leant": @"lean",
            @"leapt": @"leap",
            @"learnt": @"learn",
            @"left": @"leave",
            @"lent": @"lend",
            @"lain": @"lie",
            @"lit": @"light",
            @"lost": @"lose",
            @"made": @"make",
            @"meant": @"mean",
            @"met": @"meet",
            @"mislain": @"mislay",
            @"mistook": @"mistake", @"mistaken": @"mistake",
            @"misunderstood": @"misunderstand",
            @"outdid": @"outdo", @"outdone": @"outdo",
            @"outgrew": @"outgrow", @"outgrown": @"outgrow",
            @"overcame": @"overcome",
            @"overdid": @"overdo", @"overdone": @"overdo",
            @"overheard": @"overhear",
            @"overslept": @"oversleep",
            @"overtook": @"overtake", @"overtaken": @"overtake",
            @"overthrew": @"overthrow", @"overthrown": @"overthrow",
            @"paid": @"pay",
            @"pled": @"plead",
            @"proven": @"prove",
            @"rebuilt": @"rebuild",
            @"remade": @"remake",
            @"repaid": @"repay",
            @"resold": @"resell",
            @"retold": @"retell",
            @"rewrote": @"rewrite", @"rewritten": @"rewrite",
            @"rode": @"ride", @"ridden": @"ride",
            @"rang": @"ring", @"rung": @"ring",
            @"rose": @"rise", @"risen": @"rise",
            @"ran": @"run",
            @"said": @"say",
            @"saw": @"see", @"seen": @"see",
            @"sawn": @"saw",
            @"sought": @"seek",
            @"sold": @"sell",
            @"sent": @"send",
            @"sewn": @"sew",
            @"shook": @"shake", @"shaken": @"shake",
            @"shone": @"shine",
            @"shot": @"shoot",
            @"shown": @"show",
            @"shrank": @"shrink", @"shrunk": @"shrink", @"shrunken": @"shrink",
            @"sang": @"sing", @"sung": @"sing",
            @"sank": @"sink", @"sunk": @"sink", @"sunken": @"sink",
            @"sat": @"sit",
            @"slew": @"slay", @"slain": @"slay",
            @"slept": @"sleep",
            @"slid": @"slide",
            @"slung": @"sling",
            @"slunk": @"slink",
            @"smelt": @"smell",
            @"sown": @"sow",
            @"spoke": @"speak", @"spoken": @"speak",
            @"sped": @"speed",
            @"spelt": @"spell",
            @"spent": @"spend",
            @"spilt": @"spill",
            @"spun": @"spin",
            @"spat": @"spit",
            @"spoilt": @"spoil",
            @"sprang": @"spring", @"sprung": @"spring",
            @"stood": @"stand",
            @"stole": @"steal", @"stolen": @"steal",
            @"stuck": @"stick",
            @"stung": @"sting",
            @"stank": @"stink", @"stunk": @"stink",
            @"strewn": @"strew",
            @"strode": @"stride", @"stridden": @"stride",
            @"struck": @"strike", @"stricken": @"strike",
            @"strung": @"string",
            @"strove": @"strive", @"striven": @"strive",
            @"swore": @"swear", @"sworn": @"swear",
            @"swept": @"sweep",
            @"swollen": @"swell",
            @"swam": @"swim", @"swum": @"swim",
            @"swung": @"swing",
            @"took": @"take", @"taken": @"take",
            @"taught": @"teach",
            @"tore": @"tear", @"torn": @"tear",
            @"told": @"tell",
            @"thought": @"think",
            @"throve": @"thrive", @"thriven": @"thrive",
            @"threw": @"throw", @"thrown": @"throw",
            @"trod": @"tread", @"trodden": @"tread",
            @"underlaid": @"underlay",
            @"underpaid": @"underpay",
            @"undersold": @"undersell",
            @"underwent": @"undergo", @"undergone": @"undergo",
            @"understood": @"understand",
            @"undertook": @"undertake", @"undertaken": @"undertake",
            @"undid": @"undo", @"undone": @"undo",
            @"unwound": @"unwind",
            @"upbuilt": @"upbuild",
            @"upheld": @"uphold",
            @"woke": @"wake", @"woken": @"wake",
            @"wore": @"wear", @"worn": @"wear",
            @"wove": @"weave", @"woven": @"weave",
            @"wept": @"weep",
            @"won": @"win",
            @"wound": @"wind",
            @"withdrew": @"withdraw", @"withdrawn": @"withdraw",
            @"withheld": @"withhold",
            @"withstood": @"withstand",
            @"wrought": @"work",
            @"wrung": @"wring",
            @"wrote": @"write", @"written": @"write",

            // Irregular plurals (including common -f/-fe and Greek/Latin plurals)
            @"children": @"child", @"mice": @"mouse", @"men": @"man", @"women": @"woman",
            @"feet": @"foot", @"teeth": @"tooth", @"geese": @"goose", @"oxen": @"ox",
            @"people": @"person", @"lice": @"louse", @"dice": @"die", @"brethren": @"brother",
            @"leaves": @[@"leaf", @"leave"], @"wolves": @"wolf", @"knives": @"knife",
            @"lives": @[@"life", @"live"], @"wives": @"wife", @"halves": @[@"half", @"halve"],
            @"calves": @"calf", @"loaves": @"loaf", @"shelves": @[@"shelf", @"shelve"],
            @"thieves": @"thief", @"elves": @"elf", @"scarves": @"scarf", @"selves": @"self",
            @"sheaves": @"sheaf", @"hooves": @"hoof", @"wharves": @"wharf", @"dwarves": @"dwarf",
            @"criteria": @"criterion", @"phenomena": @"phenomenon",
            @"indices": @"index", @"matrices": @"matrix", @"vertices": @"vertex",
            @"appendices": @"appendix", @"analyses": @"analysis", @"crises": @"crisis",
            @"bases": @[@"basis", @"base"], @"theses": @"thesis", @"axes": @[@"axis", @"axe"],
            @"diagnoses": @"diagnosis", @"hypotheses": @"hypothesis",
            @"parentheses": @"parenthesis", @"oases": @"oasis", @"ellipses": @"ellipsis",
            @"synopses": @"synopsis", @"stimuli": @"stimulus", @"fungi": @"fungus",
            @"cacti": @"cactus", @"nuclei": @"nucleus", @"radii": @"radius",
            @"alumni": @"alumnus", @"syllabi": @"syllabus", @"data": @"datum",
            @"strata": @"stratum", @"media": @"medium", @"curricula": @"curriculum",
            @"memoranda": @"memorandum", @"bacteria": @"bacterium", @"formulae": @"formula",
            @"antennae": @"antenna", @"larvae": @"larva", @"vertebrae": @"vertebra",
            @"nebulae": @"nebula",

            // Irregular comparatives & superlatives
            @"better": @"good", @"best": @"good",
            @"worse": @"bad", @"worst": @"bad",
            @"further": @"far", @"farther": @"far", @"furthest": @"far", @"farthest": @"far",
            @"elder": @"old", @"eldest": @"old",
            @"less": @"little", @"lesser": @"little", @"least": @"little",
            @"more": @"much", @"most": @"much"
        };
    });
    return table;
}

static void WDAddSuffixStemCandidates(NSMutableOrderedSet<NSString *> *words, NSString *stem, BOOL allowIE)
{
    if (stem.length >= 2 && [stem hasSuffix:@"i"])
        [words addObject:[[stem substringToIndex:stem.length - 1] stringByAppendingString:@"y"]];
    if (allowIE && stem.length >= 2 && [stem hasSuffix:@"y"])
        [words addObject:[[stem substringToIndex:stem.length - 1] stringByAppendingString:@"ie"]];
    if (stem.length > 2) {
        unichar last = [stem characterAtIndex:stem.length - 1];
        if (last == [stem characterAtIndex:stem.length - 2] && !WDIsASCIIVowel(last) &&
            last != 's' && last != 'l' && last != 'f' && last != 'z')
            [words addObject:[stem substringToIndex:stem.length - 1]];
    }
    unichar tail = [stem characterAtIndex:stem.length - 1];
    unichar prior = [stem characterAtIndex:stem.length - 2];
    BOOL restore = ((WDIsASCIIVowel(prior) && !WDIsASCIIVowel(tail) &&
        tail != 'w' && tail != 'x' && tail != 'y') ||
        tail == 'c' || tail == 'g' || tail == 'v' || tail == 'z') && tail != prior;
    if (!restore) [words addObject:stem];
    [words addObject:[stem stringByAppendingString:@"e"]];
    if (restore) [words addObject:stem];
}

// Exact spelling always wins within each source. Derive deterministic English
// base-form candidates as fallback only; phrases never enter suffix stripping.
static NSArray<NSString *> *WDHeadwords(NSString *key)
{
    static NSCharacterSet *nonWord = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        nonWord = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz’'"] invertedSet];
    });
    if (key.length < 2 || key.length > 64 || !WDIsWordKey(key) ||
        [key rangeOfCharacterFromSet:nonWord].location != NSNotFound) return @[key];

    NSMutableOrderedSet<NSString *> *words = [NSMutableOrderedSet orderedSetWithObject:key];
    id irregular = WDIrregularHeadwords()[key];
    if ([irregular isKindOfClass:[NSString class]]) {
        [words addObject:irregular];
    } else if ([irregular isKindOfClass:[NSArray class]]) {
        [words addObjectsFromArray:irregular];
    }
    if (key.length < 3) return words.array;

    if ([key hasSuffix:@"'s"] || [key hasSuffix:@"’s"]) {
        [words addObject:[key substringToIndex:key.length - 2]];
    } else if ([key hasSuffix:@"s"] && ![key hasSuffix:@"ss"]) {
        if (key.length > 4 && [key hasSuffix:@"ies"])
            [words addObject:[[key substringToIndex:key.length - 3] stringByAppendingString:@"y"]];
        if (key.length > 4 && [key hasSuffix:@"ves"]) {
            NSString *prefix = [key substringToIndex:key.length - 3];
            [words addObject:[prefix stringByAppendingString:@"f"]];
            [words addObject:[prefix stringByAppendingString:@"fe"]];
        }
        [words addObject:[key substringToIndex:key.length - 1]];
        if (key.length > 3 && [key hasSuffix:@"es"]) [words addObject:[key substringToIndex:key.length - 2]];
    } else if ([key hasSuffix:@"ed"] || [key hasSuffix:@"ing"]) {
        NSUInteger suffix = [key hasSuffix:@"ed"] ? 2 : 3;
        if (key.length >= suffix + 2) {
            NSString *stem = [key substringToIndex:key.length - suffix];
            WDAddSuffixStemCandidates(words, stem, suffix == 3 && stem.length == 2);
        }
    } else if ([key hasSuffix:@"er"] || [key hasSuffix:@"est"]) {
        NSUInteger suffix = [key hasSuffix:@"er"] ? 2 : 3;
        if (key.length >= suffix + 2) {
            NSString *stem = [key substringToIndex:key.length - suffix];
            WDAddSuffixStemCandidates(words, stem, NO);
        }
    }
    return words.array;
}

// Reuse the primary-key statement on the scroll path. Never project detail
// there; on a tap display at most 64K Unicode scalars per external dictionary.
static NSDictionary *WDLookup(sqlite3 *db, BOOL shared, sqlite3_stmt **briefCache, NSArray<NSString *> *words)
{
    if (!db) return nil;
    const char *query = briefCache ?
        "SELECT headword,lemma,freq_rank,brief_zh FROM dictionary WHERE headword=?1" : shared ?
        "SELECT headword,lemma,freq_rank,brief_zh,substr(detail_text,1,65537) FROM dictionary WHERE headword=?1"
        " AND typeof(detail_text)='text' AND instr(CAST(detail_text AS BLOB),X'00')=0" :
        "SELECT headword,lemma,freq_rank,brief_zh,detail_json FROM dictionary WHERE headword=?1";
    sqlite3_stmt *statement = briefCache ? *briefCache : NULL;
    NSDictionary *result = nil;
    if (statement || sqlite3_prepare_v2(db, query, -1, &statement, NULL) == SQLITE_OK) {
        for (NSString *word in words) {
            if (sqlite3_reset(statement) != SQLITE_OK || !WDBindText(statement, 1, word)) break;
            if (sqlite3_step(statement) != SQLITE_ROW) continue;
            if (shared && (sqlite3_column_type(statement, 0) != SQLITE_TEXT || sqlite3_column_type(statement, 1) != SQLITE_TEXT ||
                           sqlite3_column_type(statement, 3) != SQLITE_TEXT ||
                           sqlite3_column_bytes(statement, 0) > 4096 || sqlite3_column_bytes(statement, 1) > 4096 ||
                           sqlite3_column_bytes(statement, 3) > 512)) continue;
            NSString *headword = WDText(statement, 0), *lemma = WDText(statement, 1);
            id rank = sqlite3_column_type(statement, 2) == SQLITE_NULL ? [NSNull null] : WDInteger(statement, 2);
            NSString *brief = WDText(statement, 3);
            if (![headword isEqualToString:word] || !lemma.length || !rank || !brief) continue;
            if (briefCache) {
                result = @{@"headword": headword, @"lemma": lemma, @"freq_rank": rank, @"brief_zh": brief};
            } else {
                NSString *detail = WDText(statement, 4);
                if (!detail) continue;
                if (shared && detail.length > 65536) {
                    NSRange end = [detail rangeOfComposedCharacterSequenceAtIndex:65536];
                    detail = [[detail substringToIndex:end.location] stringByAppendingString:@"\n…（长词条已截取）"];
                }
                result = @{@"headword": headword, @"lemma": lemma, @"freq_rank": rank,
                           @"brief_zh": brief, (shared ? @"detail_text" : @"detail_json"): detail};
            }
            break;
        }
    }
    if (briefCache && statement) {
        sqlite3_reset(statement); // release the read lock, including after a hit
        sqlite3_clear_bindings(statement);
        *briefCache = statement;
    } else sqlite3_finalize(statement);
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

// All SQL identifiers come from this fixed internal schema, never a JSON key.
// The first field is the primary key.
static NSArray *WDStateTables(void)
{
    return @[@"vocab", @"reading_progress", @"folders", @"book_meta", @"vocab_events",
             @"reading_sessions", @"bookmarks"];
}

static NSArray *WDStateFields(NSString *table)
{
    if ([table isEqual:@"vocab"])
        return @[@"word_key", @"rating", @"context_sentence", @"book_id", @"chapter_index",
                 @"char_offset", @"updated_at", @"lookup_count", @"book_title"];
    if ([table isEqual:@"reading_progress"])
        return @[@"book_id", @"chapter_index", @"para_index", @"char_offset", @"updated_at"];
    if ([table isEqual:@"folders"]) return @[@"folder_id", @"name", @"sort_order", @"created_at"];
    if ([table isEqual:@"book_meta"]) return @[@"book_id", @"folder_id", @"cover_cached", @"last_opened_at", @"vocab_rate"];
    if ([table isEqual:@"vocab_events"]) return @[@"id", @"word_key", @"old_rating", @"new_rating", @"book_id", @"created_at"];
    if ([table isEqual:@"reading_sessions"]) return @[@"id", @"book_id", @"date_key", @"duration_sec", @"chars_read"];
    return @[@"bookmark_id", @"book_id", @"chapter_id", @"char_offset", @"note", @"created_at"];
}

static BOOL WDNonempty(id text)
{
    return [text isKindOfClass:[NSString class]] && WDWordKey(text).length > 0;
}

static BOOL WDDateKey(NSString *date)
{
    if (![date isKindOfClass:[NSString class]] || date.length != 10) return NO;
    unsigned ymd = 0;
    for (NSUInteger i = 0; i < 10; ++i) {
        unichar c = [date characterAtIndex:i];
        if (i == 4 || i == 7) { if (c != '-') return NO; }
        else if (c < '0' || c > '9') return NO;
        else ymd = ymd * 10 + (c - '0');
    }
    unsigned year = ymd / 10000, month = ymd / 100 % 100, day = ymd % 100;
    if (!year || !month || month > 12 || !day) return NO;
    const unsigned days[] = {0,31,28,31,30,31,30,31,31,30,31,30,31};
    BOOL leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return day <= days[month] + (month == 2 && leap);
}

static BOOL WDStateRow(NSDictionary *row, NSString *table, NSArray *fields)
{
    if (![row isKindOfClass:[NSDictionary class]] || row.count != fields.count) return NO;
    id absent = [NSNull null], book = row[@"book_id"];
    BOOL hasBook = [book isKindOfClass:[NSString class]] && WDBookID(book);
    if ([table isEqual:@"folders"])
        return WDNonempty(row[@"folder_id"]) && WDNonempty(row[@"name"]) &&
            WDStateNumber(row[@"sort_order"]) && WDStateNumber(row[@"created_at"]);
    if ([table isEqual:@"book_meta"]) {
        id rate = row[@"vocab_rate"];
        return hasBook && (row[@"folder_id"] == absent || WDNonempty(row[@"folder_id"])) &&
            WDStateNumber(row[@"cover_cached"]) && [row[@"cover_cached"] longLongValue] <= 1 &&
            WDStateNumber(row[@"last_opened_at"]) && (rate == absent ||
            ([rate isKindOfClass:[NSNumber class]] && ![rate isMemberOfClass:[[NSNumber numberWithBool:YES] class]] &&
             [rate doubleValue] >= 0 && [rate doubleValue] <= 1));
    }
    if ([table isEqual:@"bookmarks"])
        return hasBook && WDNonempty(row[@"bookmark_id"]) && WDStateNumber(row[@"chapter_id"]) &&
            WDStateNumber(row[@"char_offset"]) && WDStateNumber(row[@"created_at"]) &&
            (row[@"note"] == absent || [row[@"note"] isKindOfClass:[NSString class]]);
    if ([table isEqual:@"reading_sessions"])
        return hasBook && WDStateNumber(row[@"id"]) && [row[@"id"] longLongValue] > 0 &&
            WDDateKey(row[@"date_key"]) && WDStateNumber(row[@"duration_sec"]) && WDStateNumber(row[@"chars_read"]);
    if ([table isEqual:@"vocab_events"] || [table isEqual:@"vocab"]) {
        NSString *key = row[@"word_key"];
        if (!WDNonempty(key) || [key compare:WDWordKey(key) options:NSLiteralSearch] != NSOrderedSame) return NO;
        if ([table isEqual:@"vocab_events"]) {
            id old = row[@"old_rating"], next = row[@"new_rating"];
            return (book == absent || hasBook) && WDStateNumber(row[@"id"]) && [row[@"id"] longLongValue] > 0 &&
                (old == absent || (WDNonempty(old) && WDRating(old))) && WDNonempty(next) &&
                WDRating(next) && WDStateNumber(row[@"created_at"]);
        }
        if (!WDNonempty(row[@"rating"]) || !WDRating(row[@"rating"]) ||
            !WDStateNumber(row[@"lookup_count"]) ||
            (row[@"book_title"] != absent && ![row[@"book_title"] isKindOfClass:[NSString class]]) ||
            (row[@"context_sentence"] != absent && ![row[@"context_sentence"] isKindOfClass:[NSString class]])) return NO;
        if (book == absent) return row[@"chapter_index"] == absent &&
            row[@"char_offset"] == absent && WDStateNumber(row[@"updated_at"]);
    } else if (!WDStateNumber(row[@"para_index"])) return NO;
    return hasBook && WDStateNumber(row[@"chapter_index"]) && WDStateNumber(row[@"char_offset"]) &&
        WDStateNumber(row[@"updated_at"]);
}

static NSArray *WDStateRows(sqlite3 *db, NSString *table, NSArray *fields)
{
    NSString *projection = [fields componentsJoinedByString:@","];
    if ([table isEqual:@"vocab"] && !WDHasTitle(db)) {
        projection = [projection stringByReplacingOccurrencesOfString:@"book_title" withString:@"NULL AS book_title"];
        if (WDStateShape(db, NO)) projection = [projection stringByReplacingOccurrencesOfString:@"lookup_count" withString:@"0 AS lookup_count"];
    }
    NSString *query = [NSString stringWithFormat:@"SELECT %@ FROM %@ ORDER BY %@ COLLATE BINARY", projection, table, fields.firstObject];
    sqlite3_stmt *statement = NULL;
    NSMutableArray *rows = [NSMutableArray array];
    int status = sqlite3_prepare_v2(db, query.UTF8String, -1, &statement, NULL);
    if (status == SQLITE_OK) {
        while ((status = sqlite3_step(statement)) == SQLITE_ROW) {
            @autoreleasepool {
                NSMutableDictionary *row = [NSMutableDictionary dictionary];
                for (int i = 0; i < (int)fields.count; ++i) {
                    id value = nil;
                    switch (sqlite3_column_type(statement, i)) {
                        case SQLITE_NULL: value = [NSNull null]; break;
                        case SQLITE_TEXT: value = WDText(statement, i); break;
                        case SQLITE_INTEGER: value = WDInteger(statement, i); break;
                        case SQLITE_FLOAT:
                            if ([fields[i] isEqual:@"vocab_rate"]) value = @(sqlite3_column_double(statement, i));
                            break;
                    }
                    if (!value) break;
                    row[fields[i]] = value;
                }
                if (!WDStateRow(row, table, fields)) break;
                [rows addObject:[row copy]];
            }
        }
    }
    sqlite3_finalize(statement);
    return status == SQLITE_DONE ? [rows copy] : nil;
}

static NSDictionary *WDReadState(sqlite3 *db)
{
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    for (NSString *table in WDStateTables()) {
        NSArray *rows = WDStateRows(db, table, WDStateFields(table));
        if (!rows) return nil;
        state[table] = rows;
    }
    return [state copy];
}

static BOOL WDCanUpdate(NSString *table, NSDictionary *prior, NSDictionary *row)
{
    // Event/session IDs are local keys. WDExchange remaps collisions before
    // entering the transaction. Never allow a merge to rewrite local history.
    if ([table isEqual:@"vocab_events"] || [table isEqual:@"reading_sessions"]) return NO;
    if ([table isEqual:@"vocab"] && prior[@"lookup_count"]) {
        if ([row[@"lookup_count"] longLongValue] < [prior[@"lookup_count"] longLongValue]) return NO;
        if ([row[@"updated_at"] isEqual:prior[@"updated_at"]]) {
            // Older remote content may still contribute a larger lookup count.
            NSMutableDictionary *copy = [prior mutableCopy];
            copy[@"lookup_count"] = row[@"lookup_count"];
            if (prior[@"book_title"] == NSNull.null) copy[@"book_title"] = row[@"book_title"];
            return [copy isEqualToDictionary:row];
        }
    }
    NSString *time = [table isEqual:@"book_meta"] ? @"last_opened_at" :
        ([table isEqual:@"folders"] || [table isEqual:@"bookmarks"]) ? @"created_at" : @"updated_at";
    return [row[time] longLongValue] > [prior[time] longLongValue];
}

// Use two prepared statements instead of SQLite 3.24's UPSERT (absent on
// iOS 9). Every value is bound, and omitted/duplicate local keys fail closed.
static BOOL WDApplyRows(sqlite3 *db, NSString *table, NSArray *fields, NSArray *current, NSArray *merged)
{
    if (![merged isKindOfClass:[NSArray class]] || merged.count < current.count) return NO;
    NSString *key = fields.firstObject;
    NSMutableDictionary *old = [NSMutableDictionary dictionaryWithCapacity:current.count];
    for (NSDictionary *row in current) old[row[key]] = row;
    if (old.count != current.count) return NO;
    NSMutableArray *params = [NSMutableArray array], *changes = [NSMutableArray array];
    for (NSUInteger i = 0; i < fields.count; i++) {
        NSString *param = [NSString stringWithFormat:@"?%lu", (unsigned long)(i + 1)];
        [params addObject:param];
        if (i) [changes addObject:[NSString stringWithFormat:@"%@=%@", fields[i], param]];
    }
    NSString *insert = [NSString stringWithFormat:@"INSERT INTO %@(%@) VALUES(%@)",
                        table, [fields componentsJoinedByString:@","], [params componentsJoinedByString:@","]];
    NSString *update = [NSString stringWithFormat:@"UPDATE %@ SET %@ WHERE %@=?1",
                        table, [changes componentsJoinedByString:@","], key];
    sqlite3_stmt *add = NULL, *edit = NULL;
    BOOL ok = sqlite3_prepare_v2(db, insert.UTF8String, -1, &add, NULL) == SQLITE_OK &&
        sqlite3_prepare_v2(db, update.UTF8String, -1, &edit, NULL) == SQLITE_OK;
    for (NSDictionary *row in merged) {
        if (!ok || !WDStateRow(row, table, fields)) { ok = NO; break; }
        NSDictionary *prior = old[row[key]];
        if (prior) {
            [old removeObjectForKey:row[key]];
            if ([prior isEqualToDictionary:row]) continue;
            if (!WDCanUpdate(table, prior, row)) { ok = NO; break; }
        }
        sqlite3_stmt *statement = prior ? edit : add;
        ok = sqlite3_reset(statement) == SQLITE_OK;
        for (int i = 0; ok && i < (int)fields.count; ++i) {
            id value = row[fields[i]];
            if (value == [NSNull null]) ok = sqlite3_bind_null(statement, i + 1) == SQLITE_OK;
            else if ([value isKindOfClass:[NSString class]]) ok = WDBindText(statement, i + 1, value);
            else if ([fields[i] isEqual:@"vocab_rate"]) ok = sqlite3_bind_double(statement, i + 1, [value doubleValue]) == SQLITE_OK;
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

// Only internal SQL literals and text, NULL or integer parameters.
static BOOL WDShelfWrite(sqlite3 *db, const char *sql, NSArray *parameters, BOOL requireOne)
{
    sqlite3_stmt *stmt = NULL;
    BOOL ok = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK &&
              sqlite3_bind_parameter_count(stmt) == (int)parameters.count;
    for (int i = 0; ok && i < (int)parameters.count; ++i) {
        id value = parameters[i];
        if ([value isKindOfClass:[NSNumber class]])
            ok = sqlite3_bind_int64(stmt, i + 1, [value longLongValue]) == SQLITE_OK;
        else ok = WDBindText(stmt, i + 1, value == [NSNull null] ? nil : value);
    }
    ok = ok && sqlite3_step(stmt) == SQLITE_DONE && (!requireOne || sqlite3_changes(db) == 1);
    sqlite3_finalize(stmt);
    return ok;
}

static const NSUInteger WDMaxContextSentenceCount = 3;
static const NSUInteger WDMaxContextSentenceLength = 1000;

static NSString *WDTruncateSentenceSafe(NSString *text, NSUInteger maxLength)
{
    if (text.length <= maxLength) return text;
    NSRange end = [text rangeOfComposedCharacterSequenceAtIndex:maxLength];
    return [[text substringToIndex:end.location]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// Preserve up to 3 distinct context sentences joined by " | " within the safe
// length limit while keeping the single TEXT column and JSON v2 format unchanged.
static NSString *WDMergeContextSentences(NSString *existing, NSString *incoming)
{
    NSCharacterSet *trim = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *cleanNew = [incoming isKindOfClass:[NSString class]] ?
        [incoming stringByTrimmingCharactersInSet:trim] : @"";
    NSString *cleanOld = [existing isKindOfClass:[NSString class]] ?
        [existing stringByTrimmingCharactersInSet:trim] : @"";
    if (!cleanNew.length) {
        return cleanOld.length ? WDTruncateSentenceSafe(cleanOld, WDMaxContextSentenceLength) : nil;
    }
    if (!cleanOld.length) {
        return WDTruncateSentenceSafe(cleanNew, WDMaxContextSentenceLength);
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *raw in [cleanOld componentsSeparatedByString:@" | "]) {
        NSString *piece = [raw stringByTrimmingCharactersInSet:trim];
        if (!piece.length || [parts containsObject:piece]) continue;
        [parts addObject:piece];
    }
    if (!parts.count) {
        return WDTruncateSentenceSafe(cleanNew, WDMaxContextSentenceLength);
    }

    // Check if incoming is already present or is a substring of any existing sentence.
    BOOL duplicateOrSub = ([cleanOld rangeOfString:cleanNew options:NSLiteralSearch].location != NSNotFound);
    NSUInteger upgradeIndex = NSNotFound;
    for (NSUInteger i = 0; i < parts.count; ++i) {
        NSString *piece = parts[i];
        if ([piece isEqualToString:cleanNew] || [piece rangeOfString:cleanNew options:NSLiteralSearch].location != NSNotFound) {
            duplicateOrSub = YES;
            break;
        }
        if (upgradeIndex == NSNotFound &&
            [cleanNew rangeOfString:piece options:NSLiteralSearch].location != NSNotFound) {
            upgradeIndex = i;
        }
    }
    if (!duplicateOrSub) {
        if (upgradeIndex != NSNotFound) {
            parts[upgradeIndex] = cleanNew;
        } else {
            [parts addObject:cleanNew];
        }
    }

    while (parts.count > WDMaxContextSentenceCount) {
        [parts removeObjectAtIndex:0];
    }
    NSString *joined = [parts componentsJoinedByString:@" | "];
    while (joined.length > WDMaxContextSentenceLength && parts.count > 1) {
        [parts removeObjectAtIndex:0];
        joined = [parts componentsJoinedByString:@" | "];
    }
    return WDTruncateSentenceSafe(joined, WDMaxContextSentenceLength);
}

// Both local edit paths share one transaction. Read the old rating under the
// same write lock; sync/import and lookup-only changes never enter this path.
// A review has no new anchor, so retain its sentence even for an offline book.
static BOOL WDEditRating(sqlite3 *db, NSString *key, NSString *rating, NSString *book,
                         NSString *sentence, NSInteger chapter, NSUInteger offset, NSString *title, NSString *learningKind)
{
    if (!db || !key.length || !WDRating(rating) || ![WDWordKey(key) isEqual:key] ||
        sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) return NO;
    sqlite3_stmt *stmt = NULL;
    int status = sqlite3_prepare_v2(db, "SELECT rating,book_id,updated_at,context_sentence FROM vocab WHERE word_key=?1",
                                    -1, &stmt, NULL);
    if (status == SQLITE_OK && WDBindText(stmt, 1, key)) status = sqlite3_step(stmt);
    NSString *old = nil, *source = book, *oldSentence = nil;
    sqlite3_int64 stamp = WDNowMilliseconds();
    BOOL absent = status == SQLITE_DONE;
    BOOL ok = absent && (book != nil || [learningKind isEqual:@"review"]);
    if (status == SQLITE_ROW) {
        old = WDText(stmt, 0);
        if (!book && sqlite3_column_type(stmt, 1) != SQLITE_NULL) source = WDText(stmt, 1);
        NSNumber *updated = WDInteger(stmt, 2);
        if (sqlite3_column_type(stmt, 3) != SQLITE_NULL) oldSentence = WDText(stmt, 3);
        ok = WDRating(old) && updated && updated.longLongValue <= WDMaxEpoch &&
             (book || sqlite3_column_type(stmt, 1) == SQLITE_NULL || WDBookID(source));
        if (ok) stamp = MAX(stamp, updated.longLongValue + 1);
    }
    sqlite3_finalize(stmt);
    BOOL change = ![old isEqual:rating];
    if (ok && (book || change || [learningKind isEqual:@"review"])) {
        ok = stamp <= WDMaxEpoch;
        if (ok && book) {
            NSString *mergedSentence = WDMergeContextSentences(oldSentence, sentence);
            ok = WDShelfWrite(db,
                "INSERT OR REPLACE INTO vocab (word_key,rating,context_sentence,book_id,chapter_index,char_offset,updated_at,lookup_count,book_title)"
                "VALUES (?1,?2,?3,?4,?5,?6,?7,MAX(COALESCE((SELECT lookup_count FROM vocab WHERE word_key=?1),0),"
                "COALESCE((SELECT lookup_count FROM pending_lookups WHERE word_key=?1),0)),COALESCE(?8,(SELECT book_title FROM vocab WHERE word_key=?1)))",
                @[key, rating, mergedSentence ?: NSNull.null, book, @(chapter), @(offset), @(stamp), title.length ? title : NSNull.null], YES) &&
                WDShelfWrite(db, "DELETE FROM pending_lookups WHERE word_key=?1", @[key], NO);
        } else if (ok && absent) {
            ok = WDShelfWrite(db,
                "INSERT INTO vocab(word_key,rating,updated_at,lookup_count)"
                " VALUES(?1,?2,?3,COALESCE((SELECT lookup_count FROM pending_lookups WHERE word_key=?1),0))",
                @[key,rating,@(stamp)],YES) &&
                WDShelfWrite(db,"DELETE FROM pending_lookups WHERE word_key=?1",@[key],NO);
        } else if (ok) {
            ok = WDShelfWrite(db, "UPDATE vocab SET rating=?1,updated_at=?2 WHERE word_key=?3",
                              @[rating, @(stamp), key], YES);
        }
        if (ok && change) {
            ok = WDShelfWrite(db,
                "INSERT INTO vocab_events(word_key,old_rating,new_rating,book_id,created_at) VALUES(?1,?2,?3,?4,?5)",
                @[key, old ?: NSNull.null, rating, source ?: NSNull.null, @(stamp)], YES) &&
                sqlite3_last_insert_rowid(db) <= WDMaxEpoch;
        }
    }
    if (ok && (book || change || [learningKind isEqual:@"review"]))
        ok = WDLearningRecordRating(db,key,rating,learningKind,WDNowMilliseconds(),book ? sentence : nil,book ? title : nil,book,chapter,offset);
    ok = ok && sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    return ok;
}

// Session keys are local Gregorian days, not UTC instants. Use actual day
// boundaries rather than assuming the previous/next midnight is 24 h away.
static NSString *WDLocalDay(NSCalendar *calendar, NSDate *date)
{
    NSDateComponents *c = [calendar components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay fromDate:date];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)c.year, (long)c.month, (long)c.day];
}

enum { WDHistoryDays = 90, WDGradeCount = 7 };
typedef struct {
    sqlite3_int64 midnightMS, seconds, chars, change[WDGradeCount];
} WDStudyDay;

// Stream a single word's evidence at a time. A v1 import has no event log:
// only its dated snapshot is known. Never project an undated old_rating into
// earlier days. At equal clocks the current vocab row wins (as in v2 merge).
static BOOL WDGradeChanges(sqlite3 *db, WDStudyDay *days)
{
    sqlite3_stmt *stmt = NULL;
    int status = sqlite3_prepare_v2(db,
        "SELECT word_key,rating,updated_at,0 FROM vocab UNION ALL "
        "SELECT e.word_key,e.new_rating,e.created_at,e.id FROM vocab_events e "
        "JOIN vocab v ON v.word_key=e.word_key WHERE e.created_at<v.updated_at "
        "ORDER BY 1,3,4", -1, &stmt, NULL);
    NSString *previous = nil;
    NSUInteger old = NSNotFound;
    if (status == SQLITE_OK) {
        while ((status = sqlite3_step(stmt)) == SQLITE_ROW) {
            @autoreleasepool {
                NSString *key = WDText(stmt, 0), *rating = WDText(stmt, 1);
                NSNumber *stamp = WDInteger(stmt, 2);
                if (!key.length || !WDRating(rating) || !stamp || stamp.longLongValue > WDMaxEpoch) break;
                NSUInteger grade = [@"12345wi" rangeOfString:rating options:NSLiteralSearch].location;
                // Clip older history into the opening balance. A skewed sync
                // clock cannot hide the current rating from today's chart.
                NSInteger day = 0, stop = WDHistoryDays;
                while (day + 1 < stop) {
                    NSInteger mid = (day + stop) / 2;
                    if (days[mid].midnightMS <= stamp.longLongValue) day = mid;
                    else stop = mid;
                }
                if ([key isEqual:previous]) --days[day].change[old];
                ++days[day].change[grade];
                previous = key;
                old = grade;
            }
        }
    }
    sqlite3_finalize(stmt);
    return status == SQLITE_DONE;
}

// Keep only 90 daily buckets but count the whole streak. Only immutable
// increments are summed: updating one row per day would double-count on sync.
static NSDictionary *WDStudyStats(sqlite3 *db)
{
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone localTimeZone];
    NSDate *today = [calendar startOfDayForDate:[NSDate date]];
    NSDate *yesterday = [calendar startOfDayForDate:[today dateByAddingTimeInterval:-1]];
    NSString *todayKey = WDLocalDay(calendar, today);
    if (!WDDateKey(todayKey)) return nil;
    WDStudyDay days[WDHistoryDays];
    // The pinned iOS 9 SDK cannot link the _bzero emitted for a large aggregate
    // initializer at -Os. Only the initial stores need to be volatile.
    volatile WDStudyDay *initial = days;
    NSMutableArray *dates = [NSMutableArray arrayWithCapacity:WDHistoryDays];
    NSDate *date = today;
    for (NSInteger i = WDHistoryDays - 1; i >= 0; --i) {
        days[i].midnightMS = (sqlite3_int64)(date.timeIntervalSince1970 * 1000);
        initial[i].seconds = 0;
        initial[i].chars = 0;
        for (NSUInteger grade = 0; grade < WDGradeCount; ++grade) initial[i].change[grade] = 0;
        [dates insertObject:WDLocalDay(calendar, date) atIndex:0];
        date = [calendar startOfDayForDate:[date dateByAddingTimeInterval:-1]];
    }
    if (!WDGradeChanges(db, days)) return nil;

    sqlite3_stmt *stmt = NULL;
    int status = sqlite3_prepare_v2(db,
        "SELECT date_key,duration_sec,chars_read FROM reading_sessions "
        "WHERE date_key<=?1 AND (duration_sec>0 OR chars_read>0) ORDER BY date_key DESC",
        -1, &stmt, NULL);
    sqlite3_int64 seconds = 0;
    NSUInteger streak = 0;
    NSInteger day = WDHistoryDays - 1;
    NSString *prior = nil, *expected = nil;
    if (status == SQLITE_OK && WDBindText(stmt, 1, todayKey)) {
        while ((status = sqlite3_step(stmt)) == SQLITE_ROW) {
            @autoreleasepool {
                NSString *key = WDText(stmt, 0);
                NSNumber *s = WDInteger(stmt, 1), *c = WDInteger(stmt, 2);
                if (!WDDateKey(key) || !s || !c || s.longLongValue > WDMaxEpoch || c.longLongValue > WDMaxEpoch) break;
                seconds = MIN(WDMaxEpoch, seconds + s.longLongValue);
                if (![key isEqual:prior]) {
                    if (!prior) {
                        date = [key isEqual:todayKey] ? today : yesterday;
                        expected = WDLocalDay(calendar, date);
                    }
                    if ([key isEqual:expected]) {
                        ++streak;
                        date = [calendar startOfDayForDate:[date dateByAddingTimeInterval:-1]];
                        expected = WDLocalDay(calendar, date);
                    } else expected = nil;
                    prior = key;
                    while (day >= 0 && [dates[day] compare:key] == NSOrderedDescending) --day;
                }
                if (day >= 0 && [dates[day] isEqual:key]) {
                    days[day].seconds = MIN(WDMaxEpoch, days[day].seconds + s.longLongValue);
                    days[day].chars = MIN(WDMaxEpoch, days[day].chars + c.longLongValue);
                }
            }
        }
    }
    sqlite3_finalize(stmt);
    if (status != SQLITE_DONE) return nil;

    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:WDHistoryDays];
    sqlite3_int64 counts[WDGradeCount], total = 0;
    volatile sqlite3_int64 *initialCounts = counts;
    for (NSUInteger grade = 0; grade < WDGradeCount; ++grade) initialCounts[grade] = 0;
    for (NSInteger i = 0; i < WDHistoryDays; ++i) {
        NSMutableArray *distribution = [NSMutableArray arrayWithCapacity:WDGradeCount];
        for (NSInteger k = 0; k < WDGradeCount; ++k) {
            counts[k] += days[i].change[k];
            if (counts[k] < 0) return nil;
            total += days[i].change[k];
            [distribution addObject:@(counts[k])];
        }
        [rows addObject:@{@"date": dates[i], @"seconds": @(days[i].seconds), @"chars": @(days[i].chars),
                          @"distribution": [distribution copy]}];
    }
    return @{@"seconds": @(seconds), @"total": @(total), @"mastered": @(counts[4]), @"streak": @(streak),
             @"distribution": rows.lastObject[@"distribution"], @"days": [rows copy]};
}

static NSString *WDFolderName(NSString *input, NSError **error)
{
    if ([input isKindOfClass:[NSString class]]) {
        NSString *name = [[input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                          precomposedStringWithCanonicalMapping];
        if (WDIsValidFolderComponent(name)) return name;
    }
    WDStateError(error, 8, @"文件夹名称无效，不能以点开头或包含 / \\ : 等特殊字符。");
    return nil;
}

// Opt-in, bounded English-token estimate. Use the reader's tokenizer and NFC
// keys, count repetitions, skip very long tokens and never score a clipped word.
// Space up to 12 chapter openings across the book rather than only its preface.
static int WDStopEstimate(void *context)
{
    BOOL (^stop)(void) = (__bridge BOOL (^)(void))context;
    return stop();
}

static NSDictionary *WDSampleWords(sqlite3 *book, BOOL (^stop)(void))
{
    NSNumber *last = WDScalar(book, "SELECT MAX(chapter_index) FROM chapters");
    if (!last || last.unsignedLongLongValue >= INT_MAX) return nil;
    NSCharacterSet *english = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"];
    NSUInteger windows = MIN(last.unsignedIntegerValue + 1, 12u);
    sqlite3_stmt *rows = NULL;
    BOOL ok = sqlite3_prepare_v2(book,
        "SELECT substr(text,1,4097) FROM paragraphs WHERE chapter_index=?1 ORDER BY para_index LIMIT 128",
        -1, &rows, NULL) == SQLITE_OK;
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    for (NSUInteger n = 0; ok && n < windows; n++) {
        NSInteger chapter = windows == 1 ? 0 : n * last.unsignedLongLongValue / (windows - 1);
        ok = !stop() && sqlite3_reset(rows) == SQLITE_OK && sqlite3_bind_int64(rows, 1, chapter) == SQLITE_OK;
        __block NSUInteger left = 3600 / windows;
        NSUInteger budget = 196608 / windows;
        while (ok && left && budget) {
            @autoreleasepool {
                int result = sqlite3_step(rows);
                if (result == SQLITE_DONE) break;
                NSString *text = result == SQLITE_ROW ? WDText(rows, 0) : nil;
                if (!text || stop()) { ok = NO; break; }
                NSUInteger length = MIN(MIN(4096u, budget), text.length);
                if (length < text.length && length)
                    length = [text rangeOfComposedCharacterSequenceAtIndex:length].location;
                if (!length && text.length) break;
                budget -= length;
                [text enumerateSubstringsInRange:NSMakeRange(0, length) options:NSStringEnumerationByWords
                    usingBlock:^(NSString *word, NSRange range, NSRange enclosing, BOOL *done) {
                        if (range.length > 64 || (length < text.length && NSMaxRange(range) >= length)) return;
                        if ([word rangeOfCharacterFromSet:english].location == NSNotFound) return;
                        NSString *key = WDWordKey(word);
                        counts[key] = @([counts[key] unsignedIntegerValue] + 1);
                        *done = --left == 0;
                    }];
            }
        }
    }
    sqlite3_finalize(rows);
    return ok && !stop() ? [counts copy] : nil;
}

// Same exact/inflected candidate order and selected-brief-then-book route
// as the reader. Fetch no definition text. A SQL error invalidates the sample.
static BOOL WDSampleDictLookup(sqlite3_stmt *external, sqlite3_stmt *local, NSString *word,
                               NSUInteger *rank, NSString **headwordOut, NSString **lemmaOut)
{
    NSArray *keys = WDHeadwords(word);
    sqlite3_stmt *sources[] = {external, local};
    for (NSUInteger i = 0; i < 2; i++) {
        sqlite3_stmt *stmt = sources[i];
        if (!stmt) continue;
        for (NSString *key in keys) {
            if (sqlite3_reset(stmt) != SQLITE_OK || !WDBindText(stmt, 1, key)) return NO;
            int result = sqlite3_step(stmt);
            if (result == SQLITE_DONE) continue;
            if (result != SQLITE_ROW) return NO;
            *rank = WDInteger(stmt, 0).unsignedIntegerValue;
            if (headwordOut) *headwordOut = key;
            if (lemmaOut) *lemmaOut = WDText(stmt, 1);
            return YES;
        }
    }
    return YES;
}

static BOOL WDLookupVocabRating(sqlite3_stmt *stmt, NSString *key, NSString **ratingOut)
{
    if (ratingOut) *ratingOut = nil;
    if (!stmt || !key.length) return YES;
    if (sqlite3_reset(stmt) != SQLITE_OK || !WDBindText(stmt, 1, key)) return NO;
    int result = sqlite3_step(stmt);
    if (result == SQLITE_DONE) return YES;
    if (result != SQLITE_ROW) return NO;
    NSString *rating = WDText(stmt, 0);
    if (!WDRating(rating)) return NO;
    if (ratingOut) *ratingOut = rating;
    return YES;
}

static NSArray<NSString *> *WDLemmaFallbackCandidates(NSString *key, NSString *entryHead, NSString *entryLemma)
{
    if (!WDIsWordKey(key)) return @[];
    NSString *normHead = entryHead.length ? WDWordKey(entryHead) : @"";
    NSString *normLemma = entryLemma.length ? WDWordKey(entryLemma) : @"";
    NSMutableOrderedSet<NSString *> *fallbacks = [NSMutableOrderedSet orderedSet];
    if (WDIsWordKey(normLemma) && ![normLemma isEqualToString:key]) {
        [fallbacks addObject:normLemma];
    }
    // Trust dictionaries that explicitly classify the exact headword as its own lemma
    // (e.g. building, morning, interesting, better, water, letter).
    BOOL exactStandalone = [normHead isEqualToString:key] && [normLemma isEqualToString:key];
    if (!exactStandalone) {
        for (NSString *candidate in WDHeadwords(key)) {
            if (![candidate isEqualToString:key]) [fallbacks addObject:candidate];
        }
    }
    return fallbacks.array;
}

static NSUInteger WDCurrentLevel(void)
{
    NSInteger level = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.reader.userLevel"];
    if (level == 2000 || level == 3000) return 3000;
    if (level == 5000 || level == 6000) return 6000;
    if (level == 9000 || level == 10000) return 10000;
    if (level == 15000 || level == 20000) return 20000;
    return 0;
}

static NSSet<NSString *> *WDBasicStopwords(void)
{
    static NSSet<NSString *> *words = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        words = [NSSet setWithArray:@[
            @"a", @"an", @"the", @"and", @"or", @"but", @"if", @"nor", @"yet", @"so",
            @"as", @"at", @"by", @"for", @"from", @"in", @"into", @"of", @"on", @"onto",
            @"out", @"over", @"to", @"up", @"with", @"about", @"after", @"before", @"under",
            @"is", @"am", @"are", @"was", @"were", @"be", @"been", @"being",
            @"do", @"does", @"did", @"have", @"has", @"had",
            @"will", @"would", @"shall", @"should", @"can", @"could", @"may", @"might", @"must",
            @"i", @"you", @"he", @"she", @"it", @"we", @"they", @"me", @"him", @"her", @"us", @"them",
            @"my", @"your", @"his", @"its", @"our", @"their", @"this", @"that", @"these", @"those",
            @"who", @"whom", @"whose", @"which", @"what", @"where", @"when", @"why", @"how",
            @"no", @"not", @"all", @"any", @"some", @"one", @"there", @"here", @"than", @"then",
            @"also", @"just", @"only", @"very", @"more", @"most", @"such"
        ]];
    });
    return words;
}

static const off_t WDMaxFrequencyFileSize = 32 * 1024 * 1024;
static const NSUInteger WDMaxFrequencyDefLength = 512;
static NSString * const WDFrequencyFileName = @"frequency.json";

static pthread_mutex_t WDFrequencyLock = PTHREAD_MUTEX_INITIALIZER;
static NSDictionary<NSString *, NSNumber *> *WDFrequencyRanks = nil;
static NSDictionary<NSString *, NSString *> *WDFrequencyDefinitions = nil;
static WDFileStamp WDFrequencyStamp;
static BOOL WDFrequencyHasStamp = NO;
static BOOL WDFrequencyReloadRequested = YES;
static uint64_t WDFrequencyGeneration = 1;
static NSString *WDFrequencyCachedPath = nil;
static NSString *WDFrequencyFilename = nil;
static NSString *WDFrequencyLastError = nil;
static BOOL WDFrequencyFileExists = NO;

static BOOL WDIsStrictJSONNumber(id value)
{
    if (![value isKindOfClass:[NSNumber class]] ||
        [value isMemberOfClass:[[NSNumber numberWithBool:YES] class]]) return NO;
    return isfinite([value doubleValue]) != 0;
}

static NSNumber *WDPositiveFrequencyRank(id value)
{
    if (!WDIsStrictJSONNumber(value)) return nil;
    double d = [value doubleValue];
    if (d <= 0.0 || d > (double)WDMaxEpoch || floor(d) != d) return nil;
    sqlite3_int64 n = (sqlite3_int64)d;
    return (n > 0 && n <= WDMaxEpoch) ? @(n) : nil;
}

static NSNumber *WDFrequencyRankFromLevel(id value)
{
    if (!WDIsStrictJSONNumber(value)) return nil;
    double d = [value doubleValue];
    if (floor(d) != d) return nil;
    if (d == 0.0) return @1500;
    if (d == 1.0) return @4500;
    if (d == 2.0) return @8000;
    if (d == 3.0) return @15000;
    if (d == 4.0) return @25000;
    return nil;
}

static NSString *WDTrimmedFrequencyDefinition(id raw)
{
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [(NSString *)raw stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) return nil;
    if (trimmed.length > WDMaxFrequencyDefLength) {
        NSRange end = [trimmed rangeOfComposedCharacterSequenceAtIndex:WDMaxFrequencyDefLength];
        trimmed = [trimmed substringToIndex:end.location];
    }
    return trimmed.length ? trimmed : nil;
}

static void WDStoreFrequencyRank(NSMutableDictionary<NSString *, NSNumber *> *ranks,
                                 NSString *key, NSNumber *rank)
{
    if (!key.length || !rank) return;
    NSNumber *existing = ranks[key];
    if (!existing || rank.unsignedLongLongValue < existing.unsignedLongLongValue) {
        ranks[key] = rank;
    }
}

static void WDStoreFrequencyLemmaFallback(NSMutableDictionary<NSString *, NSNumber *> *ranks,
                                          id rawLemma, NSNumber *rank)
{
    if (!rank || ![rawLemma isKindOfClass:[NSString class]]) return;
    NSString *lemmaKey = WDWordKey((NSString *)rawLemma);
    if (lemmaKey.length && WDIsWordKey(lemmaKey) && WDHasASCIILetter(lemmaKey) && !ranks[lemmaKey]) {
        ranks[lemmaKey] = rank;
    }
}

static BOOL WDParseFrequencyData(NSData *data,
                                 NSDictionary<NSString *, NSNumber *> **ranksOut,
                                 NSDictionary<NSString *, NSString *> **defsOut,
                                 NSUInteger *countOut,
                                 NSError **error)
{
    if (ranksOut) *ranksOut = nil;
    if (defsOut) *defsOut = nil;
    if (countOut) *countOut = 0;
    if (!data.length) {
        WDStateError(error, 24, @"词频文件为空。");
        return NO;
    }
    NSError *jsonError = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    if (!root) {
        WDStateError(error, 29, @"词频文件不是有效的 UTF-8 JSON。");
        return NO;
    }
    NSMutableDictionary<NSString *, NSNumber *> *ranks = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *defs = [NSMutableDictionary dictionary];
    if ([root isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)root;
        if (dict[@"format_version"] != nil &&
            (dict[@"vocab"] != nil || dict[@"reading_progress"] != nil)) {
            WDStateError(error, 30, @"这是学习记录同步 JSON，不是词频表文件。");
            return NO;
        }
        for (id rawKey in dict) {
            @autoreleasepool {
                if (![rawKey isKindOfClass:[NSString class]]) continue;
                NSString *key = WDWordKey((NSString *)rawKey);
                if (!key.length || !WDIsWordKey(key) || !WDHasASCIILetter(key)) continue;
                id value = dict[rawKey];
                NSNumber *rank = WDPositiveFrequencyRank(value);
                if (rank) {
                    WDStoreFrequencyRank(ranks, key, rank);
                    continue;
                }
                if ([value isKindOfClass:[NSDictionary class]]) {
                    NSDictionary *entry = (NSDictionary *)value;
                    rank = WDPositiveFrequencyRank(entry[@"rank"]) ?:
                           WDPositiveFrequencyRank(entry[@"freq_rank"]) ?:
                           WDFrequencyRankFromLevel(entry[@"level"]);
                    if (rank) {
                        WDStoreFrequencyRank(ranks, key, rank);
                        WDStoreFrequencyLemmaFallback(ranks, entry[@"lemma"], rank);
                    }
                    NSString *def = WDTrimmedFrequencyDefinition(entry[@"definition"]);
                    if (def && !defs[key]) defs[key] = def;
                }
            }
        }
    } else if ([root isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)root) {
            @autoreleasepool {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                NSDictionary *entry = (NSDictionary *)item;
                id rawWord = entry[@"headword"] ?: entry[@"word"];
                if (![rawWord isKindOfClass:[NSString class]]) continue;
                NSString *key = WDWordKey((NSString *)rawWord);
                if (!key.length || !WDIsWordKey(key) || !WDHasASCIILetter(key)) continue;
                NSNumber *rank = WDPositiveFrequencyRank(entry[@"freq_rank"]) ?:
                                 WDPositiveFrequencyRank(entry[@"rank"]) ?:
                                 WDFrequencyRankFromLevel(entry[@"level"]);
                if (!rank) continue;
                WDStoreFrequencyRank(ranks, key, rank);
                WDStoreFrequencyLemmaFallback(ranks, entry[@"lemma"], rank);
                NSString *def = WDTrimmedFrequencyDefinition(entry[@"definition"]);
                if (def && !defs[key]) defs[key] = def;
            }
        }
    } else {
        WDStateError(error, 31, @"词频文件格式无效，仅支持 JSON 对象或数组。");
        return NO;
    }
    if (!ranks.count) {
        WDStateError(error, 32, @"词频文件中未找到有效词条。");
        return NO;
    }
    if (ranksOut) *ranksOut = [ranks copy];
    if (defsOut) *defsOut = defs.count ? [defs copy] : nil;
    if (countOut) *countOut = ranks.count;
    return YES;
}

static NSData *WDReadBoundedFile(NSURL *url, off_t maxSize, WDFileStamp *stampOut, NSError **error)
{
    NSString *path = url.path;
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    const char *rep = path.fileSystemRepresentation;
    if (!url.isFileURL || !rep || !path.length) {
        WDStateError(error, 20, @"词频文件路径无效。");
        return nil;
    }
    struct stat lst;
    if (lstat(rep, &lst) != 0) {
        if (errno == ENOENT) WDStateError(error, 21, @"未找到词频文件。");
        else WDStateError(error, 22, @"无法访问词频文件。");
        return nil;
    }
    if (!S_ISREG(lst.st_mode) || lst.st_nlink != 1) {
        WDStateError(error, 23, @"词频文件必须是普通单链接文件。");
        return nil;
    }
    if (lst.st_size <= 0 || lst.st_size > maxSize) {
        WDStateError(error, 24, @"词频文件为空或超过 32 MiB 上限。");
        return nil;
    }
    int fd = open(rep, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) {
        WDStateError(error, 25, @"无法安全打开词频文件。");
        return nil;
    }
    struct stat fst;
    if (fstat(fd, &fst) != 0 || !S_ISREG(fst.st_mode) || fst.st_nlink != 1 ||
        fst.st_dev != lst.st_dev || fst.st_ino != lst.st_ino ||
        fst.st_size != lst.st_size ||
        fst.st_mtimespec.tv_sec != lst.st_mtimespec.tv_sec ||
        fst.st_mtimespec.tv_nsec != lst.st_mtimespec.tv_nsec ||
        fst.st_size <= 0 || fst.st_size > maxSize) {
        close(fd);
        WDStateError(error, 26, @"词频文件在读取前发生变化，请重试。");
        return nil;
    }
    size_t total = (size_t)fst.st_size;
    NSMutableData *data = [NSMutableData dataWithLength:total];
    if (!data) {
        close(fd);
        WDStateError(error, 27, @"内存不足，无法读取词频文件。");
        return nil;
    }
    unsigned char *buf = data.mutableBytes;
    size_t offset = 0;
    BOOL ok = YES;
    while (offset < total) {
        ssize_t n = read(fd, buf + offset, total - offset);
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            break;
        }
        if (n == 0) {
            ok = NO;
            break;
        }
        offset += (size_t)n;
    }
    if (ok) {
        unsigned char extra = 0;
        ssize_t tail;
        do { tail = read(fd, &extra, 1); } while (tail < 0 && errno == EINTR);
        if (tail != 0) ok = NO;
    }
    close(fd);
    if (!ok) {
        WDStateError(error, 28, @"词频文件在读取过程中发生变化或损坏。");
        return nil;
    }
    if (stampOut) {
        stampOut->dev = fst.st_dev;
        stampOut->ino = fst.st_ino;
        stampOut->size = fst.st_size;
        stampOut->mtimeSec = fst.st_mtimespec.tv_sec;
        stampOut->mtimeNsec = fst.st_mtimespec.tv_nsec;
    }
    return data;
}

static BOOL WDWriteAllBytes(int fd, const void *bytes, size_t length)
{
    const unsigned char *p = (const unsigned char *)bytes;
    size_t remaining = length;
    while (remaining) {
        ssize_t n = write(fd, p, remaining);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        p += n;
        remaining -= (size_t)n;
    }
    return YES;
}

static void WDCommitFrequencyState(uint64_t expectedGen,
                                   BOOL checkGen,
                                   NSString *path,
                                   NSDictionary<NSString *, NSNumber *> *ranks,
                                   NSDictionary<NSString *, NSString *> *defs,
                                   BOOL hasStamp,
                                   WDFileStamp stamp,
                                   BOOL fileExists,
                                   NSString *filename,
                                   NSString *errorMessage)
{
    pthread_mutex_lock(&WDFrequencyLock);
    if (!checkGen || WDFrequencyGeneration == expectedGen) {
        ++WDFrequencyGeneration;
        WDFrequencyRanks = ranks;
        WDFrequencyDefinitions = defs;
        WDFrequencyHasStamp = hasStamp;
        WDFrequencyStamp = stamp;
        WDFrequencyFileExists = fileExists;
        WDFrequencyFilename = filename;
        WDFrequencyLastError = errorMessage;
        WDFrequencyCachedPath = path;
        WDFrequencyReloadRequested = NO;
    }
    pthread_mutex_unlock(&WDFrequencyLock);
}

static void WDRefreshFrequencyTable(BOOL resolvePath, BOOL forceReparse)
{
    pthread_mutex_lock(&WDFrequencyLock);
    NSString *cachedPath = WDFrequencyCachedPath;
    BOOL needResolve = resolvePath || forceReparse || !cachedPath.length || WDFrequencyReloadRequested;
    BOOL hasStamp = WDFrequencyHasStamp;
    WDFileStamp cachedStamp = WDFrequencyStamp;
    NSString *cachedError = WDFrequencyLastError;
    uint64_t expectedGen = WDFrequencyGeneration;
    pthread_mutex_unlock(&WDFrequencyLock);

    NSURL *targetURL = nil;
    if (needResolve) {
        NSURL *library = WDLibrary();
        if (library) targetURL = [library URLByAppendingPathComponent:WDFrequencyFileName isDirectory:NO];
    } else {
        targetURL = [NSURL fileURLWithPath:cachedPath isDirectory:NO];
    }
    WDFileStamp zeroStamp = {0};
    NSString *path = targetURL.path;
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    const char *rep = path.fileSystemRepresentation;
    if (!targetURL.isFileURL || !rep || !path.length) {
        WDCommitFrequencyState(expectedGen, YES, nil, nil, nil, NO, zeroStamp, NO, nil, nil);
        return;
    }
    struct stat lst;
    if (lstat(rep, &lst) != 0) {
        if (errno == ENOENT) {
            if (!forceReparse && !hasStamp && !cachedError.length && [path isEqualToString:cachedPath]) {
                if (needResolve) {
                    pthread_mutex_lock(&WDFrequencyLock);
                    if (WDFrequencyGeneration == expectedGen) WDFrequencyReloadRequested = NO;
                    pthread_mutex_unlock(&WDFrequencyLock);
                }
                return;
            }
            WDCommitFrequencyState(expectedGen, YES, path, nil, nil, NO, zeroStamp, NO, nil, nil);
        } else {
            WDCommitFrequencyState(expectedGen, YES, path, nil, nil, NO, zeroStamp, NO,
                                   WDFrequencyFileName, @"无法访问词频文件。");
        }
        return;
    }
    WDFileStamp currentStamp = {
        .dev = lst.st_dev,
        .ino = lst.st_ino,
        .size = lst.st_size,
        .mtimeSec = lst.st_mtimespec.tv_sec,
        .mtimeNsec = lst.st_mtimespec.tv_nsec,
    };
    BOOL validRegular = S_ISREG(lst.st_mode) && lst.st_nlink == 1;
    if (!validRegular || lst.st_size <= 0 || lst.st_size > WDMaxFrequencyFileSize) {
        NSString *err = !validRegular ? @"词频文件必须是普通单链接文件。" : @"词频文件为空或超过 32 MiB 上限。";
        if (!forceReparse && hasStamp && WDFileStampEqual(cachedStamp, currentStamp) &&
            [cachedError isEqualToString:err] && [path isEqualToString:cachedPath]) {
            return;
        }
        WDCommitFrequencyState(expectedGen, YES, path, nil, nil, YES, currentStamp, YES, WDFrequencyFileName, err);
        return;
    }
    if (!forceReparse && hasStamp && WDFileStampEqual(cachedStamp, currentStamp) &&
        [path isEqualToString:cachedPath]) {
        if (needResolve) {
            pthread_mutex_lock(&WDFrequencyLock);
            if (WDFrequencyGeneration == expectedGen) WDFrequencyReloadRequested = NO;
            pthread_mutex_unlock(&WDFrequencyLock);
        }
        return;
    }
    NSError *readError = nil;
    WDFileStamp verifiedStamp = zeroStamp;
    NSData *data = WDReadBoundedFile(targetURL, WDMaxFrequencyFileSize, &verifiedStamp, &readError);
    if (!data) {
        if (readError.code == 21) {
            WDCommitFrequencyState(expectedGen, YES, path, nil, nil, NO, zeroStamp, NO, nil, nil);
        } else if (readError.code != 26 && readError.code != 28) {
            WDCommitFrequencyState(expectedGen, YES, path, nil, nil, YES, currentStamp, YES,
                                   WDFrequencyFileName, readError.localizedDescription ?: @"无法读取词频文件。");
        }
        return;
    }
    NSDictionary<NSString *, NSNumber *> *ranks = nil;
    NSDictionary<NSString *, NSString *> *defs = nil;
    NSError *parseError = nil;
    if (WDParseFrequencyData(data, &ranks, &defs, NULL, &parseError)) {
        WDCommitFrequencyState(expectedGen, YES, path, ranks, defs, YES, verifiedStamp, YES,
                               WDFrequencyFileName, nil);
    } else {
        WDCommitFrequencyState(expectedGen, YES, path, nil, nil, YES, verifiedStamp, YES,
                               WDFrequencyFileName, parseError.localizedDescription ?: @"词频文件解析失败。");
    }
}

static void WDCopyFrequencySnapshot(NSDictionary<NSString *, NSNumber *> * __strong *ranksOut,
                                    NSDictionary<NSString *, NSString *> * __strong *defsOut)
{
    WDRefreshFrequencyTable(NO, NO);
    pthread_mutex_lock(&WDFrequencyLock);
    if (ranksOut) *ranksOut = WDFrequencyRanks;
    if (defsOut) *defsOut = WDFrequencyDefinitions;
    pthread_mutex_unlock(&WDFrequencyLock);
}

static NSNumber *WDLookupFrequencyRankInTable(NSDictionary<NSString *, NSNumber *> *table, NSString *key)
{
    if (!table.count || !WDIsWordKey(key)) return nil;
    // Inflections are already expanded. Lemma fallback is for ratings and definitions.
    return table[key];
}

static NSString *WDLookupFrequencyDefinitionInTable(NSDictionary<NSString *, NSString *> *table, NSString *key)
{
    if (!table.count || !WDIsWordKey(key)) return nil;
    NSString *exact = table[key];
    if (exact.length) return exact;
    for (NSString *candidate in WDHeadwords(key)) {
        if ([candidate isEqualToString:key]) continue;
        NSString *def = table[candidate];
        if (def.length) return def;
    }
    return nil;
}

@interface WDStorage ()
// A setter or catalog notification on another thread may invalidate the choice
// or file catalog, but must never close a reader's SQLite handles. Rebuild
// lazily on the owning thread instead.
@property (atomic) BOOL briefResolved;
@property (atomic) BOOL catalogDirty;
- (BOOL)validChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
- (nullable NSNumber *)paragraphIndexForChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
@end

@implementation WDStorage {
    NSMutableDictionary *_phraseIndex;
    sqlite3 *_content;
    sqlite3 *_state;
    NSArray *_dictionaryFiles;
    sqlite3 *_briefDB;
    sqlite3_stmt *_sharedBrief, *_bookBrief;
    sqlite3_stmt *_ratingStmt;
    NSMutableArray<WDDetailConnection *> *_detailPool;
    uint64_t _loadedCatalogGeneration;
    uint64_t _loadedMemoryWarningGeneration;
    BOOL _createdOnMainThread;
    NSArray<NSDictionary<NSString *, id> *> *_chapters;
}

+ (NSDictionary *)estimateBookID:(NSString *)bookID bookURL:(NSURL *)bookURL
                       cancelled:(BOOL (^)(void))cancelled error:(NSError **)error
{
    if (error) *error = nil;
    if (!WDBookID(bookID) || cancelled()) return nil;
    NSUInteger level = WDCurrentLevel();
    NSUInteger threshold = level ? level : 3000;
    NSSet<NSString *> *stopwords = level ? nil : WDBasicStopwords();
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 8;
    BOOL (^stop)(void) = ^BOOL{ return cancelled() || NSProcessInfo.processInfo.systemUptime >= deadline; };
    NSURL *folder = WDLibrary();
    sqlite3 *book = WDOpenBook(bookURL ? WDFolder(folder, @"books") : nil, bookURL);
    if (!book || ![WDMeta(book, @"book_id") isEqualToString:bookID]) {
        sqlite3_close(book);
        WDStateError(error, 11, @"书籍已变更，请刷新书架。");
        return nil;
    }
    sqlite3_limit(book, SQLITE_LIMIT_LENGTH, 9 * 1024 * 1024);
    sqlite3_progress_handler(book, 2000, WDStopEstimate, (__bridge void *)stop);
    NSDictionary *counts = WDSampleWords(book, stop);
    if (!counts.count) {
        sqlite3_close(book);
        WDStateError(error, 12, counts ? @"抽样段落中没有可评估的英文单词。" : @"抽样中断或书籍不可读，未更新生词率。");
        return nil;
    }

    NSDictionary<NSString *, NSNumber *> *freqRanks = nil;
    WDCopyFrequencySnapshot(&freqRanks, NULL);
    NSArray *files = WDDictionaryFiles();
    NSString *choice = [self briefDictionaryIDForCatalog:files];
    sqlite3 *external = choice ? WDOpenDictionary(WDDictionaryForID(files, choice)[@"url"]) : NULL;
    if (external) sqlite3_progress_handler(external, 2000, WDStopEstimate, (__bridge void *)stop);
    sqlite3 *state = stop() ? NULL : WDOpenState(folder, YES);
    sqlite3_stmt *rated = NULL, *local = NULL, *shared = NULL;
    const char *lookup = "SELECT freq_rank,lemma FROM dictionary WHERE headword=?1";
    BOOL ok = state && (!choice || external) &&
        sqlite3_prepare_v2(book, lookup, -1, &local, NULL) == SQLITE_OK &&
        (!external || sqlite3_prepare_v2(external, lookup, -1, &shared, NULL) == SQLITE_OK) &&
        sqlite3_prepare_v2(state, "SELECT rating FROM vocab WHERE word_key=?1", -1, &rated, NULL) == SQLITE_OK &&
        sqlite3_exec(state, "BEGIN", NULL, NULL, NULL) == SQLITE_OK;
    NSUInteger total = 0, unfamiliar = 0;
    for (NSString *key in counts) {
        @autoreleasepool {
            NSString *rating = nil;
            if (!ok || stop() || !WDLookupVocabRating(rated, key, &rating)) { ok = NO; break; }
            NSUInteger rank = 0, occurrences = [counts[key] unsignedIntegerValue];
            NSString *entryHead = nil, *entryLemma = nil;
            if (!rating) {
                if (!WDSampleDictLookup(shared, local, key, &rank, &entryHead, &entryLemma)) { ok = NO; break; }
            }
            if (!rating && WDIsWordKey(key)) {
                for (NSString *fallback in WDLemmaFallbackCandidates(key, entryHead, entryLemma)) {
                    if (!WDLookupVocabRating(rated, fallback, &rating)) { ok = NO; break; }
                    if (rating) break;
                }
                if (!ok) break;
            }
            if (!rating && freqRanks.count) {
                NSNumber *standaloneRank = WDLookupFrequencyRankInTable(freqRanks, key);
                rank = standaloneRank.unsignedIntegerValue; // nil clears the dictionary rank
            }
            // 1–4 need review, 5/w/i are mastered or exempt. Unrated and
            // unranked are potential unknowns; when level is 0 ("全部"), apply
            // the 3000 baseline and exclude unranked basic function stopwords
            // so the badge does not inflate near 99%.
            BOOL unratedCandidate = !rank ? (level != 0 || ![stopwords containsObject:key]) : (rank > threshold);
            BOOL candidate = rating ? (rating.integerValue >= 1 && rating.integerValue <= 4) : unratedCandidate;
            total += occurrences;
            if (candidate) unfamiliar += occurrences;
        }
    }
    sqlite3_finalize(rated);
    sqlite3_finalize(shared);
    sqlite3_finalize(local);
    sqlite3_close(external);
    sqlite3_close(book);
    // Do not overwrite folder/cover, progress, ratings or lookup history.
    // last_opened_at is also the existing v2 book_meta merge clock.
    ok = ok && total && !stop() && WDCurrentLevel() == level &&
        WDShelfWrite(state, "INSERT INTO book_meta(book_id) SELECT ?1 WHERE NOT EXISTS "
            "(SELECT 1 FROM book_meta WHERE book_id=?1)", @[bookID], NO) &&
        WDShelfWrite(state, "UPDATE book_meta SET vocab_rate=1.0*?2/?3,last_opened_at=MAX(last_opened_at+1,?4) "
            "WHERE book_id=?1 AND last_opened_at BETWEEN 0 AND ?5",
            @[bookID, @(unfamiliar), @(total), @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], YES) &&
        !stop() && sqlite3_exec(state, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (state && !ok) sqlite3_exec(state, "ROLLBACK", NULL, NULL, NULL);
    sqlite3_close(state);
    if (!ok) {
        WDStateError(error, 12, @"体检中断或无法写入书架，未更新生词率。");
        return nil;
    }
    return @{@"total": @(total), @"candidates": @(unfamiliar), @"level": @(level),
             @"threshold": @(threshold), @"vocabRate": @((double)unfamiliar / total)};
}

+ (BOOL)validateWiFiDictionaryAtURL:(NSURL *)url
{
    NSString *temporary = NSTemporaryDirectory();
    if (!temporary.length || !url.isFileURL ||
        ![WDRealDirectoryPath(url.URLByDeletingLastPathComponent)
            isEqualToString:WDRealDirectoryPath([NSURL fileURLWithPath:temporary isDirectory:YES])]) return NO;
    // Same path, header and shape checks as WDOpenDictionary. Reject views,
    // virtual tables and extra schema objects before consulting table_info.
    sqlite3 *db = WDOpenExisting(url, WDDictionaryID, NO);
    if (!db) return NO;
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 9 * 1024 * 1024);
    BOOL ok = [WDScalar(db,
        "SELECT NOT EXISTS(SELECT 1 FROM sqlite_master WHERE COALESCE("
        "tbl_name='dictionary' AND rootpage>0 AND ("
        "(type='table' AND name='dictionary' AND upper(sql) LIKE 'CREATE TABLE %') OR "
        "(type='index' AND name IN ('sqlite_autoindex_dictionary_1','dictionary_lemma','dictionary_freq'))),0)=0)") boolValue] &&
        WDDictionaryShape(db, YES);
    sqlite3_stmt *check = NULL;
    ok = ok && sqlite3_prepare_v2(db, "PRAGMA quick_check(1)", -1, &check, NULL) == SQLITE_OK &&
        sqlite3_step(check) == SQLITE_ROW && [WDText(check, 0) isEqualToString:@"ok"] &&
        sqlite3_step(check) == SQLITE_DONE;
    sqlite3_finalize(check);
    // Upload-time gate vs. runtime WDLookup defense-in-depth:
    // Avoid a full-table scan that would block Wi-Fi uploads of large dictionaries.
    // This check validates header, schema shape, PRAGMA quick_check(1), and the
    // first/last rows via rowid bounds (O(log N) B-tree edge probes). At lookup
    // time, WDLookup re-validates every returned row's column types, byte limits,
    // embedded NUL bytes, and detail_text length cap before exposing text to UI.
    ok = ok && [WDScalar(db,
        "SELECT (typeof(headword)='text' AND length(CAST(headword AS BLOB)) BETWEEN 1 AND 4096 AND "
        "typeof(lemma)='text' AND length(CAST(lemma AS BLOB)) BETWEEN 1 AND 4096 AND "
        "typeof(brief_zh)='text' AND length(CAST(brief_zh AS BLOB)) BETWEEN 1 AND 512 AND "
        "typeof(detail_text)='text' AND length(CAST(detail_text AS BLOB)) BETWEEN 1 AND 8388608 AND "
        "(freq_rank IS NULL OR (typeof(freq_rank)='integer' AND freq_rank>0))) "
        "FROM dictionary ORDER BY rowid ASC LIMIT 1") isEqual:@1];
    ok = ok && [WDScalar(db,
        "SELECT (typeof(headword)='text' AND length(CAST(headword AS BLOB)) BETWEEN 1 AND 4096 AND "
        "typeof(lemma)='text' AND length(CAST(lemma AS BLOB)) BETWEEN 1 AND 4096 AND "
        "typeof(brief_zh)='text' AND length(CAST(brief_zh AS BLOB)) BETWEEN 1 AND 512 AND "
        "typeof(detail_text)='text' AND length(CAST(detail_text AS BLOB)) BETWEEN 1 AND 8388608 AND "
        "(freq_rank IS NULL OR (typeof(freq_rank)='integer' AND freq_rank>0))) "
        "FROM dictionary ORDER BY rowid DESC LIMIT 1") isEqual:@1];
    sqlite3_close(db);
    return ok;
}

+ (nullable NSDictionary *)stateSnapshotWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *folder = WDLibrary();
    sqlite3 *db = WDOpenState(folder, YES);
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

+ (NSArray<NSDictionary *> *)vocabularyWithError:(NSError **)error
{
    if (error) *error = nil;
    sqlite3 *db = WDOpenState(WDLibrary(), YES);
    NSArray *rows = db ? WDStateRows(db, @"vocab", WDStateFields(@"vocab")) : nil;
    sqlite3_close(db);
    if (!rows) WDStateError(error, 3, @"暂时无法读取生词本，请刷新后重试。");
    return rows;
}

+ (NSDictionary *)statisticsWithError:(NSError **)error
{
    if (error) *error = nil;
    sqlite3 *db = WDOpenState(WDLibrary(), YES);
    NSDictionary *snapshot = nil;
    if (db && sqlite3_exec(db, "BEGIN", NULL, NULL, NULL) == SQLITE_OK) {
        snapshot = WDStudyStats(db);
        if (!snapshot || sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            snapshot = nil;
        }
    }
    sqlite3_close(db);
    if (!snapshot) WDStateError(error, 12, @"暂时无法读取学习统计，请稍后重试。");
    return snapshot;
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
            ok = YES;
            for (NSString *table in WDStateTables()) {
                ok = WDApplyRows(db, table, WDStateFields(table), current[table], merged[table]);
                if (!ok) break;
            }
            // Imported ratings can make local-only counters eligible for v2.
            // Merge with MAX just like WDExchange; never add on repeated import.
            ok = ok && sqlite3_exec(db,
                "UPDATE vocab SET lookup_count=MAX(lookup_count,(SELECT lookup_count FROM pending_lookups "
                "WHERE word_key=vocab.word_key)) WHERE word_key IN (SELECT word_key FROM pending_lookups);"
                "DELETE FROM pending_lookups WHERE word_key IN (SELECT word_key FROM vocab);"
                "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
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
    BOOL ok = WDEditRating(db, key, rating, nil, nil, 0, 0, nil, @"rating");
    sqlite3_close(db);
    if (!ok) WDStateError(error, 6, @"未能更新评级，请刷新生词本后重试。");
    return ok;
}

+ (NSDictionary *)learningSnapshotWithError:(NSError **)error
{
    if(error)*error=nil;
    sqlite3 *db=WDOpenState(WDLibrary(),YES);NSDictionary *out=nil;
    if(db&&sqlite3_exec(db,"BEGIN",NULL,NULL,NULL)==SQLITE_OK) {
        out=WDLearningSnapshot(db);
        if(!out||sqlite3_exec(db,"COMMIT",NULL,NULL,NULL)!=SQLITE_OK) {
            sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL);out=nil;
        }
    }
    sqlite3_close(db);if(!out)WDStateError(error,3,@"V3 学习库暂不可读。");return out;
}
+ (NSArray *)learningSentencesForWord:(NSString *)word error:(NSError **)error
{
    if(error)*error=nil;sqlite3 *db=WDOpenState(WDLibrary(),YES);
    NSArray *out=db?WDLearningSentences(db,word):nil;sqlite3_close(db);
    if(!out)WDStateError(error,3,@"例句暂不可读。");return out;
}
+ (BOOL)setLearningSentenceID:(NSString *)identifier favorite:(BOOL)favorite error:(NSError **)error
{
    if(error)*error=nil;sqlite3 *db=WDOpenState(WDLibrary(),YES);
    BOOL ok=db&&sqlite3_exec(db,"BEGIN IMMEDIATE",NULL,NULL,NULL)==SQLITE_OK&&
      WDLearningFavorite(db,identifier,favorite,WDNowMilliseconds())&&sqlite3_exec(db,"COMMIT",NULL,NULL,NULL)==SQLITE_OK;
    if(db&&!ok)sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL);sqlite3_close(db);
    if(!ok)WDStateError(error,5,@"未能更改收藏。");return ok;
}
+ (BOOL)deleteLearningSentenceID:(NSString *)identifier error:(NSError **)error
{
    if(error)*error=nil;sqlite3 *db=WDOpenState(WDLibrary(),YES);
    BOOL ok=db&&sqlite3_exec(db,"BEGIN IMMEDIATE",NULL,NULL,NULL)==SQLITE_OK&&
      WDLearningDeleteSentence(db,identifier)&&sqlite3_exec(db,"COMMIT",NULL,NULL,NULL)==SQLITE_OK;
    if(db&&!ok)sqlite3_exec(db,"ROLLBACK",NULL,NULL,NULL);sqlite3_close(db);
    if(!ok)WDStateError(error,5,@"未能删除例句。");return ok;
}
+ (BOOL)updateLearningReviewRating:(NSString *)rating forWord:(NSString *)key error:(NSError **)error
{
    if(error)*error=nil;sqlite3 *db=WDOpenState(WDLibrary(),YES);
    BOOL ok=WDEditRating(db,key,rating,nil,nil,0,0,nil,@"review");sqlite3_close(db);
    if(!ok)WDStateError(error,6,@"未能保存复习结果。");return ok;
}

+ (NSTimeInterval)srsIntervalSecondsForRating:(NSString *)rating lookupCount:(NSUInteger)lookupCount
{
    if (![rating isKindOfClass:[NSString class]]) return 0;
    NSTimeInterval base = 0;
    if ([rating isEqualToString:@"1"]) base = 43200.0;        // 12 hours
    else if ([rating isEqualToString:@"2"]) base = 172800.0;  // 2 days
    else if ([rating isEqualToString:@"3"]) base = 518400.0;  // 6 days
    else if ([rating isEqualToString:@"4"]) base = 1296000.0; // 15 days
    else return 0;
    if (lookupCount >= 3) base *= 0.5;
    return base;
}

+ (NSTimeInterval)srsOverdueSecondsForVocabRow:(NSDictionary *)row now:(NSTimeInterval)now
{
    if (![row isKindOfClass:[NSDictionary class]]) return -1.0;
    NSString *rating = [row[@"rating"] isKindOfClass:[NSString class]] ? row[@"rating"] : nil;
    NSNumber *lookupNum = [row[@"lookup_count"] isKindOfClass:[NSNumber class]] ? row[@"lookup_count"] : nil;
    NSUInteger lookupCount = (lookupNum && lookupNum.longLongValue > 0) ? (NSUInteger)lookupNum.longLongValue : 0;
    NSTimeInterval interval = [self srsIntervalSecondsForRating:rating lookupCount:lookupCount];
    if (interval <= 0) return -1.0;
    NSNumber *updatedNum = [row[@"updated_at"] isKindOfClass:[NSNumber class]] ? row[@"updated_at"] : nil;
    NSTimeInterval updatedSec = (updatedNum && updatedNum.doubleValue > 0) ? (updatedNum.doubleValue / 1000.0) : 0.0;
    if (!(now > 0)) now = [[NSDate date] timeIntervalSince1970];
    return now - (updatedSec + interval);
}

+ (BOOL)isVocabRowDueForReview:(NSDictionary *)row now:(NSTimeInterval)now
{
    return [self srsOverdueSecondsForVocabRow:row now:now] >= 0.0;
}

+ (nullable NSArray<NSDictionary<NSString *, id> *> *)shelfFoldersWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *library = WDLibrary();
    sqlite3 *db = WDOpenState(library, NO);
    // Do not initialize/migrate a fresh installation or legacy DB on a read.
    if ((!db && WDKind([library URLByAppendingPathComponent:@"user_state.sqlite"]) == WDMissing) ||
        (db && WDStateShape(db, NO))) {
        sqlite3_close(db);
        return @[];
    }
    NSArray *folders = db ? WDStateRows(db, @"folders", WDStateFields(@"folders")) : nil;
    sqlite3_close(db);
    if (!folders) {
        WDStateError(error, 9, @"无法读取文件夹，暂时显示所有书籍。");
        return nil;
    }
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:folders.count];
    for (NSDictionary *folder in folders) {
        [rows addObject:@{@"folderID": folder[@"folder_id"], @"name": folder[@"name"],
                          @"sortOrder": folder[@"sort_order"]}];
    }
    return [rows sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"sortOrder" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"folderID" ascending:YES]
    ]];
}

static NSDictionary<NSString *, NSString *> *WDFolderIDMapByLowerName(sqlite3 *db, sqlite3_int64 *maxOrderOut)
{
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    sqlite3_int64 maxOrder = -1;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, "SELECT folder_id,name,sort_order FROM folders ORDER BY sort_order,folder_id",
                           -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *fid = WDText(stmt, 0);
            NSString *fname = WDText(stmt, 1);
            NSNumber *order = WDInteger(stmt, 2);
            if (order && order.longLongValue > maxOrder) maxOrder = order.longLongValue;
            if (fid.length && fname.length) {
                NSString *key = fname.precomposedStringWithCanonicalMapping.lowercaseString;
                if (key.length && !map[key]) map[key] = fid;
            }
        }
    }
    sqlite3_finalize(stmt);
    if (maxOrderOut) *maxOrderOut = maxOrder;
    return map;
}

static NSString *WDFolderNameForID(sqlite3 *db, NSString *folderID)
{
    sqlite3_stmt *stmt = NULL;
    NSString *name = nil;
    if (sqlite3_prepare_v2(db, "SELECT name FROM folders WHERE folder_id=?1", -1, &stmt, NULL) == SQLITE_OK &&
        WDBindText(stmt, 1, folderID) && sqlite3_step(stmt) == SQLITE_ROW) {
        name = WDText(stmt, 0);
    }
    sqlite3_finalize(stmt);
    return name;
}

static BOOL WDHasFolderNameConflict(sqlite3 *db, NSString *title, NSString *excludeFolderID)
{
    NSString *targetLower = title.precomposedStringWithCanonicalMapping.lowercaseString;
    sqlite3_stmt *stmt = NULL;
    BOOL conflict = NO;
    if (sqlite3_prepare_v2(db, "SELECT folder_id,name FROM folders", -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *fid = WDText(stmt, 0);
            NSString *fname = WDText(stmt, 1);
            if (excludeFolderID && [fid isEqualToString:excludeFolderID]) continue;
            if (fname.length && [fname.precomposedStringWithCanonicalMapping.lowercaseString isEqualToString:targetLower]) {
                conflict = YES;
                break;
            }
        }
    }
    sqlite3_finalize(stmt);
    return conflict;
}

static NSDictionary<NSString *, NSString *> *WDBookMetaFolderMap(sqlite3 *db)
{
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, "SELECT book_id,folder_id FROM book_meta WHERE folder_id IS NOT NULL",
                           -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *bid = WDText(stmt, 0);
            NSString *fid = WDText(stmt, 1);
            if (bid.length && fid.length) map[bid] = fid;
        }
    }
    sqlite3_finalize(stmt);
    return map;
}

static void WDSyncDiskFoldersAndBooks(NSURL *library,
                                      NSArray<NSString *> *diskSubdirs,
                                      NSDictionary<NSString *, id> *bookFolderNames)
{
    if (!library) return;
    BOOL needsSync = NO;
    sqlite3 *probe = WDOpenState(library, NO);
    if (!probe) {
        if (WDKind([library URLByAppendingPathComponent:@"user_state.sqlite"]) == WDMissing && diskSubdirs.count) {
            needsSync = YES;
        } else {
            return;
        }
    } else if (WDStateShape(probe, NO)) {
        sqlite3_close(probe);
        if (diskSubdirs.count) needsSync = YES;
        else return;
    } else {
        NSDictionary<NSString *, NSString *> *folderMap = WDFolderIDMapByLowerName(probe, NULL);
        NSDictionary<NSString *, NSString *> *metaMap = WDBookMetaFolderMap(probe);
        sqlite3_close(probe);
        for (NSString *subdir in diskSubdirs) {
            NSString *key = subdir.precomposedStringWithCanonicalMapping.lowercaseString;
            if (!folderMap[key]) { needsSync = YES; break; }
        }
        if (!needsSync) {
            for (NSString *bookID in bookFolderNames) {
                id rawFolder = bookFolderNames[bookID];
                NSString *diskFolder = (rawFolder == [NSNull null]) ? nil : (NSString *)rawFolder;
                NSString *expectedFID = diskFolder ? folderMap[diskFolder.precomposedStringWithCanonicalMapping.lowercaseString] : nil;
                NSString *currentFID = metaMap[bookID];
                if (expectedFID && ![expectedFID isEqualToString:currentFID]) { needsSync = YES; break; }
                if (!expectedFID && currentFID.length) { needsSync = YES; break; }
            }
        }
    }
    if (!needsSync) return;

    sqlite3 *db = WDOpenState(library, YES);
    if (!db) return;
    if (sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return;
    }
    sqlite3_int64 maxOrder = -1;
    NSMutableDictionary<NSString *, NSString *> *folderMap = [WDFolderIDMapByLowerName(db, &maxOrder) mutableCopy];
    NSDictionary<NSString *, NSString *> *metaMap = WDBookMetaFolderMap(db);
    BOOL ok = YES;
    sqlite3_int64 now = WDNowMilliseconds();
    for (NSString *subdir in diskSubdirs) {
        NSString *normName = subdir.precomposedStringWithCanonicalMapping;
        NSString *key = normName.lowercaseString;
        if (!WDIsValidFolderComponent(normName) || folderMap[key]) continue;
        if (maxOrder >= WDMaxEpoch) break;
        NSString *newID = [NSUUID UUID].UUIDString;
        ++maxOrder;
        ok = WDShelfWrite(db,
            "INSERT INTO folders(folder_id,name,sort_order,created_at) VALUES(?1,?2,?3,?4)",
            @[newID, normName, @(maxOrder), @(now)], YES);
        if (!ok) break;
        folderMap[key] = newID;
    }
    if (ok) {
        NSArray<NSString *> *sortedBookIDs = [bookFolderNames.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *bookID in sortedBookIDs) {
            if (!WDBookID(bookID)) continue;
            id rawFolder = bookFolderNames[bookID];
            NSString *diskFolder = (rawFolder == [NSNull null]) ? nil : (NSString *)rawFolder;
            NSString *expectedFID = diskFolder ? folderMap[diskFolder.precomposedStringWithCanonicalMapping.lowercaseString] : nil;
            if (diskFolder && !expectedFID) continue;
            NSString *currentFID = metaMap[bookID];
            if ((!expectedFID && !currentFID.length) ||
                (expectedFID && [expectedFID isEqualToString:currentFID])) continue;
            // Ensure book_meta row exists without overwriting existing cover_cached or vocab_rate.
            ok = WDShelfWrite(db,
                "INSERT INTO book_meta(book_id) SELECT ?1 WHERE NOT EXISTS (SELECT 1 FROM book_meta WHERE book_id=?1)",
                @[bookID], NO) &&
                WDShelfWrite(db,
                    "UPDATE book_meta SET folder_id=?2,last_opened_at=MAX(last_opened_at+1,?3) "
                    "WHERE book_id=?1 AND last_opened_at BETWEEN 0 AND ?4",
                    @[bookID, expectedFID ?: [NSNull null], @(now), @(WDMaxEpoch - 1)], NO);
            if (!ok) break;
        }
    }
    if (ok) ok = sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    sqlite3_close(db);
}

+ (BOOL)createFolderNamed:(NSString *)name error:(NSError **)error
{
    if (error) *error = nil;
    NSString *title = WDFolderName(name, error);
    if (!title) return NO;
    NSURL *library = WDLibrary();
    NSURL *books = WDFolder(library, @"books");
    NSString *booksReal = books ? WDRealDirectoryPath(books) : nil;
    if (!booksReal.length) {
        WDStateError(error, 7, @"无法访问书架目录。");
        return NO;
    }
    if (WDFindBookSubdirectoryName(booksReal, title)) {
        WDStateError(error, 7, @"同名文件夹已存在，请先刷新书架。");
        return NO;
    }
    NSString *targetPath = [booksReal stringByAppendingPathComponent:title];
    const char *targetRep = targetPath.fileSystemRepresentation;
    if (!targetRep) {
        WDStateError(error, 8, @"文件夹名称编码无效。");
        return NO;
    }
    sqlite3 *db = WDOpenState(library, YES);
    if (!db || sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        WDStateError(error, 7, @"无法打开书架状态库。");
        return NO;
    }
    if (WDHasFolderNameConflict(db, title, nil)) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 7, @"同名文件夹已存在。");
        return NO;
    }
    if (mkdir(targetRep, 0700) != 0) {
        int err = errno;
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 7, err == EEXIST ? @"同名文件夹已存在。" : @"无法创建文件夹目录，请检查存储空间或名称。");
        return NO;
    }
    BOOL ok = WDShelfWrite(db,
        "INSERT INTO folders(folder_id,name,sort_order,created_at) "
        "SELECT ?1,?2,last_order+1,?3 FROM (SELECT COALESCE(MAX(sort_order),-1) AS last_order FROM folders) "
        "WHERE last_order < ?4 AND NOT EXISTS "
        "(SELECT 1 FROM folders WHERE name=?2 COLLATE NOCASE)",
        @[[NSUUID UUID].UUIDString, title, @(WDNowMilliseconds()), @(WDMaxEpoch)], YES) &&
        sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        rmdir(targetRep);
        WDStateError(error, 7, @"书架更新失败，请检查名称是否重复或刷新后重试。");
    }
    sqlite3_close(db);
    return ok;
}

+ (BOOL)renameFolderID:(NSString *)folderID name:(NSString *)name error:(NSError **)error
{
    if (error) *error = nil;
    if (!WDNonempty(folderID)) {
        WDStateError(error, 10, @"文件夹已失效，请刷新书架。");
        return NO;
    }
    NSString *title = WDFolderName(name, error);
    if (!title) return NO;
    NSURL *library = WDLibrary();
    NSURL *books = WDFolder(library, @"books");
    NSString *booksReal = books ? WDRealDirectoryPath(books) : nil;
    if (!booksReal.length) {
        WDStateError(error, 7, @"无法访问书架目录。");
        return NO;
    }
    sqlite3 *db = WDOpenState(library, YES);
    if (!db || sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        WDStateError(error, 7, @"无法打开书架状态库。");
        return NO;
    }
    NSString *oldName = WDFolderNameForID(db, folderID);
    if (!oldName.length) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 10, @"文件夹已失效，请刷新书架。");
        return NO;
    }
    if (WDHasFolderNameConflict(db, title, folderID)) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 7, @"同名文件夹已存在。");
        return NO;
    }
    NSString *oldDiskName = WDFindBookSubdirectoryName(booksReal, oldName);
    NSString *newPath = [booksReal stringByAppendingPathComponent:title];
    NSString *oldPath = oldDiskName ? [booksReal stringByAppendingPathComponent:oldDiskName] : nil;
    const char *newRep = newPath.fileSystemRepresentation;
    const char *oldRep = oldPath.fileSystemRepresentation;
    BOOL renamedDir = NO;
    BOOL createdDir = NO;
    BOOL caseOnly = oldDiskName &&
        [oldDiskName.precomposedStringWithCanonicalMapping.lowercaseString isEqualToString:title.lowercaseString];
    if (!newRep) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 8, @"文件夹名称编码无效。");
        return NO;
    }
    if (oldDiskName) {
        if (WDKind([NSURL fileURLWithPath:oldPath isDirectory:YES]) != WDDirectory || !oldRep) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 7, @"原文件夹目录异常或为符号链接，已拒绝重命名。");
            return NO;
        }
        if (!caseOnly && (WDKind([NSURL fileURLWithPath:newPath isDirectory:YES]) != WDMissing ||
                          WDFindBookSubdirectoryName(booksReal, title))) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 7, @"磁盘上已存在同名目录。");
            return NO;
        }
        if (![oldDiskName isEqualToString:title]) {
            if (caseOnly) {
                NSString *tmpPath = [booksReal stringByAppendingPathComponent:
                    [@".wd-rename-" stringByAppendingString:[NSUUID UUID].UUIDString]];
                const char *tmpRep = tmpPath.fileSystemRepresentation;
                if (!tmpRep || rename(oldRep, tmpRep) != 0) {
                    sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
                    sqlite3_close(db);
                    WDStateError(error, 7, @"无法重命名文件夹目录，请重试。");
                    return NO;
                }
                if (rename(tmpRep, newRep) != 0) {
                    rename(tmpRep, oldRep);
                    sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
                    sqlite3_close(db);
                    WDStateError(error, 7, @"无法重命名文件夹目录，请重试。");
                    return NO;
                }
                renamedDir = YES;
            } else {
                if (rename(oldRep, newRep) != 0) {
                    sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
                    sqlite3_close(db);
                    WDStateError(error, 7, @"无法重命名文件夹目录，请重试。");
                    return NO;
                }
                renamedDir = YES;
            }
        }
    } else {
        if (WDKind([NSURL fileURLWithPath:newPath isDirectory:YES]) != WDMissing ||
            WDFindBookSubdirectoryName(booksReal, title)) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 7, @"磁盘上已存在同名目录。");
            return NO;
        }
        if (mkdir(newRep, 0700) != 0) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 7, @"无法创建重命名后的文件夹目录。");
            return NO;
        }
        createdDir = YES;
    }

    BOOL ok = WDShelfWrite(db,
        "UPDATE folders SET name=?2,created_at=MAX(created_at+1,?3) "
        "WHERE folder_id=?1 AND created_at BETWEEN 0 AND ?4 AND NOT EXISTS "
        "(SELECT 1 FROM folders WHERE folder_id<>?1 AND name=?2 COLLATE NOCASE)",
        @[folderID, title, @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], YES) &&
        sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        if (renamedDir && oldRep) {
            if (caseOnly) {
                NSString *tmpPath = [booksReal stringByAppendingPathComponent:
                    [@".wd-rename-" stringByAppendingString:[NSUUID UUID].UUIDString]];
                const char *tmpRep = tmpPath.fileSystemRepresentation;
                if (tmpRep && rename(newRep, tmpRep) == 0) rename(tmpRep, oldRep);
            } else {
                rename(newRep, oldRep);
            }
        } else if (createdDir) {
            rmdir(newRep);
        }
        WDStateError(error, 7, @"书架更新失败，请检查名称是否重复或刷新后重试。");
    }
    sqlite3_close(db);
    return ok;
}

+ (BOOL)deleteFolderID:(NSString *)folderID error:(NSError **)error
{
    if (error) *error = nil;
    if (!WDNonempty(folderID)) {
        WDStateError(error, 10, @"文件夹已失效，请刷新书架。");
        return NO;
    }
    NSURL *library = WDLibrary();
    NSURL *books = WDFolder(library, @"books");
    NSString *booksReal = books ? WDRealDirectoryPath(books) : nil;
    if (!booksReal.length) {
        WDStateError(error, 7, @"无法访问书架目录。");
        return NO;
    }
    sqlite3 *db = WDOpenState(library, YES);
    if (!db || sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        WDStateError(error, 7, @"无法打开书架状态库。");
        return NO;
    }
    NSString *folderName = WDFolderNameForID(db, folderID);
    if (!folderName.length) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 10, @"文件夹已失效，请刷新书架。");
        return NO;
    }
    NSString *diskName = WDFindBookSubdirectoryName(booksReal, folderName);
    NSString *dirPath = diskName ? [booksReal stringByAppendingPathComponent:diskName] : nil;
    NSMutableArray<NSArray<NSString *> *> *movedPairs = [NSMutableArray array];
    BOOL removedDir = NO;
    NSString *fsError = nil;
    if (dirPath) {
        NSURL *dirURL = [NSURL fileURLWithPath:dirPath isDirectory:YES];
        if (WDKind(dirURL) != WDDirectory || !dirPath.fileSystemRepresentation) {
            fsError = @"文件夹目录异常或为符号链接，未执行删除。";
        } else {
            NSArray<NSURL *> *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:dirURL
                includingPropertiesForKeys:nil options:0 error:NULL];
            if (!entries) {
                fsError = @"无法读取待删除文件夹内容。";
            } else {
                for (NSURL *entry in entries) {
                    NSString *entryName = entry.lastPathComponent;
                    if (!entryName.length || ![entryName.pathExtension.lowercaseString isEqualToString:@"sqlite"]) continue;
                    NSString *srcPath = [dirPath stringByAppendingPathComponent:entryName];
                    NSURL *srcURL = [NSURL fileURLWithPath:srcPath isDirectory:NO];
                    if (WDKind(srcURL) != WDRegular || !WDIsValidSQLiteFilename(entryName)) {
                        fsError = @"文件夹内存在隐藏或异常的书籍文件，已取消删除并保留原状。";
                        break;
                    }
                    if (!WDNoSidecars(srcURL)) {
                        fsError = @"文件夹内有存在未合并日志侧车的书籍，已取消删除。";
                        break;
                    }
                    NSString *dstPath = WDUniqueDestinationPath(booksReal, entryName);
                    if (!dstPath || !srcPath.fileSystemRepresentation || !dstPath.fileSystemRepresentation ||
                        rename(srcPath.fileSystemRepresentation, dstPath.fileSystemRepresentation) != 0) {
                        fsError = @"未能将书籍安全移回书架根目录，已取消删除。";
                        break;
                    }
                    [movedPairs addObject:@[dstPath, srcPath]];
                }
                if (!fsError) {
                    if (rmdir(dirPath.fileSystemRepresentation) == 0) {
                        removedDir = YES;
                    } else if (errno == ENOTEMPTY || errno == EEXIST) {
                        fsError = @"文件夹内仍有非书籍文件，未删除目录。";
                    } else {
                        fsError = @"无法删除空文件夹目录，已保留所有书籍。";
                    }
                }
            }
        }
    }

    if (fsError) {
        for (NSInteger i = (NSInteger)movedPairs.count - 1; i >= 0; --i) {
            NSArray<NSString *> *pair = movedPairs[(NSUInteger)i];
            rename(pair[0].fileSystemRepresentation, pair[1].fileSystemRepresentation);
        }
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        WDStateError(error, 7, fsError);
        return NO;
    }

    // Include offline books. If even one member could not advance its
    // sync clock, the guarded delete fails and all changes roll back.
    BOOL ok = WDShelfWrite(db,
        "UPDATE book_meta SET folder_id=NULL,last_opened_at=MAX(last_opened_at+1,?2) "
        "WHERE folder_id=?1 AND last_opened_at BETWEEN 0 AND ?3",
        @[folderID, @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], NO) &&
        WDShelfWrite(db, "DELETE FROM folders WHERE folder_id=?1 AND NOT EXISTS "
                     "(SELECT 1 FROM book_meta WHERE folder_id=?1)", @[folderID], YES) &&
        sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        if (removedDir && dirPath.fileSystemRepresentation) mkdir(dirPath.fileSystemRepresentation, 0700);
        for (NSInteger i = (NSInteger)movedPairs.count - 1; i >= 0; --i) {
            NSArray<NSString *> *pair = movedPairs[(NSUInteger)i];
            rename(pair[0].fileSystemRepresentation, pair[1].fileSystemRepresentation);
        }
        WDStateError(error, 7, @"书架更新失败，已保留原有文件夹与书籍。");
    }
    sqlite3_close(db);
    return ok;
}

+ (BOOL)moveBookID:(NSString *)bookID bookURL:(nullable NSURL *)bookURL
        toFolderID:(nullable NSString *)folderID error:(NSError **)error
{
    if (error) *error = nil;
    if ((folderID && !WDNonempty(folderID)) || ![bookID isKindOfClass:[NSString class]] ||
        !WDBookID(bookID) || (bookURL && ![bookURL isKindOfClass:[NSURL class]])) {
        WDStateError(error, 11, @"书籍或文件夹已失效，请刷新书架。");
        return NO;
    }
    if (!bookURL && folderID) {
        WDStateError(error, 11, @"内置示例书无法移入物理文件夹，请导入外部书籍后再整理。");
        return NO;
    }
    NSURL *library = WDLibrary();
    NSURL *books = bookURL ? WDFolder(library, @"books") : nil;
    // The catalog row may predate a replacement or removal of the file.
    sqlite3 *content = WDOpenBook(books, bookURL);
    BOOL matches = content && [WDMeta(content, @"book_id") isEqualToString:bookID];
    sqlite3_close(content);
    if (!matches) {
        WDStateError(error, 11, @"书籍已变更，请刷新书架。");
        return NO;
    }
    if (!bookURL) return YES;

    NSString *srcParentPath = nil, *booksReal = nil;
    NSString *srcPath = WDVerifiedBookFilePath(books, bookURL, &srcParentPath, &booksReal);
    if (!srcPath.length || !srcParentPath.length || !booksReal.length) {
        WDStateError(error, 11, @"书籍路径无效，请刷新书架。");
        return NO;
    }
    sqlite3 *db = WDOpenState(library, YES);
    if (!db || sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        WDStateError(error, 7, @"无法打开书架状态库。");
        return NO;
    }
    NSString *destDirPath = booksReal;
    BOOL createdTargetDir = NO;
    if (folderID) {
        NSString *folderName = WDFolderNameForID(db, folderID);
        if (!folderName.length) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 10, @"目标文件夹已失效，请刷新书架。");
            return NO;
        }
        NSString *diskName = WDFindBookSubdirectoryName(booksReal, folderName);
        if (diskName) {
            destDirPath = [booksReal stringByAppendingPathComponent:diskName];
        } else {
            NSString *normName = folderName.precomposedStringWithCanonicalMapping;
            if (!WDIsValidFolderComponent(normName)) {
                sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
                sqlite3_close(db);
                WDStateError(error, 8, @"目标文件夹名称无效，无法创建目录。");
                return NO;
            }
            destDirPath = [booksReal stringByAppendingPathComponent:normName];
            const char *destRep = destDirPath.fileSystemRepresentation;
            if (!destRep || mkdir(destRep, 0700) != 0) {
                sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
                sqlite3_close(db);
                WDStateError(error, 7, @"无法创建目标文件夹目录。");
                return NO;
            }
            createdTargetDir = YES;
        }
        if (WDKind([NSURL fileURLWithPath:destDirPath isDirectory:YES]) != WDDirectory) {
            if (createdTargetDir && destDirPath.fileSystemRepresentation) rmdir(destDirPath.fileSystemRepresentation);
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 7, @"目标文件夹目录异常或为符号链接，已拒绝移动。");
            return NO;
        }
    }

    BOOL needsRename = ![srcParentPath isEqualToString:destDirPath];
    NSString *dstPath = nil;
    if (needsRename) {
        NSURL *srcURL = [NSURL fileURLWithPath:srcPath isDirectory:NO];
        if (!WDNoSidecars(srcURL)) {
            if (createdTargetDir && destDirPath.fileSystemRepresentation) rmdir(destDirPath.fileSystemRepresentation);
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            sqlite3_close(db);
            WDStateError(error, 11, @"书籍存在未合并的日志侧车文件，暂无法移动。");
            return NO;
        }
        dstPath = WDUniqueDestinationPath(destDirPath, srcPath.lastPathComponent);
        if (!dstPath || !srcPath.fileSystemRepresentation || !dstPath.fileSystemRepresentation ||
            rename(srcPath.fileSystemRepresentation, dstPath.fileSystemRepresentation) != 0) {
            if (createdTargetDir && destDirPath.fileSystemRepresentation) rmdir(destDirPath.fileSystemRepresentation);
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            WDStateError(error, 7, @"未能移动书籍文件，请检查目标目录或存储空间。");
            return NO;
        }
    }

    // No UPSERT on iOS 9. Preserve an existing cover flag and vocab rate.
    BOOL ok = WDShelfWrite(db, "INSERT INTO book_meta(book_id) SELECT ?1 WHERE NOT EXISTS "
                        "(SELECT 1 FROM book_meta WHERE book_id=?1)", @[bookID], NO) &&
        WDShelfWrite(db,
            "UPDATE book_meta SET folder_id=?2,last_opened_at=MAX(last_opened_at+1,?3) "
            "WHERE book_id=?1 AND last_opened_at BETWEEN 0 AND ?4 AND "
            "(?2 IS NULL OR EXISTS(SELECT 1 FROM folders WHERE folder_id=?2))",
            @[bookID, folderID ?: [NSNull null], @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], YES) &&
        sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        if (needsRename && dstPath.fileSystemRepresentation && srcPath.fileSystemRepresentation) {
            rename(dstPath.fileSystemRepresentation, srcPath.fileSystemRepresentation);
        }
        if (createdTargetDir && destDirPath.fileSystemRepresentation) {
            rmdir(destDirPath.fileSystemRepresentation);
        }
        WDStateError(error, 7, @"书架更新失败，请刷新后重试。");
    }
    sqlite3_close(db);
    return ok;
}

+ (BOOL)deleteBookID:(NSString *)bookID bookURL:(NSURL *)bookURL error:(NSError **)error
{
    if (error) *error = nil;
    if (![bookID isKindOfClass:[NSString class]] || !WDBookID(bookID) ||
        ![bookURL isKindOfClass:[NSURL class]] || !bookURL.isFileURL) {
        WDStateError(error, 11, @"内置示例书无法删除，或书籍信息无效。");
        return NO;
    }
    NSURL *library = WDLibrary();
    NSURL *books = library ? WDFolder(library, @"books") : nil;
    if (!library || !books) {
        WDStateError(error, 7, @"无法访问书架目录。");
        return NO;
    }
    NSString *verifiedPath = WDVerifiedBookFilePath(books, bookURL, NULL, NULL);
    if (!verifiedPath.length) {
        WDStateError(error, 11, @"书籍路径无效或超出书库范围，已拒绝删除。");
        return NO;
    }
    NSURL *verifiedURL = [NSURL fileURLWithPath:verifiedPath isDirectory:NO];
    if (WDKind(verifiedURL) != WDRegular || !WDNoSidecars(verifiedURL)) {
        WDStateError(error, 11, @"书籍文件异常、存在硬/符号链接或有未合并日志侧车，已拒绝删除。");
        return NO;
    }
    sqlite3 *content = WDOpenBook(books, verifiedURL);
    BOOL matches = content && [WDMeta(content, @"book_id") isEqualToString:bookID];
    sqlite3_close(content);
    if (!matches) {
        WDStateError(error, 11, @"书籍已变更，请刷新书架。");
        return NO;
    }
    const char *fileRep = verifiedPath.fileSystemRepresentation;
    if (!fileRep) {
        WDStateError(error, 11, @"书籍路径编码无效，已拒绝删除。");
        return NO;
    }

    NSURL *stateURL = [library URLByAppendingPathComponent:@"user_state.sqlite" isDirectory:NO];
    BOOL hasStateFile = WDKind(stateURL) != WDMissing;
    sqlite3 *db = NULL;
    if (hasStateFile) {
        db = WDOpenState(library, YES);
        if (!db || sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
            sqlite3_close(db);
            WDStateError(error, 7, @"无法打开书架状态库，未删除书籍。");
            return NO;
        }
    }

    if (WDKind(verifiedURL) != WDRegular || !WDNoSidecars(verifiedURL)) {
        if (db) { sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL); sqlite3_close(db); }
        WDStateError(error, 11, @"书籍状态已变更或存在日志侧车，已取消删除。");
        return NO;
    }
    if (unlink(fileRep) != 0) {
        if (db) { sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL); sqlite3_close(db); }
        WDStateError(error, 7, @"未能删除书籍文件，请检查存储状态后重试。");
        return NO;
    }

    BOOL ok = YES;
    if (db) {
        // Keep vocab and review history intact; only remove the shelf metadata row.
        ok = WDShelfWrite(db, "DELETE FROM book_meta WHERE book_id=?1", @[bookID], NO) &&
            sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
        if (!ok) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            WDStateError(error, 7, @"书籍文件已删除，但未能清理书架记录，请刷新书架。");
        }
        sqlite3_close(db);
    }
    return ok;
}

+ (nullable NSURL *)existingBookURLForBookID:(NSString *)bookID
{
    if (!WDBookID(bookID)) return nil;
    NSURL *books = WDFolder(WDLibrary(), @"books");
    if (!books) return nil;
    NSArray<NSDictionary<NSString *, id> *> *candidates = nil;
    if (!WDScanBooksDirectory(books, NULL, &candidates, NULL)) return nil;
    NSArray<NSDictionary<NSString *, id> *> *sorted = [candidates sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"relativePath"] compare:b[@"relativePath"] options:NSLiteralSearch];
    }];
    for (NSDictionary *cand in sorted) {
        @autoreleasepool {
            NSURL *url = cand[@"url"];
            sqlite3 *db = WDOpenBook(books, url);
            if (!db) continue;
            NSString *foundID = WDMeta(db, @"book_id");
            sqlite3_close(db);
            if ([foundID isEqualToString:bookID]) return url;
        }
    }
    return nil;
}

+ (NSArray<NSDictionary<NSString *, id> *> *)bookCatalogWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *folder = WDLibrary(), *books = WDFolder(folder, @"books");
    NSError *failure = nil;
    NSArray<NSString *> *diskSubdirs = nil;
    NSArray<NSDictionary<NSString *, id> *> *candidates = nil;
    BOOL scanOK = books && WDScanBooksDirectory(books, &diskSubdirs, &candidates, &failure);

    NSMutableDictionary<NSString *, NSDictionary *> *chosenMeta = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *chosenRelPath = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSArray *> *chosenChapters = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, id> *bookFolderNames = [NSMutableDictionary dictionary];
    for (NSDictionary *cand in candidates) {
        @autoreleasepool {
            NSURL *file = cand[@"url"];
            NSString *relPath = cand[@"relativePath"];
            NSArray *chapters = nil;
            NSDictionary *meta = WDReadBookDescriptor(books, file, &chapters);
            if (!meta || !chapters.count) continue;
            NSString *key = meta[@"bookID"];
            NSString *oldRel = chosenRelPath[key];
            if (!oldRel || [relPath compare:oldRel options:NSLiteralSearch] == NSOrderedAscending) {
                chosenMeta[key] = meta;
                chosenRelPath[key] = relPath;
                chosenChapters[key] = chapters;
                id folderName = cand[@"folderName"];
                bookFolderNames[key] = folderName ?: [NSNull null];
            }
        }
    }

    if (scanOK) WDSyncDiskFoldersAndBooks(folder, diskSubdirs, bookFolderNames);

    sqlite3 *state = WDOpenState(folder, NO);
    sqlite3_stmt *query = WDShelfQuery(state);
    NSMutableDictionary<NSString *, NSDictionary *> *byID = [NSMutableDictionary dictionary];
    for (NSString *key in chosenMeta) {
        NSMutableDictionary *row = [chosenMeta[key] mutableCopy];
        WDAttachShelfRow(row, chosenChapters[key], query);
        byID[key] = [row copy];
    }
    NSArray *sampleChapters = nil;
    NSDictionary *sampleMeta = WDReadBookDescriptor(nil, nil, &sampleChapters);
    NSDictionary *sample = nil;
    if (sampleMeta && sampleChapters.count) {
        NSMutableDictionary *sampleRow = [sampleMeta mutableCopy];
        WDAttachShelfRow(sampleRow, sampleChapters, query);
        sample = [sampleRow copy];
    }
    sqlite3_finalize(query);
    sqlite3_close(state);

    NSArray *catalog = [byID.allValues sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"updatedAt" ascending:NO],
        [NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"bookID" ascending:YES]
    ]];
    // A recent sample must not outrank external books or replace a matching import.
    if (sample && !byID[sample[@"bookID"]]) catalog = [catalog arrayByAddingObject:sample];
    if (error && (!scanOK || !catalog.count)) {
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
        _bookURL = [bookURL copy];
        _bookID = [WDMeta(_content, @"book_id") copy];
        _title = [WDMeta(_content, @"title") copy];
        _chapters = WDReadChapters(_content);
        if (WDBookID(_bookID) && _title.length && _chapters.count) {
            _state = WDOpenState(folder, YES); // State failure must not block reading.
            _createdOnMainThread = [NSThread isMainThread];
            _loadedCatalogGeneration = 0;
            _loadedMemoryWarningGeneration = WDCurrentMemoryWarningGeneration();
            NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
            [center addObserver:self selector:@selector(briefChanged:)
                name:WDBriefChoice object:nil];
            [center addObserver:self selector:@selector(dictionaryCatalogChanged:)
                name:WDDictionaryCatalogChangedNotification object:nil];
            [center addObserver:self selector:@selector(memoryWarningReceived:)
                name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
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

- (void)closeBriefHandle
{
    sqlite3_finalize(_sharedBrief);
    _sharedBrief = NULL;
    sqlite3_close(_briefDB);
    _briefDB = NULL;
}

- (void)closeDetailPool
{
    for (WDDetailConnection *entry in _detailPool) [entry close];
    [_detailPool removeAllObjects];
}

- (void)closeDetailEntryForDictionaryID:(NSString *)dictionaryID path:(NSString *)path
{
    for (NSInteger i = (NSInteger)_detailPool.count - 1; i >= 0; --i) {
        WDDetailConnection *cached = _detailPool[(NSUInteger)i];
        if ([cached.dictionaryID isEqualToString:dictionaryID] || [cached.path isEqualToString:path]) {
            [cached close];
            [_detailPool removeObjectAtIndex:(NSUInteger)i];
        }
    }
}

- (void)dealloc
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:WDBriefChoice object:nil];
    [center removeObserver:self name:WDDictionaryCatalogChangedNotification object:nil];
    [center removeObserver:self name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    [self closeDetailPool];
    [self closeBriefHandle];
    sqlite3_finalize(_bookBrief);
    _bookBrief = NULL;
    sqlite3_finalize(_ratingStmt);
    _ratingStmt = NULL;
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

- (NSArray<NSDictionary *> *)assetPlacementsForChapterID:(NSInteger)chapterID
{
    if (!_bookURL || ![self validChapter:chapterID offset:0]) return @[];
    // Match the importer's limits. The join does not materialize the data BLOB.
    const char *sql =
        "SELECT p.asset_id,p.char_offset,p.ordinal,a.width,a.height "
        "FROM asset_placements p JOIN assets a ON a.asset_id=p.asset_id "
        "WHERE p.chapter_index=?1 AND length(p.asset_id)=64 "
        "AND p.char_offset BETWEEN 0 AND ?2 AND p.ordinal BETWEEN 1 AND 12000 "
        "AND a.width BETWEEN 1 AND 32768 AND a.height BETWEEN 1 AND 32768 "
        "AND a.width*a.height<=80000000 AND a.mime_type IN ('image/jpeg','image/png','image/gif') "
        "ORDER BY p.char_offset,p.ordinal LIMIT 12000";
    sqlite3_stmt *stmt = NULL;
    int status = SQLITE_ERROR;
    NSMutableArray *rows = [NSMutableArray array];
    if (sqlite3_prepare_v2(_content, sql, -1, &stmt, NULL) == SQLITE_OK &&
        sqlite3_bind_int64(stmt, 1, chapterID) == SQLITE_OK &&
        sqlite3_bind_int64(stmt, 2, [_chapters[chapterID][@"char_count"] longLongValue]) == SQLITE_OK) {
        while ((status = sqlite3_step(stmt)) == SQLITE_ROW) {
            NSString *key = WDText(stmt, 0);
            NSNumber *offset = WDInteger(stmt, 1), *ordinal = WDInteger(stmt, 2);
            NSNumber *width = WDInteger(stmt, 3), *height = WDInteger(stmt, 4);
            if (WDBookID(key) && offset && ordinal && width && height) {
                [rows addObject:@{@"asset_id":key, @"char_offset":offset, @"ordinal":ordinal,
                                  @"width":width, @"height":height}];
            }
        }
    }
    sqlite3_finalize(stmt);
    return status == SQLITE_DONE ? [rows copy] : @[];
}

+ (NSData *)assetDataWithID:(NSString *)assetID bookID:(NSString *)bookID bookURL:(NSURL *)bookURL
{
    if (!bookURL || !WDBookID(assetID) || !WDBookID(bookID)) return nil;
    sqlite3 *db = WDOpenBook(WDFolder(WDLibrary(), @"books"), bookURL);
    if (!db) return nil;
    // Limit this independent handle, never the reader's chapter/paragraph queries.
    const int limit = 12 * 1024 * 1024;
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, limit + 4096);
    const char *sql = "SELECT data FROM assets WHERE asset_id=?1 AND typeof(data)='blob' "
                      "AND length(data) BETWEEN 1 AND ?2 AND (SELECT value FROM meta WHERE key='book_id')=?3";
    sqlite3_stmt *stmt = NULL;
    NSData *result = nil;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK &&
        WDBindText(stmt, 1, assetID) && sqlite3_bind_int(stmt, 2, limit) == SQLITE_OK &&
        WDBindText(stmt, 3, bookID) && sqlite3_step(stmt) == SQLITE_ROW) {
        const void *bytes = sqlite3_column_blob(stmt, 0);
        int count = sqlite3_column_bytes(stmt, 0);
        if (bytes && count > 0 && count <= limit) result = [NSData dataWithBytes:bytes length:(NSUInteger)count];
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return result;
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

+ (NSArray<NSDictionary *> *)searchBookID:(NSString *)bookID bookURL:(NSURL *)bookURL query:(NSString *)query
{
    NSString *needle = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!needle.length || needle.length > 128 || !WDBookID(bookID)) return nil;
    sqlite3 *db = WDOpenBook(bookURL ? WDFolder(WDLibrary(), @"books") : nil, bookURL);
    if (!db) return nil;
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024);
    sqlite3_stmt *stmt = NULL;
    // Pin the identity check and scan to the same read transaction. Do not use
    // SQL LIKE (wildcards), instr() (code points), or a lowercased text copy
    // (case conversion can change length). Match the actual reader string.
    BOOL ok = sqlite3_exec(db, "BEGIN", NULL, NULL, NULL) == SQLITE_OK &&
        [WDMeta(db, @"book_id") isEqualToString:bookID] &&
        sqlite3_prepare_v2(db, "SELECT chapter_index,para_index,char_offset,text FROM paragraphs "
                          "ORDER BY chapter_index,para_index", -1, &stmt, NULL) == SQLITE_OK;
    NSArray *chapters = ok ? WDReadChapters(db) : nil;
    NSMutableArray *hits = [NSMutableArray array];
    NSUInteger chapter = NSNotFound, para = 0, end = 0;
    int status = SQLITE_ERROR;
    while (chapters.count && hits.count < 100 && (status = sqlite3_step(stmt)) == SQLITE_ROW) {
        @autoreleasepool {
            NSNumber *index = WDInteger(stmt, 0), *row = WDInteger(stmt, 1), *offset = WDInteger(stmt, 2);
            NSString *text = WDText(stmt, 3);
            if (!index || index.unsignedLongLongValue >= chapters.count || !row || !offset || !text.length) break;
            if (chapter != index.unsignedIntegerValue) {
                chapter = index.unsignedIntegerValue;
                para = end = 0;
            }
            NSUInteger total = [chapters[chapter][@"char_count"] unsignedIntegerValue];
            NSUInteger start = end + (para ? 1 : 0);
            if (start > total || row.unsignedLongLongValue != para || offset.unsignedLongLongValue != start ||
                text.length > total - start) break;
            end = start + text.length;
            ++para;
            NSUInteger from = 0;
            while (from < text.length && hits.count < 100) {
                NSRange hit = [text rangeOfString:needle options:NSLiteralSearch | NSCaseInsensitiveSearch
                                           range:NSMakeRange(from, text.length - from)];
                if (hit.location == NSNotFound || !hit.length) break;
                from = NSMaxRange(hit);
                NSUInteger left = hit.location > 36 ? hit.location - 36 : 0;
                NSUInteger right = MIN(from + 36, text.length);
                // Do not split UTF-16 pairs at either edge of the excerpt.
                if (left && CFStringIsSurrogateLowCharacter([text characterAtIndex:left])) --left;
                if (right < text.length && CFStringIsSurrogateLowCharacter([text characterAtIndex:right])) ++right;
                [hits addObject:@{@"chapter_index": index, @"title": chapters[chapter][@"title"],
                    @"char_offset": @(start + hit.location),
                    @"context": [text substringWithRange:NSMakeRange(left, right - left)]}];
            }
        }
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return (status == SQLITE_DONE || hits.count == 100) ? [hits copy] : nil;
}

- (NSArray<NSDictionary *> *)bookmarks
{
    if (!_state) return @[];
    NSMutableArray *rows = [NSMutableArray array];
    sqlite3_stmt *stmt = NULL;
    int status = SQLITE_ERROR;
    if (sqlite3_prepare_v2(_state,
        "SELECT bookmark_id,chapter_id,char_offset,note FROM bookmarks WHERE book_id=?1 "
        "ORDER BY chapter_id,char_offset,created_at,bookmark_id", -1, &stmt, NULL) == SQLITE_OK &&
        WDBindText(stmt, 1, _bookID)) {
        while ((status = sqlite3_step(stmt)) == SQLITE_ROW) {
            NSString *key = WDText(stmt, 0);
            NSNumber *chapter = WDInteger(stmt, 1), *offset = WDInteger(stmt, 2);
            // Keep unresolved imported bookmarks intact, but never jump to them.
            if (!WDNonempty(key) || !chapter || !offset || chapter.unsignedLongLongValue >= _chapters.count ||
                offset.unsignedLongLongValue > NSUIntegerMax ||
                ![self validChapter:chapter.integerValue offset:offset.unsignedIntegerValue]) continue;
            [rows addObject:@{@"bookmark_id": key, @"chapter_id": chapter, @"char_offset": offset,
                @"title": _chapters[chapter.unsignedIntegerValue][@"title"], @"note": WDText(stmt, 3) ?: @""}];
        }
    }
    sqlite3_finalize(stmt);
    return status == SQLITE_DONE ? [rows copy] : @[];
}

- (BOOL)addBookmarkAtChapterID:(NSInteger)chapterID charOffset:(NSUInteger)offset note:(NSString *)note
{
    if (!_state || offset > WDMaxEpoch || ![self validChapter:chapterID offset:offset]) return NO;
    // Repeated taps at a position are idempotent; do not replace synced notes.
    return WDShelfWrite(_state,
        "INSERT INTO bookmarks(bookmark_id,book_id,chapter_id,char_offset,note,created_at) "
        "SELECT ?1,?2,?3,?4,?5,?6 WHERE NOT EXISTS "
        "(SELECT 1 FROM bookmarks WHERE book_id=?2 AND chapter_id=?3 AND char_offset=?4)",
        @[[NSUUID UUID].UUIDString, _bookID, @(chapterID), @(offset), note ?: [NSNull null], @(WDNowMilliseconds())], NO);
}

- (BOOL)removeBookmarkID:(NSString *)bookmarkID
{
    return _state && WDNonempty(bookmarkID) &&
        WDShelfWrite(_state, "DELETE FROM bookmarks WHERE book_id=?1 AND bookmark_id=?2", @[_bookID, bookmarkID], YES);
}

+ (NSArray<NSDictionary<NSString *, id> *> *)dictionaryCatalog
{
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *file in WDDictionaryFiles())
        [rows addObject:@{@"dictionaryID": file[@"dictionaryID"], @"title": file[@"title"]}];
    return [rows copy];
}

+ (NSString *)briefDictionaryIDForCatalog:(NSArray *)catalog
{
    NSString *stored = [[NSUserDefaults standardUserDefaults] stringForKey:WDBriefChoice];
    return WDDictionaryForID(catalog, stored)[@"dictionaryID"] ?: catalog.firstObject[@"dictionaryID"];
}

+ (NSArray<NSString *> *)detailDictionaryIDsForCatalog:(NSArray *)catalog
{
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:WDDetailChoices];
    NSMutableOrderedSet *keys = [NSMutableOrderedSet orderedSet];
    for (NSUInteger i = 0; i < MIN(stored.count, WDMaxDictionaries); ++i) {
        NSDictionary *file = WDDictionaryForID(catalog, stored[i]);
        if (file) [keys addObject:file[@"dictionaryID"]];
    }
    if (!keys.count && catalog.count) [keys addObject:catalog.firstObject[@"dictionaryID"]];
    return keys.array;
}

+ (void)notifyDictionaryCatalogChanged
{
    WDBumpCatalogGeneration();
    pthread_mutex_lock(&WDFrequencyLock);
    WDFrequencyReloadRequested = YES;
    pthread_mutex_unlock(&WDFrequencyLock);
    [[NSNotificationCenter defaultCenter] postNotificationName:WDDictionaryCatalogChangedNotification object:nil];
}

+ (void)setBriefDictionaryID:(NSString *)dictionaryID
{
    [[NSUserDefaults standardUserDefaults] setObject:dictionaryID forKey:WDBriefChoice];
    [[NSNotificationCenter defaultCenter] postNotificationName:WDBriefChoice object:nil];
    [self notifyDictionaryCatalogChanged];
}

- (void)briefChanged:(NSNotification *)notification
{
    // May be posted on any thread; only mark dirty so the owning thread closes handles.
    self.briefResolved = NO;
}

- (void)dictionaryCatalogChanged:(NSNotification *)notification
{
    // May be posted on any thread; never call sqlite3_close here.
    self.catalogDirty = YES;
    self.briefResolved = NO;
}

- (void)memoryWarningReceived:(NSNotification *)notification
{
    uint64_t next = WDBumpMemoryWarningGeneration();
    // Release pooled detail handles immediately only when safe on the owning thread.
    if (_createdOnMainThread && [NSThread isMainThread]) {
        _loadedMemoryWarningGeneration = next;
        [self closeDetailPool];
    }
}

+ (void)setDetailDictionaryIDs:(NSArray<NSString *> *)dictionaryIDs
{
    [[NSUserDefaults standardUserDefaults] setObject:dictionaryIDs forKey:WDDetailChoices];
    [self notifyDictionaryCatalogChanged];
}

- (void)invalidateDictionaryStateIfNeeded
{
    uint64_t currentCatalog = WDCurrentCatalogGeneration();
    if (currentCatalog != _loadedCatalogGeneration || self.catalogDirty) {
        self.catalogDirty = NO;
        _loadedCatalogGeneration = currentCatalog;
        _dictionaryFiles = nil;
        self.briefResolved = NO;
        [self closeBriefHandle];
        [self closeDetailPool];
    } else if (!self.briefResolved) {
        [self closeBriefHandle];
    }
    uint64_t currentMemWarn = WDCurrentMemoryWarningGeneration();
    if (currentMemWarn != _loadedMemoryWarningGeneration) {
        _loadedMemoryWarningGeneration = currentMemWarn;
        [self closeDetailPool];
    }
}

- (sqlite3 *)detailDatabaseForEntry:(NSDictionary *)file
{
    NSString *dictionaryID = file[@"dictionaryID"];
    NSURL *url = file[@"url"];
    if (!dictionaryID.length || !url.isFileURL) return NULL;
    // Recheck directory containment, sidecars and file stamp before reusing a handle.
    NSURL *folder = url.URLByDeletingLastPathComponent;
    if (WDKind(folder.URLByDeletingLastPathComponent) != WDDirectory || WDKind(folder) != WDDirectory ||
        !WDNoSidecars(url)) {
        [self closeDetailEntryForDictionaryID:dictionaryID path:url.path];
        return NULL;
    }
    WDFileStamp stamp;
    if (!WDReadFileStamp(url, &stamp)) {
        [self closeDetailEntryForDictionaryID:dictionaryID path:url.path];
        return NULL;
    }
    NSString *path = url.path;
    for (NSUInteger i = 0; i < _detailPool.count; ++i) {
        WDDetailConnection *cached = _detailPool[i];
        if ([cached.dictionaryID isEqualToString:dictionaryID] &&
            [cached.path isEqualToString:path] &&
            WDFileStampEqual(cached.stamp, stamp) && cached.db) {
            if (i + 1 < _detailPool.count) {
                [_detailPool removeObjectAtIndex:i];
                [_detailPool addObject:cached];
            }
            return cached.db;
        }
    }
    [self closeDetailEntryForDictionaryID:dictionaryID path:path];
    sqlite3 *db = WDOpenDictionary(url);
    if (!db) return NULL;
    WDFileStamp verifiedStamp;
    if (!WDReadFileStamp(url, &verifiedStamp) || !WDFileStampEqual(stamp, verifiedStamp)) {
        sqlite3_close(db);
        return NULL;
    }
    if (!_detailPool) _detailPool = [NSMutableArray arrayWithCapacity:WDMaxDetailPoolSize];
    while (_detailPool.count >= WDMaxDetailPoolSize) {
        WDDetailConnection *oldest = _detailPool.firstObject;
        [oldest close];
        [_detailPool removeObjectAtIndex:0];
    }
    WDDetailConnection *connection = [[WDDetailConnection alloc] init];
    connection.dictionaryID = dictionaryID;
    connection.path = path;
    connection.stamp = verifiedStamp;
    connection.db = db;
    [_detailPool addObject:connection];
    return db;
}

- (NSArray<NSDictionary<NSString *, id> *> *)definitionsForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!key.length) return @[];
    [self invalidateDictionaryStateIfNeeded];
    if (!_dictionaryFiles) _dictionaryFiles = WDDictionaryFiles();
    NSArray *words = WDHeadwords(key);
    NSMutableArray *results = [NSMutableArray array];
    // Reuse a bounded read-only pool (max 3 handles) keyed by dictionaryID and
    // file stamp so repeated taps avoid repeated SQLite open/pragma checks.
    for (NSString *dictionaryID in [WDStorage detailDictionaryIDsForCatalog:_dictionaryFiles]) {
        NSDictionary *file = WDDictionaryForID(_dictionaryFiles, dictionaryID);
        sqlite3 *db = [self detailDatabaseForEntry:file];
        if (!db) continue;
        NSMutableDictionary *entry = [WDLookup(db, YES, NULL, words) mutableCopy];
        if (!entry) continue;
        entry[@"dictionaryID"] = dictionaryID;
        entry[@"dictionaryTitle"] = file[@"title"];
        [results addObject:[entry copy]];
    }
    if (results.count) return [results copy];
    NSMutableDictionary *local = [WDLookup(_content, NO, NULL, words) mutableCopy];
    if (!local) return @[];
    local[@"dictionaryID"] = @"book";
    local[@"dictionaryTitle"] = @"本书词典";
    return @[[local copy]];
}

+ (NSArray<NSString *> *)headwordCandidatesForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    return key.length ? WDHeadwords(key) : @[];
}

+ (nullable NSNumber *)frequencyRankForWord:(NSString *)word
{
    if (![word isKindOfClass:[NSString class]]) return nil;
    NSString *key = WDWordKey(word);
    if (!key.length || !WDIsWordKey(key)) return nil;
    NSDictionary<NSString *, NSNumber *> *ranks = nil;
    WDCopyFrequencySnapshot(&ranks, NULL);
    return WDLookupFrequencyRankInTable(ranks, key);
}

+ (BOOL)hasFrequencyTable
{
    NSDictionary<NSString *, NSNumber *> *ranks = nil;
    WDCopyFrequencySnapshot(&ranks, NULL);
    return ranks.count > 0;
}

+ (NSDictionary<NSString *, id> *)frequencyTableStatus
{
    WDRefreshFrequencyTable(YES, NO);
    pthread_mutex_lock(&WDFrequencyLock);
    NSUInteger count = WDFrequencyRanks.count;
    BOOL loaded = count > 0;
    BOOL hasDefs = WDFrequencyDefinitions.count > 0;
    BOOL exists = WDFrequencyFileExists;
    NSString *filename = WDFrequencyFilename ?: WDFrequencyFileName;
    NSString *error = WDFrequencyLastError ?: @"";
    pthread_mutex_unlock(&WDFrequencyLock);
    return @{
        @"loaded": @(loaded),
        @"count": @(count),
        @"filename": filename,
        @"error": error,
        @"hasDefinitions": @(hasDefs),
        @"exists": @(exists),
    };
}

+ (BOOL)validateFrequencyJSONAtURL:(NSURL *)url count:(NSUInteger *)count error:(NSError **)error
{
    if (error) *error = nil;
    if (count) *count = 0;
    NSData *data = WDReadBoundedFile(url, WDMaxFrequencyFileSize, NULL, error);
    if (!data) return NO;
    return WDParseFrequencyData(data, NULL, NULL, count, error);
}

+ (BOOL)installFrequencyJSONFromURL:(NSURL *)url error:(NSError **)error
{
    if (error) *error = nil;
    NSData *data = WDReadBoundedFile(url, WDMaxFrequencyFileSize, NULL, error);
    if (!data) return NO;
    NSDictionary<NSString *, NSNumber *> *ranks = nil;
    NSDictionary<NSString *, NSString *> *defs = nil;
    if (!WDParseFrequencyData(data, &ranks, &defs, NULL, error)) return NO;

    NSURL *library = WDLibrary();
    if (!library || WDKind(library) != WDDirectory) {
        WDStateError(error, 33, @"无法访问 WordDrizzle 文档目录。");
        return NO;
    }
    NSURL *target = [library URLByAppendingPathComponent:WDFrequencyFileName isDirectory:NO];
    WDFileKind existingKind = WDKind(target);
    if (existingKind != WDMissing && existingKind != WDRegular) {
        WDStateError(error, 34, @"目标 frequency.json 路径异常，未覆盖。");
        return NO;
    }
    NSString *tmpName = [NSString stringWithFormat:@".frequency-%@.tmp", NSUUID.UUID.UUIDString];
    NSURL *tmpURL = [library URLByAppendingPathComponent:tmpName isDirectory:NO];
    const char *tmpRep = tmpURL.path.fileSystemRepresentation;
    const char *targetRep = target.path.fileSystemRepresentation;
    if (!tmpRep || !targetRep) {
        WDStateError(error, 35, @"词频文件路径编码无效。");
        return NO;
    }
    int fd = open(tmpRep, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) {
        WDStateError(error, 36, @"无法创建临时词频文件。");
        return NO;
    }
    BOOL ok = WDWriteAllBytes(fd, data.bytes, data.length) &&
              fsync(fd) == 0 &&
              fchmod(fd, 0644) == 0;
    if (close(fd) != 0) ok = NO;
    if (!ok) {
        unlink(tmpRep);
        WDStateError(error, 37, @"写入词频文件失败，请检查可用空间。");
        return NO;
    }
    WDFileKind recheckKind = WDKind(target);
    if ((recheckKind != WDMissing && recheckKind != WDRegular) || rename(tmpRep, targetRep) != 0) {
        unlink(tmpRep);
        WDStateError(error, 38, @"替换 frequency.json 失败，请重试。");
        return NO;
    }
    WDFileStamp newStamp = {0};
    BOOL hasStamp = WDReadFileStamp(target, &newStamp);
    WDCommitFrequencyState(0, NO, target.path, ranks, defs, hasStamp, newStamp, YES,
                           WDFrequencyFileName, nil);
    [self notifyDictionaryCatalogChanged];
    return YES;
}

+ (BOOL)removeFrequencyJSONWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *library = WDLibrary();
    if (!library || WDKind(library) != WDDirectory) {
        WDStateError(error, 33, @"无法访问 WordDrizzle 文档目录。");
        return NO;
    }
    NSURL *target = [library URLByAppendingPathComponent:WDFrequencyFileName isDirectory:NO];
    WDFileStamp zeroStamp = {0};
    WDFileKind kind = WDKind(target);
    if (kind == WDMissing) {
        WDCommitFrequencyState(0, NO, target.path, nil, nil, NO, zeroStamp, NO, nil, nil);
        [self notifyDictionaryCatalogChanged];
        return YES;
    }
    if (kind != WDRegular || !target.path.fileSystemRepresentation) {
        WDStateError(error, 34, @"frequency.json 文件类型异常，未删除。");
        return NO;
    }
    if (unlink(target.path.fileSystemRepresentation) != 0 && errno != ENOENT) {
        WDStateError(error, 39, @"无法删除 frequency.json，请重试。");
        return NO;
    }
    WDCommitFrequencyState(0, NO, target.path, nil, nil, NO, zeroStamp, NO, nil, nil);
    [self notifyDictionaryCatalogChanged];
    return YES;
}

+ (void)reloadFrequencyTable
{
    WDRefreshFrequencyTable(YES, YES);
}

+ (NSDictionary<NSString *, NSString *> *)briefDefinitionsForWords:(NSArray<NSString *> *)words
{
    if (!words.count) return @{};
    NSArray *files = WDDictionaryFiles();
    NSString *selected = [WDStorage briefDictionaryIDForCatalog:files];
    sqlite3 *briefDB = selected ? WDOpenDictionary(WDDictionaryForID(files, selected)[@"url"]) : NULL;
    sqlite3_stmt *briefStmt = NULL;
    NSDictionary<NSString *, NSString *> *freqDefs = nil;
    WDCopyFrequencySnapshot(NULL, &freqDefs);
    NSMutableDictionary<NSString *, NSString *> *results = [NSMutableDictionary dictionary];
    for (NSString *raw in words) {
        if (![raw isKindOfClass:[NSString class]]) continue;
        @autoreleasepool {
            NSString *key = WDWordKey(raw);
            if (!key.length || results[key]) continue;
            NSString *brief = nil;
            if (briefDB) {
                NSDictionary *entry = WDLookup(briefDB, YES, &briefStmt, WDHeadwords(key));
                NSString *value = entry[@"brief_zh"];
                if ([value isKindOfClass:[NSString class]] && value.length) brief = value;
            }
            if (!brief.length && freqDefs.count) {
                brief = WDLookupFrequencyDefinitionInTable(freqDefs, key);
            }
            if (brief.length) results[key] = brief;
        }
    }
    if (briefStmt) sqlite3_finalize(briefStmt);
    if (briefDB) sqlite3_close(briefDB);
    return [results copy];
}

- (nullable NSDictionary<NSString *, id> *)summaryForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!key.length) return nil;
    [self invalidateDictionaryStateIfNeeded];
    if (!_dictionaryFiles) _dictionaryFiles = WDDictionaryFiles();
    if (!self.briefResolved) {
        self.briefResolved = YES;
        NSString *selected = [WDStorage briefDictionaryIDForCatalog:_dictionaryFiles];
        [self closeBriefHandle];
        _briefDB = selected ? WDOpenDictionary(WDDictionaryForID(_dictionaryFiles, selected)[@"url"]) : NULL;
    }
    NSArray *words = WDHeadwords(key);
    NSDictionary *entry = WDLookup(_briefDB, YES, &_sharedBrief, words) ?: WDLookup(_content, NO, &_bookBrief, words);
    NSDictionary<NSString *, NSNumber *> *freqRanks = nil;
    NSDictionary<NSString *, NSString *> *freqDefs = nil;
    WDCopyFrequencySnapshot(&freqRanks, &freqDefs);
    NSNumber *freqRank = WDLookupFrequencyRankInTable(freqRanks, key);
    if (entry) {
        if (freqRanks.count) {
            NSMutableDictionary *merged = [entry mutableCopy];
            merged[@"freq_rank"] = freqRank ?: [NSNull null];
            return [merged copy];
        }
        return entry;
    }
    NSString *fallbackBrief = !_dictionaryFiles.count ? WDLookupFrequencyDefinitionInTable(freqDefs, key) : nil;
    if (freqRank || fallbackBrief.length) {
        // A frequency hit is not dictionary evidence that this form is its own lemma.
        return @{
            @"headword": key,
            @"lemma": @"",
            @"freq_rank": freqRank ?: [NSNull null],
            @"brief_zh": fallbackBrief ?: @""
        };
    }
    return nil;
}

- (NSString *)ratingForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!_state || !key.length) return nil;
    if (!_ratingStmt &&
        sqlite3_prepare_v2(_state, "SELECT rating FROM vocab WHERE word_key=?1", -1, &_ratingStmt, NULL) != SQLITE_OK) {
        sqlite3_finalize(_ratingStmt);
        _ratingStmt = NULL;
        return nil;
    }
    NSString *result = nil;
    BOOL ok = WDLookupVocabRating(_ratingStmt, key, &result);
    // Always reset and clear bindings to release the read lock on _state before
    // any dictionary lookup or subsequent write transaction.
    sqlite3_reset(_ratingStmt);
    sqlite3_clear_bindings(_ratingStmt);
    // Phrases never fall back to single-word lemmas or stripped stems.
    if (ok && !result && WDIsWordKey(key)) {
        NSDictionary *entry = WDHasASCIILetter(key) ? [self summaryForWord:key] : nil;
        NSArray<NSString *> *fallbacks = WDLemmaFallbackCandidates(key, entry[@"headword"], entry[@"lemma"]);
        for (NSString *candidate in fallbacks) {
            if (!WDLookupVocabRating(_ratingStmt, candidate, &result)) break;
            if (result) break;
        }
        sqlite3_reset(_ratingStmt);
        sqlite3_clear_bindings(_ratingStmt);
    }
    return result;
}

- (void)invalidatePhraseIndex { _phraseIndex = nil; }

- (void)indexPhrase:(NSString *)key rating:(NSString *)rating
{
    if (!_phraseIndex || key.length > 512 || ![key containsString:@" "]) return;
    NSMutableArray *tokens = [NSMutableArray array];
    [key enumerateSubstringsInRange:NSMakeRange(0, key.length) options:NSStringEnumerationByWords
        usingBlock:^(NSString *token, NSRange range, NSRange enclosing, BOOL *stop) {
            [tokens addObject:token];
        }];
    if (tokens.count < 2) return;
    NSString *first = tokens.firstObject;
    NSMutableArray *bucket = _phraseIndex[first] ?: [NSMutableArray array];
    NSUInteger i = 0;
    while (i < bucket.count && [bucket[i][@"tokens"] count] > tokens.count) i++;
    for (NSUInteger j = i; j < bucket.count; j++) {
        if ([bucket[j][@"key"] isEqual:key]) { [bucket removeObjectAtIndex:j]; break; }
    }
    [bucket insertObject:@{@"key":key, @"rating":rating, @"tokens":tokens} atIndex:i];
    _phraseIndex[first] = bucket;
}

- (NSDictionary<NSString *, NSArray<NSDictionary *> *> *)phraseIndex
{
    if (!_state) return @{};
    if (_phraseIndex) return _phraseIndex;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(_state, "SELECT word_key,rating FROM vocab WHERE instr(word_key,' ')>0 AND length(word_key)<=512", -1, &stmt, NULL);
    if (rc == SQLITE_OK) {
        _phraseIndex = [NSMutableDictionary dictionary];
        while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
            NSString *key = WDText(stmt, 0), *rating = WDText(stmt, 1);
            if (key && rating) [self indexPhrase:key rating:rating];
        }
        if (rc != SQLITE_DONE) _phraseIndex = nil;
    }
    sqlite3_finalize(stmt);
    return _phraseIndex ?: @{};
}

- (NSDictionary<NSString *, NSString *> *)ratingsForPhraseKeys:(NSArray<NSString *> *)keys includeHiddenRatings:(BOOL)includeHiddenRatings
{
    if (!_state || !keys.count) return @{};
    // Filter to valid space-containing phrases first so we never run all-NULL IN batches.
    NSMutableArray<NSString *> *phrases = [NSMutableArray array];
    for (NSString *key in keys) {
        if ([key isKindOfClass:[NSString class]] && [key containsString:@" "]) {
            [phrases addObject:key];
        }
    }
    if (!phrases.count) return @{};
    // Reuse one bounded primary-key query. Clear bindings so an incomplete last
    // batch cannot inherit earlier keys. No context or full vocabulary scan.
    NSUInteger width = MIN(phrases.count, 128u);
    NSMutableString *sql = [NSMutableString stringWithString:@"SELECT word_key,rating FROM vocab WHERE word_key IN (?"];
    for (NSUInteger i = 1; i < width; ++i) [sql appendString:@",?"];
    [sql appendString:includeHiddenRatings ? @") AND rating IN ('1','2','3','4','5','w','i')"
                                           : @") AND rating IN ('1','2','3','4','5')"];

    sqlite3_stmt *statement = NULL;
    BOOL ok = sqlite3_prepare_v2(_state, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK;
    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    for (NSUInteger base = 0; ok && base < phrases.count; base += width) {
        @autoreleasepool {
            ok = sqlite3_reset(statement) == SQLITE_OK && sqlite3_clear_bindings(statement) == SQLITE_OK;
            NSUInteger count = MIN(width, phrases.count - base);
            for (NSUInteger i = 0; ok && i < count; ++i) {
                ok = WDBindText(statement, (int)i + 1, phrases[base + i]);
            }
            int status = SQLITE_DONE;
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

- (BOOL)recordLookupForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!_state || !key.length || sqlite3_exec(_state, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) return NO;
    // Looking something up must not create a rating or advance the merge
    // clock for that rating. v1 cannot represent an unrated vocab row.
    BOOL ok = WDShelfWrite(_state, "UPDATE vocab SET lookup_count=MIN(lookup_count+1,?2) WHERE word_key=?1",
                           @[key, @(WDMaxEpoch)], NO);
    if (ok && !sqlite3_changes(_state)) {
        ok = WDShelfWrite(_state,
            "INSERT OR REPLACE INTO pending_lookups(word_key,lookup_count) "
            "VALUES(?1,MIN(COALESCE((SELECT lookup_count FROM pending_lookups WHERE word_key=?1),0)+1,?2))",
            @[key, @(WDMaxEpoch)], YES);
    }
    ok = ok && WDLearningRecordLookup(_state,key,WDNowMilliseconds()) && sqlite3_exec(_state, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) sqlite3_exec(_state, "ROLLBACK", NULL, NULL, NULL);
    return ok;
}

- (BOOL)saveRating:(NSString *)rating forWord:(NSString *)word contextSentence:(NSString *)contextSentence
         chapterID:(NSInteger)chapterID charOffset:(NSUInteger)charOffset
{
    NSString *key = WDWordKey(word);
    BOOL ok = charOffset <= WDMaxEpoch && [self validChapter:chapterID offset:charOffset] &&
        WDEditRating(_state, key, rating, _bookID, contextSentence, chapterID, charOffset, _title, @"rating");
    if (ok) [self indexPhrase:key rating:rating];
    return ok;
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

- (BOOL)recordReadingAtDate:(NSDate *)start durationSeconds:(NSUInteger)seconds characterCount:(NSUInteger)characters
{
    if (!_state || !start || !(start.timeIntervalSince1970 >= 0 && start.timeIntervalSince1970 < 253402300800.0) ||
        seconds > 86400 || characters > WDMaxEpoch || !(seconds || characters)) return NO;
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone localTimeZone];
    if (sqlite3_exec(_state, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) return NO;
    BOOL ok = YES;
    NSUInteger consumed = 0, assigned = 0;
    do {
        // Attribute each whole second to its midpoint. Remainders go to
        // the last day; total time and characters are conserved exactly.
        NSDate *point = [start dateByAddingTimeInterval:consumed + (seconds ? 0.5 : 0)];
        NSDate *midnight = nil;
        NSTimeInterval length = 0;
        NSString *key = WDLocalDay(calendar, point);
        if (!WDDateKey(key) || ![calendar rangeOfUnit:NSCalendarUnitDay startDate:&midnight
                                             interval:&length forDate:point]) { ok = NO; break; }
        NSTimeInterval until = [[midnight dateByAddingTimeInterval:length] timeIntervalSinceDate:point];
        if (!(until > 0 && until <= 172800)) { ok = NO; break; }
        NSUInteger end = MIN(seconds, consumed + (NSUInteger)ceil(until));
        NSUInteger chars = end == seconds ? characters :
            (characters / seconds) * end + (characters % seconds) * end / seconds;
        ok = WDShelfWrite(_state,
            "INSERT INTO reading_sessions(book_id,date_key,duration_sec,chars_read) VALUES(?1,?2,?3,?4)",
            @[_bookID, key, @(end - consumed), @(chars - assigned)], YES) &&
            sqlite3_last_insert_rowid(_state) <= WDMaxEpoch;
        consumed = end;
        assigned = chars;
    } while (ok && consumed < seconds);
    ok = ok && WDLearningRecordReading(_state,start,seconds,characters,calendar.timeZone) && sqlite3_exec(_state, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) sqlite3_exec(_state, "ROLLBACK", NULL, NULL, NULL);
    return ok;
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
