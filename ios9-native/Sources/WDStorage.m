#import "WDStorage.h"
#import <sqlite3.h>
#import <limits.h>
#import <string.h>

static const int WDContentID = 1464091476; // WDCT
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

static sqlite3 *WDOpenState(void)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *support = [[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *folder = [support URLByAppendingPathComponent:@"com.fuchenw.worddrizzle" isDirectory:YES];
    if (!folder || ![fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]) return NULL;
    NSString *path = [folder URLByAppendingPathComponent:@"user_state.sqlite" isDirectory:NO].path;
    const char *filename = path.fileSystemRepresentation;
    if (!filename) return NULL;

    BOOL existing = [fm fileExistsAtPath:path];
    sqlite3 *db = NULL;
    int flags = SQLITE_OPEN_READWRITE | (existing ? 0 : SQLITE_OPEN_CREATE);
    if (sqlite3_open_v2(filename, &db, flags, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return NULL;
    }
    if (!existing) {
        NSNumber *idNumber = WDScalar(db, "PRAGMA application_id");
        NSNumber *version = WDScalar(db, "PRAGMA user_version");
        NSNumber *objects = WDScalar(db, "SELECT count(*) FROM sqlite_master");
        if (!idNumber || idNumber.intValue != 0 || !version || version.intValue != 0 ||
            !objects || objects.intValue != 0 || sqlite3_exec(db, WDStateSchema, NULL, NULL, NULL) != SQLITE_OK) {
            sqlite3_close(db);
            return NULL;
        }
    }
    if (WDScalar(db, "PRAGMA application_id").intValue != WDStateID ||
        WDScalar(db, "PRAGMA user_version").intValue != 1 ||
        !WDTableShape(db, "PRAGMA table_info(vocab)", @[
            @"word_key:TEXT:1:1", @"rating:TEXT:1:0", @"context_sentence:TEXT:0:0", @"book_id:TEXT:0:0",
            @"chapter_index:INTEGER:0:0", @"char_offset:INTEGER:0:0", @"updated_at:INTEGER:1:0"]) ||
        !WDTableShape(db, "PRAGMA table_info(reading_progress)", @[
            @"book_id:TEXT:1:1", @"chapter_index:INTEGER:1:0", @"para_index:INTEGER:1:0",
            @"char_offset:INTEGER:1:0", @"updated_at:INTEGER:1:0"])) {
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

@interface WDStorage ()
- (BOOL)validChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
- (nullable NSNumber *)paragraphIndexForChapter:(NSInteger)chapterID offset:(NSUInteger)offset;
@end

@implementation WDStorage {
    sqlite3 *_content;
    sqlite3 *_state;
    NSArray<NSDictionary<NSString *, id> *> *_chapters;
}

- (instancetype)initWithError:(NSError **)error
{
    self = [super init];
    if (!self) return nil;
    if (error) *error = nil;
    NSString *path = [[NSBundle mainBundle] pathForResource:@"sample_content" ofType:@"sqlite"];
    if (path.length &&
        sqlite3_open_v2(path.fileSystemRepresentation, &_content, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK &&
        WDScalar(_content, "PRAGMA application_id").intValue == WDContentID &&
        WDScalar(_content, "PRAGMA user_version").intValue == 1 &&
        [WDMeta(_content, @"schema_version") isEqualToString:@"1"]) {
        NSString *bookID = WDMeta(_content, @"book_id");
        NSString *title = WDMeta(_content, @"title");
        _chapters = WDReadChapters(_content);
        if (WDBookID(bookID) && title.length && _chapters.count) {
            _bookID = [bookID copy];
            _title = [title copy];
            _state = WDOpenState(); // State failure never blocks reading bundled content.
            return self;
        }
    }
    if (error) {
        *error = [NSError errorWithDomain:@"com.fuchenw.worddrizzle.storage" code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"无法读取内置示例书。"
        }];
    }
    return nil;
}

- (void)dealloc
{
    if (_state) sqlite3_close(_state);
    if (_content) sqlite3_close(_content);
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

- (NSArray<NSDictionary<NSString *, id> *> *)definitionsForWord:(NSString *)word
{
    NSString *key = WDWordKey(word);
    if (!key.length) return @[];
    sqlite3_stmt *statement = NULL;
    NSArray *result = @[];
    if (sqlite3_prepare_v2(_content,
            "SELECT headword,lemma,freq_rank,brief_zh,detail_json FROM dictionary WHERE headword=?1",
            -1, &statement, NULL) == SQLITE_OK && WDBindText(statement, 1, key) &&
        sqlite3_step(statement) == SQLITE_ROW) {
        NSString *headword = WDText(statement, 0), *lemma = WDText(statement, 1);
        id rank = sqlite3_column_type(statement, 2) == SQLITE_NULL ? [NSNull null] : WDInteger(statement, 2);
        NSString *brief = WDText(statement, 3), *detail = WDText(statement, 4);
        if (headword.length && lemma.length && rank && brief && detail) {
            result = @[@{@"headword": headword, @"lemma": lemma, @"freq_rank": rank,
                         @"brief_zh": brief, @"detail_json": detail}];
        }
    }
    sqlite3_finalize(statement);
    return result;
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
