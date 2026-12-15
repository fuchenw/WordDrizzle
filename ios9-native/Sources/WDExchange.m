#import "WDExchange.h"
#import "WDStorage.h"
#import <errno.h>
#import <fcntl.h>
#import <math.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

// JSON is fully validated before any merge. Bound the buffer on older devices;
// never truncate a snapshot or generate a backup we cannot read back.
static const NSUInteger WDExchangeLimit = 32 * 1024 * 1024;

static id WDFail(NSError **error, NSString *message)
{
    if (error) *error = [NSError errorWithDomain:@"WordDrizzle.Exchange" code:1
                                      userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}

static NSDateFormatter *WDUTCFormatter(void)
{
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.lenient = NO;
    formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'";
    return formatter;
}

static BOOL WDTimestamp(NSString *value)
{
    if (![value isKindOfClass:[NSString class]] || (value.length != 20 && value.length != 24) ||
        ![value hasSuffix:@"Z"]) return NO;
    NSString *canonical = value.length == 20 ?
        [[value substringToIndex:19] stringByAppendingString:@".000Z"] : value;
    // ISO v1 uses a proleptic Gregorian calendar, even before the 1582 cutover.
    NSString *year = [canonical substringToIndex:4];
    if ([year rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
        @"0123456789"] invertedSet]].location != NSNotFound) return NO;
    if (year.integerValue < 1600)
        canonical = [NSString stringWithFormat:@"%ld%@", (long)(2000 + year.integerValue % 400),
                     [canonical substringFromIndex:4]];
    NSDateFormatter *formatter = WDUTCFormatter();
    NSDate *date = [formatter dateFromString:canonical];
    return date && [[formatter stringFromDate:date] isEqualToString:canonical];
}

static BOOL WDUnsignedInteger(NSNumber *number)
{
    // Reject JSON booleans without excluding numeric 0 and 1.
    if (![number isKindOfClass:[NSNumber class]] ||
        [number isMemberOfClass:[[NSNumber numberWithBool:YES] class]]) return NO;
    double n = number.doubleValue;
    return isfinite(n) && n >= 0 && n <= 9007199254740991.0 && trunc(n) == n &&
        [number isEqualToNumber:@((long long)n)];
}

static BOOL WDValidText(NSString *value)
{
    if (![value isKindOfClass:[NSString class]]) return NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (!c || (c >= 0xDC00 && c <= 0xDFFF)) return NO;
        if (c >= 0xD800 && c <= 0xDBFF) {
            if (++i == value.length) return NO;
            unichar next = [value characterAtIndex:i];
            if (next < 0xDC00 || next > 0xDFFF) return NO;
        }
    }
    return YES;
}

static NSString *WDNormalizedWord(NSString *word)
{
    NSCharacterSet *trim = [NSCharacterSet characterSetWithCharactersInString:
        @"\t\n\v\f\r \u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"];
    return [[[[word precomposedStringWithCanonicalMapping] stringByTrimmingCharactersInSet:trim]
                      lowercaseString] precomposedStringWithCanonicalMapping];
}

static BOOL WDCanonicalWord(NSString *word)
{
    return WDValidText(word) && word.length &&
        [word compare:WDNormalizedWord(word) options:NSLiteralSearch] == NSOrderedSame;
}

static BOOL WDSHA256(NSString *value)
{
    return [value isKindOfClass:[NSString class]] && value.length == 64 &&
        [value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdef"] invertedSet]].location == NSNotFound;
}

// Equal field count and mandatory access to every named field reject missing,
// renamed and extra fields. NSNull is accepted only in explicitly nullable slots.
static BOOL WDValidRow(NSDictionary *row, BOOL vocab)
{
    if (![row isKindOfClass:[NSDictionary class]] || row.count != (vocab ? 7 : 5) ||
        !WDUnsignedInteger(row[@"updated_at"])) return NO;
    if (vocab) {
        id context = row[@"context_sentence"];
        if (!WDCanonicalWord(row[@"word_key"]) || ![row[@"rating"] isKindOfClass:[NSString class]] ||
            ![@[@"1", @"2", @"3", @"4", @"5", @"w", @"i"] containsObject:row[@"rating"]] ||
            (context != [NSNull null] && !WDValidText(context))) return NO;
        if (row[@"book_id"] == [NSNull null])
            return row[@"chapter_index"] == [NSNull null] && row[@"char_offset"] == [NSNull null];
    } else if (!WDUnsignedInteger(row[@"para_index"])) return NO;
    return WDSHA256(row[@"book_id"]) && WDUnsignedInteger(row[@"chapter_index"]) &&
        WDUnsignedInteger(row[@"char_offset"]);
}

static NSArray *WDSortedRows(NSArray *rows, NSString *key)
{
    // JS ordinal ordering compares UTF-16 code units, not locale or Unicode scalars.
    return [rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSString *x = a[key], *y = b[key];
        NSUInteger end = MIN(x.length, y.length);
        for (NSUInteger i = 0; i < end; i++) {
            unichar left = [x characterAtIndex:i], right = [y characterAtIndex:i];
            if (left != right) return left < right ? NSOrderedAscending : NSOrderedDescending;
        }
        if (x.length == y.length) return NSOrderedSame;
        return x.length < y.length ? NSOrderedAscending : NSOrderedDescending;
    }];
}

static NSDictionary *WDValidate(NSDictionary *input)
{
    if (![input isKindOfClass:[NSDictionary class]] || input.count != 5 ||
        !WDUnsignedInteger(input[@"format_version"]) || [input[@"format_version"] integerValue] != 1 ||
        !WDTimestamp(input[@"exported_at"]) || ![input[@"source_platform"] isKindOfClass:[NSString class]] ||
        ![@[@"web", @"ios9-native", @"ios9-html"] containsObject:input[@"source_platform"]]) return nil;
    NSMutableDictionary *output = [input mutableCopy];
    for (NSString *table in @[@"vocab", @"reading_progress"]) {
        BOOL vocab = [table isEqualToString:@"vocab"];
        NSString *key = vocab ? @"word_key" : @"book_id";
        NSArray *rows = input[table];
        if (![rows isKindOfClass:[NSArray class]]) return nil;
        NSMutableSet *seen = [NSMutableSet set];
        for (NSDictionary *row in rows) {
            if (!WDValidRow(row, vocab) || [seen containsObject:row[key]]) return nil;
            [seen addObject:row[key]];
        }
        output[table] = WDSortedRows(rows, key);
    }
    return [output copy];
}

static int WDHexUnit(const unsigned char *bytes)
{
    int value = 0;
    for (int i = 0; i < 4; i++) {
        int c = bytes[i];
        if (c >= '0' && c <= '9') value = value * 16 + c - '0';
        else if (c >= 'a' && c <= 'f') value = value * 16 + c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') value = value * 16 + c - 'A' + 10;
        else return -1;
    }
    return value;
}

// Foundation can silently discard repeated object keys. Once all row shapes
// are proven, every unquoted colon must correspond to one validated field,
// including escaped duplicate keys such as "rati\u006eg" and "rating".
static NSUInteger WDJSONFields(const unsigned char *bytes, NSUInteger length)
{
    BOOL quoted = NO;
    NSUInteger fields = 0, depth = 0;
    unsigned char last = 0;
    for (NSUInteger i = 0; i < length; i++) {
        unsigned char c = bytes[i];
        if (quoted && c == '\\') {
            if (++i == length) return 0;
            if (bytes[i] != 'u') continue;
            if (length - i < 5) return 0;
            int unit = WDHexUnit(bytes + i + 1);
            i += 4;
            if (unit <= 0 || (unit >= 0xDC00 && unit <= 0xDFFF)) return 0;
            if (unit >= 0xD800 && unit <= 0xDBFF) {
                if (length - i < 7 || bytes[i + 1] != '\\' || bytes[i + 2] != 'u') return 0;
                int low = WDHexUnit(bytes + i + 3);
                if (low < 0xDC00 || low > 0xDFFF) return 0;
                i += 6;
            }
            continue;
        }
        if (c == '"') quoted = !quoted;
        if (quoted) continue;
        if (!c) return 0; // No UTF-16/32 auto-detection.
        // Only envelope -> array -> row object is legal in portable v1.
        if (c == '{' || c == '[') { if (++depth > 3) return 0; }
        if (c == '}' || c == ']') { if (!depth) return 0; --depth; }
        if (c == ':') fields++;
        if ((c == '}' || c == ']') && last == ',') return 0;
        if (c != ' ' && c != '\n' && c != '\r' && c != '\t') last = c;
    }
    return quoted || depth || last != '}' ? 0 : fields;
}

static NSDictionary *WDParse(NSData *data)
{
    if (!data.length || data.length > WDExchangeLimit) return nil;
    NSUInteger fields = WDJSONFields(data.bytes, data.length);
    if (!fields) return nil;
    NSDictionary *document = WDValidate([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]);
    return document && fields == 5 + 7 * [document[@"vocab"] count] + 5 * [document[@"reading_progress"] count]
        ? document : nil;
}

static NSDictionary *WDDocument(NSDictionary *raw)
{
    if (!raw[@"vocab"] || !raw[@"reading_progress"] || raw.count != 2) return nil;
    return WDValidate(@{@"format_version": @1, @"source_platform": @"ios9-native",
                        @"exported_at": [WDUTCFormatter() stringFromDate:[NSDate date]],
                        @"vocab": raw[@"vocab"], @"reading_progress": raw[@"reading_progress"]});
}

// Only the Web exporter's flat "words:" map, not general YAML. No tags,
// aliases, nesting, executable expressions or accidental partial imports.
static BOOL WDWordbookSpace(unsigned char c)
{
    return c == ' ' || c == '\t';
}

static BOOL WDWordbookReserved(unsigned char c)
{
    switch (c) {
        case '!': case '*': case '&': case '[': case ']': case '{': case '}':
        case '|': case '>': case '"': case '%': return YES;
        default: return NO;
    }
}

static BOOL WDWordbookGrade(unsigned char c)
{
    return (c >= '1' && c <= '5') || c == 'w' || c == 'i' || c == 'W' || c == 'I';
}

// A fixed-depth scanner: comments and blank lines are ignored. Keys are raw
// Web terms, including spaces and apostrophes; the status may be quoted.
static int WDWordbookLine(const unsigned char *line, size_t end, size_t *indent,
                          size_t *begin, size_t *length, char *grade)
{
    if (end > 4096) return -1;
    size_t colon = end, comment = end;
    // Scan the bounded line once. Reject NUL even beyond an inline comment.
    for (size_t i = 0; i < end; i++) {
        unsigned char c = line[i];
        if (!c) return -1;
        if (c == '#' && comment == end) comment = i;
        if (c == ':' && colon == end && i < comment) colon = i;
    }
    size_t start = 0;
    while (start < end && WDWordbookSpace(line[start])) start++;
    if (start == end || line[start] == '#') return 0;
    end = comment;
    while (end > start && WDWordbookSpace(line[end - 1])) end--;
    if (!start) {
        if (*indent || end != 6 || memcmp(line, "words:", 6)) return -1;
        *indent = SIZE_MAX; // Header seen; first term sets the indentation.
        return 0;
    }
    if (!*indent || (*indent != SIZE_MAX && start != *indent)) return -1;
    *indent = start;
    if (colon >= end || WDWordbookReserved(line[start])) return -1;
    size_t stop = colon, at = stop + 1;
    while (stop > start && WDWordbookSpace(line[stop - 1])) stop--;
    if (stop == start || (stop - start == 2 && !memcmp(line + start, "<<", 2))) return -1;
    while (at < end && WDWordbookSpace(line[at])) at++;
    if (end - at == 3 && (line[at] == '"' || line[at] == '\'') && line[at] == line[end - 1]) {
        at++;
        end--;
    }
    if (end - at != 1 || !WDWordbookGrade(line[at])) return -1;
    *begin = start;
    *length = stop - start;
    *grade = (char)line[at];
    return 1;
}

static NSDictionary *WDParseWordbook(NSData *data)
{
    if (!data.length || data.length > WDExchangeLimit) return nil;
    @autoreleasepool {
        if (![[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]) return nil;
    }
    const unsigned char *bytes = data.bytes;
    size_t start = data.length >= 3 && !memcmp(bytes, "\xEF\xBB\xBF", 3) ? 3 : 0;
    size_t indent = 0;
    NSMutableArray *rows = [NSMutableArray array];
    while (start < data.length) {
        @autoreleasepool {
            size_t end = start;
            while (end < data.length && bytes[end] != '\r' && bytes[end] != '\n') {
                if (end - start >= 4096) return nil;
                end++;
            }
            size_t begin = 0, length = 0;
            char grade = 0;
            int kind = WDWordbookLine(bytes + start, end - start, &indent, &begin, &length, &grade);
            if (kind < 0) return nil;
            if (kind > 0) {
                if (rows.count >= 100000) return nil;
                NSString *key = [[NSString alloc] initWithBytes:bytes + start + begin length:length
                                                      encoding:NSUTF8StringEncoding];
                if (!key.length) return nil;
                // YAML has no clocks or anchors. Time zero lets new entries in,
                // never replacing a local rating, sentence or UTF-16 location.
                [rows addObject:@{@"word_key": WDNormalizedWord(key),
                    @"rating": [[NSString stringWithFormat:@"%c", grade] lowercaseString],
                    @"context_sentence": [NSNull null], @"book_id": [NSNull null],
                    @"chapter_index": [NSNull null], @"char_offset": [NSNull null], @"updated_at": @0}];
            }
            start = end + 1;
            while (start < data.length && (bytes[start] == '\r' || bytes[start] == '\n')) start++;
        }
    }
    // Reuse v1 validation for duplicate normalized keys and malformed text.
    return rows.count ? WDDocument(@{@"vocab": rows, @"reading_progress": @[]}) : nil;
}

static NSDictionary *WDPlan(NSDictionary *local, NSDictionary *incoming)
{
    NSMutableDictionary *merged = [local mutableCopy];
    NSMutableArray *conflicts = [NSMutableArray array];
    for (NSString *table in @[@"vocab", @"reading_progress"]) {
        NSString *column = [table isEqualToString:@"vocab"] ? @"word_key" : @"book_id";
        NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
        for (NSDictionary *row in local[table]) byKey[row[column]] = row;
        for (NSDictionary *row in incoming[table]) {
            NSString *key = row[column];
            NSDictionary *old = byKey[key];
            if (!old) { byKey[key] = row; continue; }
            if ([old isEqualToDictionary:row]) continue;
            long long a = [old[@"updated_at"] longLongValue], b = [row[@"updated_at"] longLongValue];
            if (b > a) byKey[key] = row;
            [conflicts addObject:@{@"table": table, @"key": key, @"local": old, @"incoming": row,
                @"reason": b > a ? @"newer-incoming" : b == a ? @"same-timestamp" : @"newer-local",
                @"winner": b > a ? @"incoming" : @"local"}];
        }
        merged[table] = WDSortedRows(byKey.allValues, column);
    }
    return @{@"merged": [merged copy], @"backup": local, @"conflicts": [conflicts copy]};
}

// Each component is fixed by the app. Never follow an imported alias, symlink,
// hard link, pipe or device into a user's books, database or another directory.
static BOOL WDPlainDirectory(NSString *path, BOOL create)
{
    const char *name = path.fileSystemRepresentation;
    struct stat st;
    if (!name) return NO;
    if (lstat(name, &st) != 0) {
        if (!create || errno != ENOENT || (mkdir(name, 0700) != 0 && errno != EEXIST) ||
            lstat(name, &st) != 0) return NO;
    }
    return S_ISDIR(st.st_mode);
}

static NSString *WDFolderForSync(void)
{
    NSURL *url = [[NSFileManager defaultManager] URLForDirectory:NSDocumentDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:NULL];
    NSString *documents = url.path;
    if (!WDPlainDirectory(documents, NO)) return nil;
    NSString *folder = [documents stringByAppendingPathComponent:@"WordDrizzle"];
    return WDPlainDirectory(folder, YES) ? folder : nil;
}

static BOOL WDExchangeFile(const char *name, struct stat *st)
{
    return name && !lstat(name, st) && S_ISREG(st->st_mode) && st->st_nlink == 1 &&
        st->st_size > 0 && st->st_size <= (off_t)WDExchangeLimit;
}

static NSData *WDReadExchange(NSString *path, BOOL requireReadOnly)
{
    const char *name = path.fileSystemRepresentation;
    struct stat before, opened, after;
    if (!WDExchangeFile(name, &before)) return nil;
    int fd = open(name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW);
    if (fd < 0) return nil;
    BOOL ok = !fstat(fd, &opened) && S_ISREG(opened.st_mode) && opened.st_nlink == 1 &&
        opened.st_ino == before.st_ino && opened.st_dev == before.st_dev && opened.st_size == before.st_size &&
        (!requireReadOnly || (opened.st_mode & 0777) == 0400);
    NSMutableData *data = ok ? [NSMutableData dataWithLength:(NSUInteger)opened.st_size] : nil;
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t n = read(fd, (unsigned char *)data.mutableBytes + offset, data.length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = NO; break; }
        offset += (NSUInteger)n;
    }
    ok = ok && !fstat(fd, &after) && after.st_nlink == 1 && after.st_size == opened.st_size;
    close(fd);
    return ok ? data : nil;
}

static NSURL *WDWriteExchange(NSString *folder, NSData *bytes, BOOL backup, BOOL csv, NSError **error)
{
    NSString *exports = [folder stringByAppendingPathComponent:@"exports"];
    if (!WDPlainDirectory(folder, NO) || !WDPlainDirectory(exports, YES))
        return WDFail(error, @"请检查 WordDrizzle/exports 目录。");
    if (!bytes.length || bytes.length > WDExchangeLimit)
        return WDFail(error, @"无法生成完整的同步文件，单份文件上限为 32 MiB。");
    NSString *file = [NSString stringWithFormat:@"%@-%@.%@", csv ? @"vocab" : (backup ? @"backup" : @"export"),
                      [NSUUID UUID].UUIDString, csv ? @"csv" : @"json"];
    NSString *path = [exports stringByAppendingPathComponent:file];
    const char *name = path.fileSystemRepresentation;
    int fd = name ? open(name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600) : -1;
    if (fd < 0) return WDFail(error, @"无法创建新的同步文件。");
    NSUInteger offset = 0;
    while (offset < bytes.length) {
        ssize_t n = write(fd, (const unsigned char *)bytes.bytes + offset, bytes.length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        offset += (NSUInteger)n;
    }
    BOOL ok = offset == bytes.length && (!backup || fchmod(fd, 0400) == 0) && fsync(fd) == 0;
    if (close(fd) != 0) ok = NO;
    if (ok && backup) {
        // Flush the new directory entry on filesystems supporting directory
        // fsync. The immutable backup file itself must always have synced.
        int dir = open(exports.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (dir < 0) ok = NO;
        else {
            ok = fsync(dir) == 0 || errno == EINVAL || errno == ENOTSUP;
            close(dir);
        }
    }
    if (!ok || ![WDReadExchange(path, backup) isEqualToData:bytes]) {
        unlink(name);
        return WDFail(error, @"写入或回读同步文件失败。请检查权限及可用空间。");
    }
    return [NSURL fileURLWithPath:path isDirectory:NO];
}

static NSURL *WDWriteJSON(NSString *folder, NSDictionary *document, BOOL backup, NSError **error)
{
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:document options:0 error:NULL];
    return WDWriteExchange(folder, bytes, backup, NO, error);
}

// CSV quoting alone does not prevent a spreadsheet evaluating a formula.
// Protect the spreadsheet copy only; JSON and the learning DB stay exact.
static NSString *WDCSVText(id value)
{
    if (value == [NSNull null]) return @"\"\"";
    NSString *text = value;
    NSCharacterSet *trim = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSCharacterSet *operators = [NSCharacterSet characterSetWithCharactersInString:@"=+-@＝＋－＠"];
    NSUInteger i = 0;
    while (i < text.length && ([trim characterIsMember:[text characterAtIndex:i]] ||
                               [text characterAtIndex:i] == 0xfeff)) i++;
    BOOL formula = i < text.length && [operators characterIsMember:[text characterAtIndex:i]];
    NSString *escaped = [text stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
    return [NSString stringWithFormat:@"\"%@%@\"", formula ? @"'" : @"", escaped];
}

@implementation WDExchange

+ (NSURL *)exportWithError:(NSError **)error
{
    if (error) *error = nil;
    NSString *folder = WDFolderForSync();
    if (!folder) return WDFail(error, @"请检查 WordDrizzle 目录。");
    NSDictionary *raw = [WDStorage stateSnapshotWithError:error];
    if (!raw) return nil;
    NSDictionary *local = WDDocument(raw);
    if (!local) return WDFail(error, @"学习记录不符合 JSON v1 格式，未导出。");
    return WDWriteJSON(folder, local, NO, error);
}

+ (NSArray<NSString *> *)availableImportFiles
{
    NSString *folder = WDFolderForSync();
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *file in @[@"import.json", @"wordbook.yaml"]) {
        struct stat st;
        if (WDExchangeFile([folder stringByAppendingPathComponent:file].fileSystemRepresentation, &st))
            [files addObject:file];
    }
    return [files copy];
}

+ (NSURL *)exportCSVForBookID:(NSString *)bookID error:(NSError **)error
{
    if (error) *error = nil;
    if (bookID && !WDSHA256(bookID)) return WDFail(error, @"无效的书籍标识。");
    NSString *folder = WDFolderForSync();
    if (!folder) return WDFail(error, @"请检查 WordDrizzle 目录。");
    NSDictionary *raw = [WDStorage stateSnapshotWithError:error];
    if (!raw) return nil;
    NSDictionary *local = WDDocument(raw);
    if (!local) return WDFail(error, @"学习记录格式异常，未导出。");
    NSString *header = @"\ufeffword_key,rating,context_sentence,book_id,updated_at\r\n";
    NSMutableData *csv = [[header dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    BOOL complete = YES;
    for (NSDictionary *row in local[@"vocab"]) {
        if (bookID && ![row[@"book_id"] isEqual:bookID]) continue;
        @autoreleasepool {
            NSString *record = [NSString stringWithFormat:@"%@,%@,%@,%@,%@\r\n",
                WDCSVText(row[@"word_key"]), row[@"rating"], WDCSVText(row[@"context_sentence"]),
                WDCSVText(row[@"book_id"]), row[@"updated_at"]];
            NSData *line = [record dataUsingEncoding:NSUTF8StringEncoding];
            if (!line.length || line.length > WDExchangeLimit - csv.length) {
                complete = NO;
                break;
            }
            [csv appendData:line];
        }
    }
    if (!complete) return WDFail(error, @"无法生成完整 CSV，单份文件上限为 32 MiB。");
    return WDWriteExchange(folder, csv, NO, YES, error);
}

+ (NSDictionary *)importWordbook:(BOOL)wordbook error:(NSError **)error
{
    if (error) *error = nil;
    NSString *folder = WDFolderForSync();
    NSString *filename = wordbook ? @"wordbook.yaml" : @"import.json";
    NSData *data = WDReadExchange([folder stringByAppendingPathComponent:filename], NO);
    if (!data) return WDFail(error, [NSString stringWithFormat:
        @"无法读取 WordDrizzle/%@。请确认是普通文件且不超过 32 MiB。", filename]);
    NSDictionary *incoming = wordbook ? WDParseWordbook(data) : WDParse(data);
    if (!incoming) return WDFail(error, wordbook ?
        @"词书为空、词条重复或格式错误。请使用 Web 导出的 words: 词书，最多 10 万条、每行 4096 字节。" :
        @"导入文件不是有效的 WordDrizzle JSON v1，未合并。");
    NSDictionary *raw = [WDStorage stateSnapshotWithError:error];
    if (!raw) return nil;
    NSDictionary *local = WDDocument(raw);
    if (!local) return WDFail(error, @"本机记录格式异常，未合并。");
    NSDictionary *plan = WDPlan(local, incoming);
    // Two individually valid inputs could merge into a library too large to
    // back up next time. Do not strand the user with an unexportable state.
    BOOL fits;
    @autoreleasepool {
        NSData *probe = [NSJSONSerialization dataWithJSONObject:plan[@"merged"] options:0 error:NULL];
        fits = probe.length && probe.length <= WDExchangeLimit;
    }
    if (!fits) return WDFail(error, @"合并后将超过 32 MiB 同步上限，未合并。");
    NSURL *backup = WDWriteJSON(folder, plan[@"backup"], YES, error);
    if (!backup) return nil;
    // Keep the original raw row order for the storage-side concurrency check.
    // WDStorage checks under BEGIN IMMEDIATE and rolls back the entire merge on failure.
    if (![WDStorage applyState:plan[@"merged"] ifUnchanged:raw error:error]) return nil;

    // Conflict rows contain private sentences. Only counts and a generated
    // backup basename may outlive this operation; no logs or analytics.
    NSUInteger wins = 0, ties = 0;
    NSArray *conflicts = plan[@"conflicts"];
    for (NSDictionary *conflict in conflicts) {
        if ([conflict[@"winner"] isEqual:@"incoming"]) wins++;
        if ([conflict[@"reason"] isEqual:@"same-timestamp"]) ties++;
    }
    NSDictionary *summary = @{@"conflicts": @(conflicts.count), @"incomingWins": @(wins),
        @"localWins": @(conflicts.count - wins), @"ties": @(ties), @"backup": backup.lastPathComponent};
    [[NSUserDefaults standardUserDefaults] setObject:summary forKey:@"wd.exchange.lastSummary"];
    return summary;
}

+ (NSDictionary *)importWithError:(NSError **)error
{
    return [self importWordbook:NO error:error];
}

+ (NSDictionary *)importWordbookWithError:(NSError **)error
{
    return [self importWordbook:YES error:error];
}

@end
