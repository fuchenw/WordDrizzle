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

static BOOL WDRating(NSString *rating)
{
    return [rating isKindOfClass:[NSString class]] &&
        [@[@"1", @"2", @"3", @"4", @"5", @"w", @"i"] containsObject:rating];
}

static BOOL WDNonempty(NSString *text)
{
    return WDValidText(text) && text.length;
}

// Proleptic Gregorian day key, independent of the phone's time zone or calendar.
static BOOL WDDateKey(NSString *key)
{
    if (![key isKindOfClass:[NSString class]] || key.length != 10) return NO;
    unsigned parts[3] = {0};
    unsigned part = 0;
    for (NSUInteger i = 0; i < 10; i++) {
        unichar c = [key characterAtIndex:i];
        if (i == 4 || i == 7) {
            if (c != '-') return NO;
            part++;
        } else {
            if (c < '0' || c > '9') return NO;
            parts[part] = parts[part] * 10 + c - '0';
        }
    }
    unsigned year = parts[0], month = parts[1], day = parts[2];
    if (!year || !month || month > 12 || !day) return NO;
    const unsigned days[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    BOOL leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return day <= days[month - 1] + (month == 2 && leap);
}

static BOOL WDRate(NSNumber *value)
{
    if ((id)value == [NSNull null]) return YES; // Not calculated yet.
    if (![value isKindOfClass:[NSNumber class]] ||
        [value isMemberOfClass:[[NSNumber numberWithBool:YES] class]]) return NO;
    double n = value.doubleValue;
    return isfinite(n) && n >= 0 && n <= 1;
}

static NSDictionary *WDTableKeys(void)
{
    return @{@"vocab": @"word_key", @"reading_progress": @"book_id", @"folders": @"folder_id",
             @"book_meta": @"book_id", @"bookmarks": @"bookmark_id",
             @"vocab_events": @"id", @"reading_sessions": @"id"};
}

// Equal field count and mandatory access to every named field reject missing,
// renamed and extra fields. NSNull is accepted only in explicitly nullable slots.
static BOOL WDValidRow(NSDictionary *row, NSString *table)
{
    if (![row isKindOfClass:[NSDictionary class]]) return NO;
    id null = [NSNull null];
    if ([table isEqualToString:@"vocab"]) {
        id count = row[@"lookup_count"];
        id title = row[@"book_title"];
        if ((title && title != null && !WDValidText(title)) ||
            row.count != (count ? 8u : 7u) + (title ? 1u : 0u) || (count && !WDUnsignedInteger(count)) ||
            !WDUnsignedInteger(row[@"updated_at"]) || !WDCanonicalWord(row[@"word_key"]) ||
            !WDRating(row[@"rating"]) ||
            (row[@"context_sentence"] != null && !WDValidText(row[@"context_sentence"]))) return NO;
        if (row[@"book_id"] == null)
            return row[@"chapter_index"] == null && row[@"char_offset"] == null;
        return WDSHA256(row[@"book_id"]) && WDUnsignedInteger(row[@"chapter_index"]) &&
            WDUnsignedInteger(row[@"char_offset"]);
    }
    if ([table isEqualToString:@"reading_progress"])
        return row.count == 5 && WDSHA256(row[@"book_id"]) && WDUnsignedInteger(row[@"chapter_index"]) &&
            WDUnsignedInteger(row[@"para_index"]) && WDUnsignedInteger(row[@"char_offset"]) &&
            WDUnsignedInteger(row[@"updated_at"]);
    if ([table isEqualToString:@"folders"])
        return row.count == 4 && WDNonempty(row[@"folder_id"]) && WDNonempty(row[@"name"]) &&
            WDUnsignedInteger(row[@"sort_order"]) && WDUnsignedInteger(row[@"created_at"]);
    if ([table isEqualToString:@"book_meta"])
        return row.count == 5 && WDSHA256(row[@"book_id"]) &&
            (row[@"folder_id"] == null || WDNonempty(row[@"folder_id"])) &&
            WDUnsignedInteger(row[@"cover_cached"]) && [row[@"cover_cached"] longLongValue] <= 1 &&
            WDUnsignedInteger(row[@"last_opened_at"]) && WDRate(row[@"vocab_rate"]);
    if ([table isEqualToString:@"bookmarks"])
        return row.count == 6 && WDNonempty(row[@"bookmark_id"]) && WDSHA256(row[@"book_id"]) &&
            WDUnsignedInteger(row[@"chapter_id"]) && WDUnsignedInteger(row[@"char_offset"]) &&
            (row[@"note"] == null || WDValidText(row[@"note"])) && WDUnsignedInteger(row[@"created_at"]);
    if (!WDUnsignedInteger(row[@"id"]) || ![row[@"id"] longLongValue]) return NO;
    if ([table isEqualToString:@"vocab_events"])
        return row.count == 6 && WDCanonicalWord(row[@"word_key"]) &&
            (row[@"old_rating"] == null || WDRating(row[@"old_rating"])) && WDRating(row[@"new_rating"]) &&
            (row[@"book_id"] == null || WDSHA256(row[@"book_id"])) && WDUnsignedInteger(row[@"created_at"]);
    return [table isEqualToString:@"reading_sessions"] && row.count == 5 && WDSHA256(row[@"book_id"]) &&
        WDDateKey(row[@"date_key"]) && WDUnsignedInteger(row[@"duration_sec"]) && WDUnsignedInteger(row[@"chars_read"]);
}

static NSArray *WDSortedRows(NSArray *rows, NSString *key)
{
    // JS ordinal ordering compares UTF-16 code units, not locale or Unicode scalars.
    return [rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        if ([key isEqualToString:@"id"]) return [(NSNumber *)a[key] compare:b[key]];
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

static NSDictionary *WDValidate(NSDictionary *input, BOOL *rejectedV1)
{
    if (rejectedV1) *rejectedV1 = NO;
    if (![input isKindOfClass:[NSDictionary class]] || !WDUnsignedInteger(input[@"format_version"])) return nil;
    if ([input[@"format_version"] integerValue] == 1) {
        if (rejectedV1) *rejectedV1 = YES;
        return nil;
    }
    if ([input[@"format_version"] integerValue] != 2 ||
        !WDTimestamp(input[@"exported_at"]) || ![input[@"source_platform"] isKindOfClass:[NSString class]] ||
        ![@[@"web", @"ios9-native", @"ios9-html"] containsObject:input[@"source_platform"]] ||
        !input[@"vocab"] || !input[@"reading_progress"]) return nil;
    NSMutableDictionary *output = [input mutableCopy];
    NSDictionary *keys = WDTableKeys();
    NSUInteger fieldCount = 3;
    for (NSString *table in keys) {
        NSString *key = keys[table];
        NSArray *rows = input[table];
        if (!rows) continue;
        if (![rows isKindOfClass:[NSArray class]]) return nil;
        fieldCount++;
        NSMutableSet *seen = [NSMutableSet set];
        for (NSDictionary *row in rows) {
            if (!WDValidRow(row, table) || [seen containsObject:row[key]]) return nil;
            [seen addObject:row[key]];
        }
        output[table] = WDSortedRows(rows, key);
    }
    if (input.count != fieldCount) return nil;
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
        // Only envelope -> array -> row object is legal in portable v2.
        if (c == '{' || c == '[') { if (++depth > 3) return 0; }
        if (c == '}' || c == ']') { if (!depth) return 0; --depth; }
        if (c == ':') fields++;
        if ((c == '}' || c == ']') && last == ',') return 0;
        if (c != ' ' && c != '\n' && c != '\r' && c != '\t') last = c;
    }
    return quoted || depth || last != '}' ? 0 : fields;
}

static NSDictionary *WDParse(NSData *data, BOOL *rejectedV1)
{
    if (rejectedV1) *rejectedV1 = NO;
    if (!data.length || data.length > WDExchangeLimit) return nil;
    NSUInteger fields = WDJSONFields(data.bytes, data.length);
    if (!fields) return nil;
    BOOL isV1 = NO;
    NSDictionary *document = WDValidate([NSJSONSerialization JSONObjectWithData:data options:0 error:NULL], &isV1);
    if (!document) {
        if (rejectedV1) *rejectedV1 = isV1;
        return nil;
    }
    // Count the original shapes before filling any optional fields.
    NSUInteger expected = document.count;
    for (NSString *table in WDTableKeys())
        for (NSDictionary *row in document[table]) expected += row.count;
    return fields == expected ? document : nil;
}

// A full v2 document must include all seven tables.
static NSDictionary *WDDocument(NSDictionary *raw)
{
    NSDictionary *keys = WDTableKeys();
    if (raw.count != keys.count) return nil;
    for (NSString *table in keys) if (!raw[table]) return nil;
    NSMutableDictionary *document = [raw mutableCopy];
    document[@"format_version"] = @2;
    document[@"source_platform"] = @"ios9-native";
    document[@"exported_at"] = [WDUTCFormatter() stringFromDate:[NSDate date]];
    return WDValidate(document, NULL);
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
    // Reuse v2 validation for duplicate normalized keys and malformed text.
    return rows.count ? WDDocument(@{
        @"vocab": rows, @"reading_progress": @[],
        @"folders": @[], @"book_meta": @[], @"vocab_events": @[],
        @"reading_sessions": @[], @"bookmarks": @[]
    }) : nil;
}

// IDs are local to each SQLite file. Build an unambiguous payload key: only
// word_key can contain a colon, and it is last. Numeric tokens compare as
// integers even when an import used 1.0 or 1e0.
static NSString *WDHistoryKey(NSDictionary *row)
{
    if (row[@"word_key"])
        return [NSString stringWithFormat:@"%lld:%@:%@:%@:%@", [row[@"created_at"] longLongValue],
                row[@"old_rating"], row[@"new_rating"], row[@"book_id"], row[@"word_key"]];
    return [NSString stringWithFormat:@"%lld:%lld:%@:%@", [row[@"duration_sec"] longLongValue],
            [row[@"chars_read"] longLongValue], row[@"date_key"], row[@"book_id"]];
}

// Append-only histories: preserve the larger multiplicity of each payload.
// A repeated import must not double a day's reading time or vocabulary events.
static NSArray *WDMergeHistory(NSArray *local, NSArray *incoming)
{
    if (!incoming.count) return local;
    if (!local.count) return incoming;
    NSMutableArray *rows = [local mutableCopy];
    NSCountedSet *remaining = [[NSCountedSet alloc] initWithCapacity:local.count];
    NSMutableSet *occupied = [NSMutableSet setWithCapacity:local.count];
    long long high = MAX([local.lastObject[@"id"] longLongValue], [incoming.lastObject[@"id"] longLongValue]);
    for (NSDictionary *row in local) {
        [remaining addObject:WDHistoryKey(row)];
        [occupied addObject:row[@"id"]];
    }
    for (NSDictionary *row in incoming) {
        NSString *payload = WDHistoryKey(row);
        if ([remaining countForObject:payload]) {
            [remaining removeObject:payload];
        } else if ([occupied containsObject:row[@"id"]]) {
            // Both sources have unique, sorted IDs. Remaps start above both maxima.
            if (high >= 9007199254740991LL) return nil;
            NSMutableDictionary *copy = [row mutableCopy];
            copy[@"id"] = @(++high);
            [rows addObject:copy];
        } else {
            [rows addObject:row];
        }
    }
    return WDSortedRows(rows, @"id");
}

static NSDictionary *WDWithCount(NSDictionary *row, long long count)
{
    if (row[@"book_title"] && row[@"lookup_count"] && [row[@"lookup_count"] longLongValue] == count) return row;
    NSMutableDictionary *copy = [row mutableCopy];
    copy[@"lookup_count"] = @(count);
    copy[@"book_title"] = row[@"book_title"] ?: NSNull.null;
    return [copy copy];
}

static NSDictionary *WDPlan(NSDictionary *local, NSDictionary *incoming)
{
    NSMutableDictionary *merged = [local mutableCopy];
    NSUInteger conflicts = 0, wins = 0, ties = 0;
    NSDictionary *keys = WDTableKeys();
    for (NSString *table in keys) {
        if (![incoming[table] count]) continue;
        NSString *column = keys[table];
        if ([column isEqualToString:@"id"]) {
            NSArray *history = WDMergeHistory(local[table], incoming[table]);
            if (!history) return nil;
            merged[table] = history;
            continue;
        }
        BOOL vocab = [table isEqualToString:@"vocab"];
        NSString *clock = vocab || [table isEqualToString:@"reading_progress"] ? @"updated_at" :
            ([table isEqualToString:@"book_meta"] ? @"last_opened_at" : @"created_at");
        NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
        for (NSDictionary *row in local[table]) byKey[row[column]] = row;
        for (NSDictionary *row in incoming[table]) {
            NSString *key = row[column];
            NSDictionary *old = byKey[key], *candidate = row;
            if (vocab) {
                // Omitted lookup_count defaults to 0. Counter-only
                // differences are not rating/anchor conflicts.
                long long count = MAX([old[@"lookup_count"] longLongValue], [row[@"lookup_count"] longLongValue]);
                candidate = WDWithCount(row, count);
                if (old) {
                    old = WDWithCount(old, count);
                    if (old[@"book_title"] == NSNull.null || candidate[@"book_title"] == NSNull.null) {
                        id title = old[@"book_title"] == NSNull.null ? candidate[@"book_title"] : old[@"book_title"];
                        NSMutableDictionary *a = [old mutableCopy], *b = [candidate mutableCopy];
                        a[@"book_title"] = title;
                        b[@"book_title"] = title;
                        old = a;
                        candidate = b;
                    }
                }
            }
            if (!old || [old isEqualToDictionary:candidate]) { byKey[key] = candidate; continue; }
            long long a = [old[clock] longLongValue], b = [candidate[clock] longLongValue];
            byKey[key] = b > a ? candidate : old;
            conflicts++;
            if (b > a) wins++;
            if (b == a) ties++;
        }
        merged[table] = WDSortedRows(byKey.allValues, column);
    }
    // Only aggregate counts may be displayed. Never persist conflict sentences separately.
    return @{@"merged": [merged copy], @"backup": local, @"conflicts": @(conflicts),
             @"incomingWins": @(wins), @"localWins": @(conflicts - wins), @"ties": @(ties)};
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

static NSURL *WDWriteExchange(NSString *folder, NSData *bytes, BOOL backup, NSString *prefix, NSString *extension, NSError **error)
{
    NSString *exports = [folder stringByAppendingPathComponent:@"exports"];
    if (!WDPlainDirectory(folder, NO) || !WDPlainDirectory(exports, YES))
        return WDFail(error, @"请检查 WordDrizzle/exports 目录。");
    if (!bytes.length || bytes.length > WDExchangeLimit)
        return WDFail(error, @"无法生成完整的同步文件，单份文件上限为 32 MiB。");
    NSString *file = [NSString stringWithFormat:@"%@-%@.%@", prefix,
                      [NSUUID UUID].UUIDString, extension];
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
    return WDWriteExchange(folder, bytes, backup, backup ? @"backup" : @"export", @"json", error);
}

static NSString *WDYAMLKey(NSString *key)
{
    if (!key.length) return @"\"\"";
    BOOL needsQuotes = [key isEqualToString:@"<<"];
    unichar first = [key characterAtIndex:0];
    if (!needsQuotes && (first == '!' || first == '*' || first == '&' || first == '[' || first == ']' ||
        first == '{' || first == '}' || first == '|' || first == '>' || first == '"' ||
        first == '\'' || first == '%')) {
        needsQuotes = YES;
    } else if (!needsQuotes) {
        NSCharacterSet *special = [NSCharacterSet characterSetWithCharactersInString:@":#\r\n\t\\"];
        if ([key rangeOfCharacterFromSet:special].location != NSNotFound) {
            needsQuotes = YES;
        }
    }
    if (!needsQuotes) return key;
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[key] options:0 error:NULL];
    if (json.length >= 2) {
        NSString *array = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        if (array.length >= 2 && [array hasPrefix:@"["] && [array hasSuffix:@"]"]) {
            return [array substringWithRange:NSMakeRange(1, array.length - 2)];
        }
    }
    return key;
}

// CSV quoting alone does not prevent a spreadsheet evaluating a formula.
// Protect the spreadsheet copy only; JSON and the learning DB stay exact.
static NSString *WDCSVText(id value)
{
    if (!value || value == [NSNull null] || ![value isKindOfClass:[NSString class]]) return @"\"\"";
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
    if (!local) return WDFail(error, @"学习记录不符合同步格式，未导出。");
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

static NSString *const WDLastCSVExportKey = @"wd.export.lastCsvAt";

static BOOL WDIsLearningRating(id rating)
{
    return [rating isKindOfClass:[NSString class]] &&
        ([rating isEqualToString:@"1"] || [rating isEqualToString:@"2"] ||
         [rating isEqualToString:@"3"] || [rating isEqualToString:@"4"]);
}

+ (NSURL *)exportCSVForBookID:(NSString *)bookID error:(NSError **)error
{
    return [self exportCSVForBookID:bookID learningOnly:NO stubbornOnly:NO incremental:NO error:error];
}

+ (NSURL *)exportCSVForBookID:(NSString *)bookID
                 learningOnly:(BOOL)learningOnly
                 stubbornOnly:(BOOL)stubbornOnly
                  incremental:(BOOL)incremental
                        error:(NSError **)error
{
    if (error) *error = nil;
    if (bookID && !WDSHA256(bookID)) return WDFail(error, @"无效的书籍标识。");
    NSString *folder = WDFolderForSync();
    if (!folder) return WDFail(error, @"请检查 WordDrizzle 目录。");
    NSDictionary *raw = [WDStorage stateSnapshotWithError:error];
    if (!raw) return nil;
    NSDictionary *local = WDDocument(raw);
    if (!local) return WDFail(error, @"学习记录格式异常，未导出。");

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    long long lastCsvAt = 0;
    if (incremental) {
        id stored = [defaults objectForKey:WDLastCSVExportKey];
        if ([stored isKindOfClass:[NSNumber class]]) {
            long long value = [stored longLongValue];
            if (value > 0) lastCsvAt = value;
        }
    }

    NSMutableArray<NSDictionary *> *selectedRows = [NSMutableArray array];
    NSMutableArray<NSString *> *wordKeys = [NSMutableArray array];
    BOOL needsBookTitles = NO;
    long long maxUpdatedAt = 0;
    for (NSDictionary *row in local[@"vocab"]) {
        if (bookID && ![row[@"book_id"] isEqual:bookID]) continue;
        if (learningOnly && !WDIsLearningRating(row[@"rating"])) continue;
        long long lookupCount = [row[@"lookup_count"] longLongValue];
        if (stubbornOnly && lookupCount < 2) continue;
        long long updatedAt = [row[@"updated_at"] longLongValue];
        if (incremental && lastCsvAt > 0 && updatedAt <= lastCsvAt) continue;
        [selectedRows addObject:row];
        NSString *key = row[@"word_key"];
        if ([key isKindOfClass:[NSString class]] && key.length) [wordKeys addObject:key];
        if ([row[@"book_id"] isKindOfClass:[NSString class]]) needsBookTitles = YES;
        if (updatedAt > maxUpdatedAt) maxUpdatedAt = updatedAt;
    }

    if (!selectedRows.count) {
        return WDFail(error, incremental ? @"上次导出后没有符合条件的新增或变动词条。" :
                                           @"当前筛选条件下没有可导出的词条。");
    }

    NSMutableDictionary<NSString *, NSString *> *bookTitles = [NSMutableDictionary dictionary];
    if (needsBookTitles) {
        for (NSDictionary *book in [WDStorage bookCatalogWithError:NULL]) {
            NSString *bid = book[@"bookID"];
            NSString *title = book[@"title"];
            if ([bid isKindOfClass:[NSString class]] && bid.length &&
                [title isKindOfClass:[NSString class]] && title.length) {
                bookTitles[bid] = title;
            }
        }
    }
    NSDictionary<NSString *, NSString *> *briefs = [WDStorage briefDefinitionsForWords:wordKeys];
    NSDateFormatter *formatter = WDUTCFormatter();

    NSString *header = @"\ufeffWord,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt\r\n";
    NSMutableData *csv = [[header dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    BOOL complete = YES;
    for (NSDictionary *row in selectedRows) {
        @autoreleasepool {
            NSString *wordKey = row[@"word_key"];
            long long lookupCount = [row[@"lookup_count"] longLongValue];
            NSString *brief = [wordKey isKindOfClass:[NSString class]] ? briefs[wordKey] : nil;
            id bid = row[@"book_id"];
            NSString *bookTitle = [row[@"book_title"] isKindOfClass:[NSString class]] ? row[@"book_title"] : @"";
            if (!bookTitle.length && [bid isKindOfClass:[NSString class]]) {
                NSString *bookKey = (NSString *)bid;
                if (bookKey.length) {
                    bookTitle = bookTitles[bookKey] ?: (bookKey.length >= 8 ? [bookKey substringToIndex:8] : bookKey);
                }
            }
            long long updatedAtMs = [row[@"updated_at"] longLongValue];
            NSString *updatedText = updatedAtMs > 0 ?
                [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:updatedAtMs / 1000.0]] : @"";
            NSString *record = [NSString stringWithFormat:@"%@,%@,%lld,%@,%@,%@,%@\r\n",
                WDCSVText(wordKey),
                row[@"rating"],
                lookupCount,
                WDCSVText(brief ?: @""),
                WDCSVText(row[@"context_sentence"]),
                WDCSVText(bookTitle),
                WDCSVText(updatedText)];
            NSData *line = [record dataUsingEncoding:NSUTF8StringEncoding];
            if (!line.length || line.length > WDExchangeLimit - csv.length) {
                complete = NO;
                break;
            }
            [csv appendData:line];
        }
    }
    if (!complete) return WDFail(error, @"无法生成完整 CSV，单份文件上限为 32 MiB。");
    NSURL *exported = WDWriteExchange(folder, csv, NO, @"vocab", @"csv", error);
    if (exported) {
        long long nowMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000.0);
        long long stamp = MAX(nowMs, maxUpdatedAt);
        if (stamp > 0) [defaults setObject:@(stamp) forKey:WDLastCSVExportKey];
    }
    return exported;
}

+ (NSURL *)exportWordbookYAMLWithError:(NSError **)error
{
    if (error) *error = nil;
    NSString *folder = WDFolderForSync();
    if (!folder) return WDFail(error, @"请检查 WordDrizzle 目录。");
    NSDictionary *raw = [WDStorage stateSnapshotWithError:error];
    if (!raw) return nil;
    NSDictionary *local = WDDocument(raw);
    if (!local) return WDFail(error, @"学习记录格式异常，未导出。");
    NSArray<NSDictionary *> *vocab = local[@"vocab"];
    if (!vocab.count) return WDFail(error, @"生词本暂无可导出的词条。");

    NSString *header = @"# WordDrizzle Vocabulary\n# Format: word: status (1-5, w, i)\nwords:\n";
    NSMutableData *yaml = [[header dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    BOOL complete = YES;
    for (NSDictionary *row in vocab) {
        @autoreleasepool {
            NSString *wordKey = row[@"word_key"];
            NSString *rating = row[@"rating"];
            if (![wordKey isKindOfClass:[NSString class]] || !wordKey.length ||
                ![rating isKindOfClass:[NSString class]] || !rating.length) continue;
            NSString *record = [NSString stringWithFormat:@"  %@: %@\n", WDYAMLKey(wordKey), rating];
            NSData *line = [record dataUsingEncoding:NSUTF8StringEncoding];
            if (!line.length || line.length > WDExchangeLimit - yaml.length) {
                complete = NO;
                break;
            }
            [yaml appendData:line];
        }
    }
    if (!complete) return WDFail(error, @"无法生成完整 YAML，单份文件上限为 32 MiB。");
    return WDWriteExchange(folder, yaml, NO, @"wordbook", @"yaml", error);
}

+ (NSDictionary *)importWordbook:(BOOL)wordbook error:(NSError **)error
{
    if (error) *error = nil;
    NSString *folder = WDFolderForSync();
    NSString *filename = wordbook ? @"wordbook.yaml" : @"import.json";
    NSData *data = WDReadExchange([folder stringByAppendingPathComponent:filename], NO);
    if (!data) return WDFail(error, [NSString stringWithFormat:
        @"无法读取 WordDrizzle/%@。请确认是普通文件且不超过 32 MiB。", filename]);
    BOOL rejectedV1 = NO;
    NSDictionary *incoming = wordbook ? WDParseWordbook(data) : WDParse(data, &rejectedV1);
    if (!incoming) {
        if (wordbook) {
            return WDFail(error, @"词汇评级文件为空、词条重复或格式错误。请使用包含 words: 的 YAML 文件，最多 10 万条、每行 4096 字节。");
        }
        return WDFail(error, rejectedV1 ?
            @"仅支持 WordDrizzle JSON v2 格式，不再兼容旧版 v1。" :
            @"导入文件不是有效的 WordDrizzle JSON v2，未合并。");
    }
    NSDictionary *raw = [WDStorage stateSnapshotWithError:error];
    if (!raw) return nil;
    NSDictionary *local = WDDocument(raw);
    if (!local) return WDFail(error, @"本机记录格式异常，未合并。");
    NSDictionary *plan = WDPlan(local, incoming);
    if (!plan) return WDFail(error, @"学习记录编号超出同步范围，未合并。");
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

    NSDictionary *summary = @{@"conflicts": plan[@"conflicts"], @"incomingWins": plan[@"incomingWins"],
        @"localWins": plan[@"localWins"], @"ties": plan[@"ties"], @"backup": backup.lastPathComponent};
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
