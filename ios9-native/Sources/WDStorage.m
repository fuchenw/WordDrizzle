#import "WDStorage.h"
#import <sqlite3.h>
#import <errno.h>
#import <math.h>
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

static BOOL WDStateShape(sqlite3 *db, BOOL hasLookup)
{
    NSArray *columns = @[@"word_key:TEXT:1:1", @"rating:TEXT:1:0", @"context_sentence:TEXT:0:0", @"book_id:TEXT:0:0",
                         @"chapter_index:INTEGER:0:0", @"char_offset:INTEGER:0:0", @"updated_at:INTEGER:1:0"];
    if (hasLookup) columns = [columns arrayByAddingObject:@"lookup_count:INTEGER:1:0"];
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
    if (extended && WDExtensionsReady(db) &&
        (!writable || WDTableShape(db, "PRAGMA table_info(pending_lookups)", pending))) return YES;
    // A read-only shelf lookup or the old support-directory source must not
    // mutate a database. The first writable open upgrades it under one lock.
    if (!writable) return WDStateShape(db, NO);
    if (sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) return NO;
    // Recheck under the lock: another connection may already have upgraded.
    BOOL ok = (WDStateShape(db, YES) || (WDStateShape(db, NO) &&
               sqlite3_exec(db, WDLookupMigration, NULL, NULL, NULL) == SQLITE_OK)) &&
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
    if (db && !WDPrepareState(db, writable)) {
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

static NSDictionary *WDCatalogEntry(NSURL *books, NSURL *bookURL, sqlite3_stmt *statement)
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
    if (statement && WDBindText(statement, 1, bookID) && sqlite3_step(statement) == SQLITE_ROW) {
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
    if (statement) sqlite3_reset(statement);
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
// The first field is the primary key. Keep the original v1 projection for sync.
static NSArray *WDStateTables(BOOL v2)
{
    return v2 ? @[@"vocab", @"reading_progress", @"folders", @"book_meta", @"vocab_events",
                  @"reading_sessions", @"bookmarks"] : @[@"vocab", @"reading_progress"];
}

static NSArray *WDStateFields(NSString *table, BOOL v2)
{
    if ([table isEqual:@"vocab"]) {
        NSArray *fields = @[@"word_key", @"rating", @"context_sentence", @"book_id", @"chapter_index",
                            @"char_offset", @"updated_at"];
        return v2 ? [fields arrayByAddingObject:@"lookup_count"] : fields;
    }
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
            (fields.count == 8 && !WDStateNumber(row[@"lookup_count"])) ||
            (row[@"context_sentence"] != absent && ![row[@"context_sentence"] isKindOfClass:[NSString class]])) return NO;
        if (book == absent) return row[@"chapter_index"] == absent &&
            row[@"char_offset"] == absent && WDStateNumber(row[@"updated_at"]);
    } else if (!WDStateNumber(row[@"para_index"])) return NO;
    return hasBook && WDStateNumber(row[@"chapter_index"]) && WDStateNumber(row[@"char_offset"]) &&
        WDStateNumber(row[@"updated_at"]);
}

static NSArray *WDStateRows(sqlite3 *db, NSString *table, NSArray *fields)
{
    NSString *query = [NSString stringWithFormat:@"SELECT %@ FROM %@ ORDER BY %@ COLLATE BINARY",
                       [fields componentsJoinedByString:@","], table, fields.firstObject];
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

static NSDictionary *WDReadState(sqlite3 *db, BOOL v2)
{
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    for (NSString *table in WDStateTables(v2)) {
        NSArray *rows = WDStateRows(db, table, WDStateFields(table, v2));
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

// Folder and metadata clocks are also the v2 merge keys. Update them in
// the same write transaction as each edit, even when the device clock lags.
static BOOL WDShelfEdit(BOOL (^edit)(sqlite3 *db), NSError **error)
{
    if (error) *error = nil;
    sqlite3 *db = WDOpenState(WDLibrary(), YES);
    BOOL ok = db && sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) == SQLITE_OK;
    if (ok) {
        ok = edit(db) && sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
        if (!ok) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    }
    sqlite3_close(db);
    if (!ok) WDStateError(error, 7, @"书架更新失败，请检查名称是否重复或刷新后重试。");
    return ok;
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

// Both local edit paths share one transaction. Read the old rating under the
// same write lock; sync/import and lookup-only changes never enter this path.
// A review has no new anchor, so retain its sentence even for an offline book.
static BOOL WDEditRating(sqlite3 *db, NSString *key, NSString *rating, NSString *book,
                         NSString *sentence, NSInteger chapter, NSUInteger offset)
{
    if (!db || !key.length || !WDRating(rating) || ![WDWordKey(key) isEqual:key] ||
        sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) return NO;
    sqlite3_stmt *stmt = NULL;
    int status = sqlite3_prepare_v2(db, "SELECT rating,book_id,updated_at FROM vocab WHERE word_key=?1",
                                    -1, &stmt, NULL);
    if (status == SQLITE_OK && WDBindText(stmt, 1, key)) status = sqlite3_step(stmt);
    NSString *old = nil, *source = book;
    sqlite3_int64 stamp = WDNowMilliseconds();
    BOOL ok = status == SQLITE_DONE && book;
    if (status == SQLITE_ROW) {
        old = WDText(stmt, 0);
        if (!book && sqlite3_column_type(stmt, 1) != SQLITE_NULL) source = WDText(stmt, 1);
        NSNumber *updated = WDInteger(stmt, 2);
        ok = WDRating(old) && updated && updated.longLongValue <= WDMaxEpoch &&
             (book || sqlite3_column_type(stmt, 1) == SQLITE_NULL || WDBookID(source));
        if (ok) stamp = MAX(stamp, updated.longLongValue + 1);
    }
    sqlite3_finalize(stmt);
    BOOL change = ![old isEqual:rating];
    if (ok && (book || change)) {
        ok = stamp <= WDMaxEpoch;
        if (ok && book) {
            ok = WDShelfWrite(db,
                "INSERT OR REPLACE INTO vocab (word_key,rating,context_sentence,book_id,chapter_index,char_offset,updated_at,lookup_count)"
                "VALUES (?1,?2,?3,?4,?5,?6,?7,MAX(COALESCE((SELECT lookup_count FROM vocab WHERE word_key=?1),0),"
                "COALESCE((SELECT lookup_count FROM pending_lookups WHERE word_key=?1),0)))",
                @[key, rating, sentence ?: NSNull.null, book, @(chapter), @(offset), @(stamp)], YES) &&
                WDShelfWrite(db, "DELETE FROM pending_lookups WHERE word_key=?1", @[key], NO);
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
        if (WDNonempty(name) && [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location == NSNotFound)
            return name;
    }
    WDStateError(error, 8, @"请输入有效的文件夹名称。");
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
static BOOL WDRankForSample(sqlite3_stmt *external, sqlite3_stmt *local, NSString *word, NSUInteger *rank)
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
            return YES;
        }
    }
    return YES;
}

static NSUInteger WDCurrentLevel(void)
{
    NSInteger level = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.reader.userLevel"];
    return (level == 2000 || level == 5000 || level == 9000 || level == 15000) ? level : 0;
}

@interface WDStorage ()
// A setter on another thread may invalidate the choice, but must not close
// a reader's handles. Rebuild the route lazily on the reader's own thread.
@property (atomic) BOOL briefResolved;
- (BOOL)validChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
- (nullable NSNumber *)paragraphIndexForChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
@end

@implementation WDStorage {
    sqlite3 *_content;
    sqlite3 *_state;
    NSArray *_dictionaryFiles;
    sqlite3 *_briefDB;
    sqlite3_stmt *_sharedBrief, *_bookBrief;
    NSArray<NSDictionary<NSString *, id> *> *_chapters;
}

+ (NSDictionary *)estimateBookID:(NSString *)bookID bookURL:(NSURL *)bookURL
                       cancelled:(BOOL (^)(void))cancelled error:(NSError **)error
{
    if (error) *error = nil;
    if (!WDBookID(bookID) || cancelled()) return nil;
    NSUInteger level = WDCurrentLevel();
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

    NSArray *files = level ? WDDictionaryFiles() : @[];
    NSString *choice = [self briefDictionaryIDForCatalog:files];
    sqlite3 *external = choice ? WDOpenDictionary(WDDictionaryForID(files, choice)[@"url"]) : NULL;
    if (external) sqlite3_progress_handler(external, 2000, WDStopEstimate, (__bridge void *)stop);
    sqlite3 *state = stop() ? NULL : WDOpenState(folder, YES);
    sqlite3_stmt *rated = NULL, *local = NULL, *shared = NULL;
    const char *lookup = "SELECT freq_rank FROM dictionary WHERE headword=?1";
    BOOL ok = state && (!choice || external) &&
        sqlite3_prepare_v2(book, lookup, -1, &local, NULL) == SQLITE_OK &&
        (!external || sqlite3_prepare_v2(external, lookup, -1, &shared, NULL) == SQLITE_OK) &&
        sqlite3_prepare_v2(state, "SELECT rating FROM vocab WHERE word_key=?1", -1, &rated, NULL) == SQLITE_OK &&
        sqlite3_exec(state, "BEGIN", NULL, NULL, NULL) == SQLITE_OK;
    NSUInteger total = 0, unfamiliar = 0;
    for (NSString *key in counts) {
        @autoreleasepool {
            if (!ok || stop() || sqlite3_reset(rated) != SQLITE_OK || !WDBindText(rated, 1, key)) { ok = NO; break; }
            int result = sqlite3_step(rated);
            NSString *rating = result == SQLITE_ROW ? WDText(rated, 0) : nil;
            if (result != SQLITE_DONE && !WDRating(rating)) { ok = NO; break; }
            NSUInteger rank = 0, occurrences = [counts[key] unsignedIntegerValue];
            if (!rating && level && !WDRankForSample(shared, local, key, &rank)) { ok = NO; break; }
            // 1–4 need review, 5/w/i are mastered or exempt. Unrated and
            // unranked are potential unknowns, not evidence of comprehension.
            BOOL candidate = rating ? (rating.integerValue >= 1 && rating.integerValue <= 4) : (!rank || rank > level);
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
             @"vocabRate": @((double)unfamiliar / total)};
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
    ok = ok && [WDScalar(db,
        "SELECT EXISTS(SELECT 1 FROM dictionary WHERE typeof(headword)='text' AND "
        "length(CAST(headword AS BLOB)) BETWEEN 1 AND 4096 AND typeof(lemma)='text' AND "
        "length(CAST(lemma AS BLOB)) BETWEEN 1 AND 4096 AND typeof(brief_zh)='text' AND "
        "length(CAST(brief_zh AS BLOB)) BETWEEN 1 AND 512 AND typeof(detail_text)='text' AND "
        "length(CAST(detail_text AS BLOB)) BETWEEN 1 AND 8388608 AND "
        "(freq_rank IS NULL OR (typeof(freq_rank)='integer' AND freq_rank>0)))") boolValue];
    sqlite3_close(db);
    return ok;
}

+ (nullable NSDictionary *)snapshotV2:(BOOL)v2 error:(NSError **)error
{
    if (error) *error = nil;
    NSURL *folder = WDLibrary();
    sqlite3 *db = WDOpenState(folder, v2);
    // No reader has opened yet on a fresh installation. Only the existing
    // checked creation/migration path may initialize a missing learning DB.
    if (!v2 && !db && WDKind([folder URLByAppendingPathComponent:@"user_state.sqlite"]) == WDMissing)
        db = WDOpenState(folder, YES);
    NSDictionary *state = nil;
    if (db && sqlite3_exec(db, "BEGIN", NULL, NULL, NULL) == SQLITE_OK) {
        state = WDReadState(db, v2);
        if (!state || sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK) {
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            state = nil;
        }
    }
    sqlite3_close(db);
    if (!state) WDStateError(error, 3, @"学习记录暂不可读，无法生成完整快照。");
    return state;
}

+ (nullable NSDictionary *)stateSnapshotWithError:(NSError **)error
{
    return [self snapshotV2:NO error:error];
}

+ (nullable NSDictionary *)stateSnapshotV2WithError:(NSError **)error
{
    return [self snapshotV2:YES error:error];
}

+ (NSArray<NSDictionary *> *)vocabularyWithError:(NSError **)error
{
    if (error) *error = nil;
    sqlite3 *db = WDOpenState(WDLibrary(), YES);
    NSArray *rows = db ? WDStateRows(db, @"vocab", WDStateFields(@"vocab", YES)) : nil;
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
        BOOL v2 = baseline[@"folders"] != nil;
        NSDictionary *current = WDReadState(db, v2);
        if (![current isEqualToDictionary:baseline]) {
            WDStateError(error, 4, @"学习记录已变化或无法读取，请重新导入。");
        } else {
            ok = YES;
            for (NSString *table in WDStateTables(v2)) {
                ok = WDApplyRows(db, table, WDStateFields(table, v2), current[table], merged[table]);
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
    BOOL ok = WDEditRating(db, key, rating, nil, nil, 0, 0);
    sqlite3_close(db);
    if (!ok) WDStateError(error, 6, @"未能更新评级，请刷新生词本后重试。");
    return ok;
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
    NSArray *folders = db ? WDStateRows(db, @"folders", WDStateFields(@"folders", YES)) : nil;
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

+ (BOOL)createFolderNamed:(NSString *)name error:(NSError **)error
{
    NSString *title = WDFolderName(name, error);
    if (!title) return NO;
    return WDShelfEdit(^BOOL(sqlite3 *db) {
        return WDShelfWrite(db,
            "INSERT INTO folders(folder_id,name,sort_order,created_at) "
            "SELECT ?1,?2,last_order+1,?3 FROM (SELECT COALESCE(MAX(sort_order),-1) AS last_order FROM folders) "
            "WHERE last_order < ?4 AND NOT EXISTS "
            "(SELECT 1 FROM folders WHERE name=?2 COLLATE NOCASE)",
            @[[NSUUID UUID].UUIDString, title, @(WDNowMilliseconds()), @(WDMaxEpoch)], YES);
    }, error);
}

+ (BOOL)renameFolderID:(NSString *)folderID name:(NSString *)name error:(NSError **)error
{
    if (!WDNonempty(folderID)) {
        WDStateError(error, 10, @"文件夹已失效，请刷新书架。");
        return NO;
    }
    NSString *title = WDFolderName(name, error);
    if (!title) return NO;
    return WDShelfEdit(^BOOL(sqlite3 *db) {
        return WDShelfWrite(db,
            "UPDATE folders SET name=?2,created_at=MAX(created_at+1,?3) "
            "WHERE folder_id=?1 AND created_at BETWEEN 0 AND ?4 AND NOT EXISTS "
            "(SELECT 1 FROM folders WHERE folder_id<>?1 AND name=?2 COLLATE NOCASE)",
            @[folderID, title, @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], YES);
    }, error);
}

+ (BOOL)deleteFolderID:(NSString *)folderID error:(NSError **)error
{
    if (!WDNonempty(folderID)) {
        WDStateError(error, 10, @"文件夹已失效，请刷新书架。");
        return NO;
    }
    return WDShelfEdit(^BOOL(sqlite3 *db) {
        // Include offline books. If even one member could not advance its
        // sync clock, the guarded delete fails and all changes roll back.
        return WDShelfWrite(db,
            "UPDATE book_meta SET folder_id=NULL,last_opened_at=MAX(last_opened_at+1,?2) "
            "WHERE folder_id=?1 AND last_opened_at BETWEEN 0 AND ?3",
            @[folderID, @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], NO) &&
            WDShelfWrite(db, "DELETE FROM folders WHERE folder_id=?1 AND NOT EXISTS "
                         "(SELECT 1 FROM book_meta WHERE folder_id=?1)", @[folderID], YES);
    }, error);
}

+ (BOOL)moveBookID:(NSString *)bookID bookURL:(nullable NSURL *)bookURL
        toFolderID:(nullable NSString *)folderID error:(NSError **)error
{
    if ((folderID && !WDNonempty(folderID)) || ![bookID isKindOfClass:[NSString class]] ||
        !WDBookID(bookID) || (bookURL && ![bookURL isKindOfClass:[NSURL class]])) {
        WDStateError(error, 11, @"书籍或文件夹已失效，请刷新书架。");
        return NO;
    }
    // The catalog row may predate a replacement or removal of the file.
    sqlite3 *content = WDOpenBook(bookURL ? WDFolder(WDLibrary(), @"books") : nil, bookURL);
    BOOL matches = content && [WDMeta(content, @"book_id") isEqualToString:bookID];
    sqlite3_close(content);
    if (!matches) {
        WDStateError(error, 11, @"书籍已变更，请刷新书架。");
        return NO;
    }
    return WDShelfEdit(^BOOL(sqlite3 *db) {
        // No UPSERT on iOS 9. Preserve an existing cover flag and vocab rate.
        return WDShelfWrite(db, "INSERT INTO book_meta(book_id) SELECT ?1 WHERE NOT EXISTS "
                            "(SELECT 1 FROM book_meta WHERE book_id=?1)", @[bookID], NO) &&
            WDShelfWrite(db,
                "UPDATE book_meta SET folder_id=?2,last_opened_at=MAX(last_opened_at+1,?3) "
                "WHERE book_id=?1 AND last_opened_at BETWEEN 0 AND ?4 AND "
                "(?2 IS NULL OR EXISTS(SELECT 1 FROM folders WHERE folder_id=?2))",
                @[bookID, folderID ?: [NSNull null], @(WDNowMilliseconds()), @(WDMaxEpoch - 1)], YES);
    }, error);
}

+ (NSArray<NSDictionary<NSString *, id> *> *)bookCatalogWithError:(NSError **)error
{
    if (error) *error = nil;
    NSURL *folder = WDLibrary(), *books = WDFolder(folder, @"books");
    NSError *failure = nil;
    NSArray *files = books ? [[NSFileManager defaultManager] contentsOfDirectoryAtURL:books
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:&failure] : nil;
    sqlite3 *state = WDOpenState(folder, NO);
    sqlite3_stmt *query = WDShelfQuery(state);
    NSMutableDictionary *byID = [NSMutableDictionary dictionary];
    for (NSURL *file in files) {
        @autoreleasepool {
            NSDictionary *item = WDCatalogEntry(books, file, query);
            if (item) {
                NSString *key = item[@"bookID"];
                NSURL *old = byID[key][@"bookURL"];
                if (!old || [file.lastPathComponent compare:old.lastPathComponent] == NSOrderedAscending)
                    byID[key] = item;
            }
        }
    }
    NSDictionary *sample = WDCatalogEntry(nil, nil, query);
    sqlite3_finalize(query);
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
        _bookURL = [bookURL copy];
        _bookID = [WDMeta(_content, @"book_id") copy];
        _title = [WDMeta(_content, @"title") copy];
        _chapters = WDReadChapters(_content);
        if (WDBookID(_bookID) && _title.length && _chapters.count) {
            _state = WDOpenState(folder, YES); // State failure must not block reading.
            [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(briefChanged:)
                name:WDBriefChoice object:nil];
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
    [[NSNotificationCenter defaultCenter] removeObserver:self name:WDBriefChoice object:nil];
    sqlite3_finalize(_sharedBrief);
    sqlite3_finalize(_bookBrief);
    sqlite3_close(_briefDB);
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

+ (void)setBriefDictionaryID:(NSString *)dictionaryID
{
    [[NSUserDefaults standardUserDefaults] setObject:dictionaryID forKey:WDBriefChoice];
    [[NSNotificationCenter defaultCenter] postNotificationName:WDBriefChoice object:nil];
}

- (void)briefChanged:(NSNotification *)notification
{
    self.briefResolved = NO;
}

+ (void)setDetailDictionaryIDs:(NSArray<NSString *> *)dictionaryIDs
{
    [[NSUserDefaults standardUserDefaults] setObject:dictionaryIDs forKey:WDDetailChoices];
}

- (NSArray<NSDictionary<NSString *, id> *> *)definitionsForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!key.length) return @[];
    if (!_dictionaryFiles) _dictionaryFiles = WDDictionaryFiles();
    NSArray *words = WDHeadwords(key);
    NSMutableArray *results = [NSMutableArray array];
    // Open at most one extra handle at a time, only for explicitly requested
    // details. No multi-dictionary fan-out on the scrolling path.
    for (NSString *dictionaryID in [WDStorage detailDictionaryIDsForCatalog:_dictionaryFiles]) {
        NSDictionary *file = WDDictionaryForID(_dictionaryFiles, dictionaryID);
        sqlite3 *db = WDOpenDictionary(file[@"url"]);
        if (!db) continue;
        NSMutableDictionary *entry = [WDLookup(db, YES, NULL, words) mutableCopy];
        sqlite3_close(db);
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

- (nullable NSDictionary<NSString *, id> *)summaryForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!key.length) return nil;
    if (!_dictionaryFiles) _dictionaryFiles = WDDictionaryFiles();
    if (!self.briefResolved) {
        self.briefResolved = YES;
        NSString *selected = [WDStorage briefDictionaryIDForCatalog:_dictionaryFiles];
        sqlite3_finalize(_sharedBrief);
        _sharedBrief = NULL;
        sqlite3_close(_briefDB);
        _briefDB = selected ? WDOpenDictionary(WDDictionaryForID(_dictionaryFiles, selected)[@"url"]) : NULL;
    }
    NSArray *words = WDHeadwords(key);
    return WDLookup(_briefDB, YES, &_sharedBrief, words) ?: WDLookup(_content, NO, &_bookBrief, words);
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

- (NSDictionary<NSString *, NSString *> *)ratingsForPhraseKeys:(NSArray<NSString *> *)keys includeHiddenRatings:(BOOL)includeHiddenRatings
{
    if (!_state || !keys.count) return @{};
    // Reuse one bounded primary-key query. Clear bindings so an incomplete last
    // batch cannot inherit earlier keys. No context or full vocabulary scan.
    NSUInteger width = MIN(keys.count, 128u);
    NSMutableString *sql = [NSMutableString stringWithString:@"SELECT word_key,rating FROM vocab WHERE word_key IN (?"];
    for (NSUInteger i = 1; i < width; ++i) [sql appendString:@",?"];
    [sql appendString:includeHiddenRatings ? @") AND rating IN ('1','2','3','4','5','w','i')"
                                           : @") AND rating IN ('1','2','3','4','5')"];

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
    ok = ok && sqlite3_exec(_state, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
    if (!ok) sqlite3_exec(_state, "ROLLBACK", NULL, NULL, NULL);
    return ok;
}

- (BOOL)saveRating:(NSString *)rating forWord:(NSString *)word contextSentence:(NSString *)contextSentence
         chapterID:(NSInteger)chapterID charOffset:(NSUInteger)charOffset
{
    return charOffset <= WDMaxEpoch && [self validChapter:chapterID offset:charOffset] &&
        WDEditRating(_state, WDWordKey(word), rating, _bookID, contextSentence, chapterID, charOffset);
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
    ok = ok && sqlite3_exec(_state, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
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
