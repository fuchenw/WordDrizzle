#import "WDExchange.h"
#import "WDStorage.h"
#import "WDV3Exchange.h"
#import "WDLearningStore.h"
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

static BOOL WDSHA256(NSString *value)
{
    return [value isKindOfClass:[NSString class]] && value.length == 64 &&
        [value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdef"] invertedSet]].location == NSNotFound;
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
                NSDictionary *term=WDLearningTerm(key);
                if(!term)return nil;
                NSString *rating=[[NSString stringWithFormat:@"%c",grade] lowercaseString];
                if(![@[@"1",@"2",@"3",@"4",@"5",@"w",@"i"] containsObject:rating])return nil;
                [rows addObject:@{@"term":term,@"rating":rating}];
            }
            start = end + 1;
            while (start < data.length && (bytes[start] == '\r' || bytes[start] == '\n')) start++;
        }
    }
    if(!rows.count)return nil;
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for(NSDictionary *r in rows){
        NSString *key=r[@"term"][@"id"];if(result[key])return nil;result[key]=r;
    }
    return result;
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
    NSDictionary *local = WDV3Validate([WDStorage learningSnapshotWithError:error],error);
    if(!local)return nil;
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:local options:0 error:NULL];
    if(!bytes||bytes.length>16*1024*1024||!WDV3Parse(bytes,error))return WDFail(error,@"V3 学习记录超过16 MiB或校验失败。");
    return WDWriteJSON(folder,local,NO,error);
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
    NSArray *rows=[WDStorage vocabularyWithError:error];if(!rows)return nil;
    NSDictionary *local=@{@"vocab":rows};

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
    NSArray *rows=[WDStorage vocabularyWithError:error];if(!rows)return nil;
    NSDictionary *local=@{@"vocab":rows};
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

+ (NSDictionary *)previewImportFromURL:(NSURL *)url error:(NSError **)error
{
    if(error)*error=nil;
    NSString *folder=WDFolderForSync();NSString *path=url?url.path:[folder stringByAppendingPathComponent:@"import.json"];
    NSData *data=WDReadExchange(path, url!=nil);
    if(!data)return WDFail(error,@"无法读取学习文件，请确认普通文件且不超过16 MiB。");
    NSDictionary *incoming=WDV3Parse(data,error);if(!incoming)return nil;
    NSDictionary *local=[WDStorage learningSnapshotWithError:error];if(!local)return nil;
    return WDV3Plan(local,incoming,error);
}
+ (NSDictionary *)applyImportPlan:(NSDictionary *)plan error:(NSError **)error
{
    NSString *backup=[WDStorage applyLearningPlan:plan error:error];if(!backup)return nil;
    return @{@"added":plan[@"added"],@"updated":plan[@"updated"],@"skipped":plan[@"skipped"],@"removed":plan[@"removed"],@"conflicts":plan[@"conflicts"],@"backup":backup};
}
+ (NSDictionary *)importWordbookWithError:(NSError **)error
{
    NSString *folder=WDFolderForSync();NSData *data=WDReadExchange([folder stringByAppendingPathComponent:@"wordbook.yaml"],NO);
    NSDictionary *rows=WDParseWordbook(data);if(!rows)return WDFail(error,@"YAML 词汇评级为空、重复或格式错误。");
    NSDictionary *local=[WDStorage learningSnapshotWithError:error];if(!local)return nil;
    NSMutableSet *rated=[NSMutableSet set];for(NSDictionary *r in local[@"rating_events"])[rated addObject:r[@"term_id"]];
    NSMutableDictionary *incoming=[WDV3Empty() mutableCopy];NSMutableArray *terms=[NSMutableArray array],*events=[NSMutableArray array];
    for(NSString *key in rows)if(![rated containsObject:key]){
        NSDictionary *term=rows[key][@"term"];NSString *rating=rows[key][@"rating"];
        NSString *identifier=WDLearningHash(@[@"wd3/legacy",@"rating_events",key,@"null",rating,@"snapshot",@"0"]);
        [terms addObject:term];[events addObject:@{@"id":identifier,@"term_id":key,@"at_ms":NSNull.null,@"rating":rating,@"kind":@"snapshot"}];
    }
    incoming[@"terms"]=terms;incoming[@"rating_events"]=events;
    NSDictionary *plan=WDV3Plan(local,incoming,error);return plan?[self applyImportPlan:plan error:error]:nil;
}
@end
