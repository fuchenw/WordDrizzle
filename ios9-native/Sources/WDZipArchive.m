#import "WDZipArchive.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

// ZIP32 only. The index is bounded separately from the input and output;
// at most one chapter/image and a 32 KiB compressed window are read at once.
enum {
    WDZipMaxFile = 256 * 1024 * 1024, WDZipMaxTotal = 512 * 1024 * 1024,
    WDZipMaxEntry = 32 * 1024 * 1024, WDZipMaxIndex = 4 * 1024 * 1024,
    WDZipMaxEntries = 4096, WDZipMaxName = 1024
};

typedef struct {
    uint32_t offset, compressed, size, crc;
    uint16_t method;
} WDZipMember;

static uint16_t WDZip16(const uint8_t *p) { return p[0] | ((uint16_t)p[1] << 8); }
static uint32_t WDZip32(const uint8_t *p) { return WDZip16(p) | ((uint32_t)WDZip16(p+2) << 16); }

static int WDZipRead(int fd, uint64_t offset, void *buffer, size_t size) {
    uint8_t *out = buffer;
    while (size) {
        ssize_t n = pread(fd, out, size, (off_t)offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        offset += n;
        out += n;
        size -= n;
    }
    return 1;
}

// Find the end record without loading the whole book. No split volumes,
// ZIP64 sentinels, trailing data, or central directory outside the file.
static int WDZipIndex(int fd, uint64_t length, uint32_t *start, uint32_t *bytes, uint16_t *count) {
    if (length < 22 || length > WDZipMaxFile) return 0;
    size_t size = length < 65557 ? (size_t)length : 65557;
    uint8_t *tail = malloc(size);
    if (!tail) return 0;
    int ok = 0;
    if (WDZipRead(fd, length-size, tail, size)) {
        for (size_t i = size - 22 + 1; i-- > 0;) {
            const uint8_t *p = tail + i;
            if (WDZip32(p) != 0x06054b50 || i + 22 + WDZip16(p+20) != size) continue;
            *count = WDZip16(p+10);
            *bytes = WDZip32(p+12);
            *start = WDZip32(p+16);
            ok = !WDZip32(p+4) && *count && *count <= WDZipMaxEntries &&
                *count == WDZip16(p+8) && *bytes >= 46u * *count && *bytes <= WDZipMaxIndex &&
                (uint64_t)*start + *bytes == length - size + i;
            if (ok) break;
        }
    }
    free(tail);
    return ok;
}

// Validate the complete relative path, retaining a final slash only for
// explicit directory entries. Reject Windows separators and drive prefixes.
static int WDZipPath(const uint8_t *p, size_t n) {
    if (!n || n > WDZipMaxName) return 0;
    size_t start = 0;
    for (size_t i = 0; i < n; ++i) {
        if (p[i] < 32 || p[i] == 127 || p[i] == '\\' || p[i] == ':') return 0;
        if (p[i] != '/' && i+1 < n) continue;
        size_t len = i - start + (p[i] != '/');
        if (!len || (p[start] == '.' && (len == 1 || (len == 2 && p[start+1] == '.')))) return 0;
        start = i + 1;
    }
    return 1;
}

static int WDZipMatches(const uint8_t *descriptor, const WDZipMember *m) {
    return WDZip32(descriptor) == m->crc && WDZip32(descriptor+4) == m->compressed &&
           WDZip32(descriptor+8) == m->size;
}

// Validate local and central names, flags, sizes and optional data descriptor
// before indexing a member. All offsets use wide arithmetic before narrowing.
static int WDZipParse(int fd, uint32_t start, const uint8_t *p, size_t available,
                      WDZipMember *m, size_t *consumed, uint32_t *end) {
    if (available < 46 || WDZip32(p) != 0x02014b50 || WDZip16(p+34)) return 0;
    uint16_t flags = WDZip16(p+8), name = WDZip16(p+28);
    *consumed = 46u + name + WDZip16(p+30) + WDZip16(p+32);
    if (*consumed > available || !WDZipPath(p+46, name)) return 0;
    uint32_t type = (WDZip32(p+38) >> 16) & S_IFMT;
    int directory = p[45+name] == '/';
    if (type && type != (directory ? S_IFDIR : S_IFREG)) return 0;
    m->method = WDZip16(p+10);
    m->crc = WDZip32(p+16);
    m->compressed = WDZip32(p+20);
    m->size = WDZip32(p+24);
    if ((m->method != 0 && m->method != 8) || (flags & ~0x080e) ||
        (!m->method && ((flags & 6) || m->compressed != m->size)) ||
        (directory && m->size) || m->size > WDZipMaxEntry ||
        m->size > (uint64_t)m->compressed * 256 + 65536) return 0;

    uint8_t local[30], localName[WDZipMaxName];
    uint64_t j = WDZip32(p+42);
    if (j + sizeof local + name > start || !WDZipRead(fd, j, local, sizeof local) ||
        WDZip32(local) != 0x04034b50 || WDZip16(local+6) != flags ||
        WDZip16(local+8) != m->method || WDZip16(local+26) != name ||
        !WDZipRead(fd, j + sizeof local, localName, name)) return 0;
    // The pinned iOS 9 SDK does not export a standalone memcmp symbol.
    for (size_t i = 0; i < name; ++i) if (localName[i] != p[46+i]) return 0;
    j += sizeof local + name + WDZip16(local+28);
    if (j + m->compressed > start) return 0;
    m->offset = (uint32_t)j;
    j += m->compressed;
    if (flags & 8) {
        uint8_t descriptor[16];
        if (j + 12 > start || !WDZipRead(fd, j, descriptor, 12)) return 0;
        if (!WDZipMatches(descriptor, m)) {
            if (WDZip32(descriptor) != 0x08074b50 || j + 16 > start ||
                !WDZipRead(fd, j+12, descriptor+12, 4) || !WDZipMatches(descriptor+4, m)) return 0;
            j += 4;
        }
        j += 12;
    } else if (!WDZipMatches(local+14, m)) return 0;
    *end = (uint32_t)j;
    return 1;
}

// Caller supplies size+1 bytes. The spare byte exposes streams which expand
// past the declared size; stop on any unconsumed input, truncation or bad CRC.
static int WDZipExtract(int fd, const WDZipMember *m, uint8_t *output) {
    if (!m->method) {
        if (!WDZipRead(fd, m->offset, output, m->size)) return 0;
    } else {
        z_stream stream = {0};
        if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return 0;
        uint8_t window[32768];
        uint32_t remaining = m->compressed;
        stream.next_out = output;
        stream.avail_out = m->size + 1;
        int status = Z_OK;
        while (status == Z_OK && stream.avail_out) {
            if (!stream.avail_in && remaining) {
                uint32_t chunk = remaining < sizeof window ? remaining : (uint32_t)sizeof window;
                if (!WDZipRead(fd, m->offset + m->compressed - remaining, window, chunk)) break;
                stream.next_in = window;
                stream.avail_in = chunk;
                remaining -= chunk;
            }
            status = inflate(&stream, Z_NO_FLUSH);
        }
        int ok = status == Z_STREAM_END && !remaining && !stream.avail_in && stream.total_out == m->size;
        inflateEnd(&stream);
        if (!ok) return 0;
    }
    return crc32(0L, output, m->size) == m->crc;
}

static id WDZipFailure(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"WordDrizzle.Zip" code:1
                                      userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}

@implementation WDZipArchive {
    int _file;
    NSDictionary<NSString *, NSValue *> *_entries;
    uint64_t _bytesRead;
}

- (instancetype)init {
    if ((self = [super init])) _file = -1;
    return self;
}

- (void)dealloc {
    if (_file >= 0) close(_file);
}

+ (instancetype)archiveWithURL:(NSURL *)url error:(NSError **)error {
    WDZipArchive *zip = [[self alloc] init];
    struct stat info;
    const char *filename = url.isFileURL ? url.fileSystemRepresentation : NULL;
    if (!filename || (zip->_file = open(filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)) < 0 ||
        fstat(zip->_file, &info) || !S_ISREG(info.st_mode) || info.st_nlink != 1 ||
        ![zip loadDirectory:info.st_size])
        return WDZipFailure(error, @"EPUB 文件损坏、格式不支持或超出大小限制。");
    return zip;
}

- (BOOL)loadDirectory:(uint64_t)length {
    uint32_t start, size;
    uint16_t count;
    if (!WDZipIndex(_file, length, &start, &size, &count)) return NO;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (!WDZipRead(_file, start, data.mutableBytes, size)) return NO;
    const uint8_t *p = data.bytes;
    NSMutableDictionary *entries = [NSMutableDictionary dictionaryWithCapacity:count];
    NSMutableSet *names = [NSMutableSet setWithCapacity:count];
    NSMutableIndexSet *occupied = [NSMutableIndexSet indexSet];
    uint64_t expanded = 0;
    size_t left = size;
    for (NSUInteger i = 0; i < count; ++i) {
        @autoreleasepool {
            WDZipMember member = {0};
            uint32_t end;
            size_t n;
            if (!WDZipParse(_file, start, p, left, &member, &n, &end)) return NO;
            uint32_t offset = WDZip32(p+42);
            NSRange block = NSMakeRange(offset, end-offset);
            if ([occupied intersectsIndexesInRange:block]) return NO;
            [occupied addIndexesInRange:block];
            expanded += member.size;
            if (expanded > WDZipMaxTotal) return NO;
            uint16_t nameLength = WDZip16(p+28);
            BOOL directory = p[45+nameLength] == '/';
            NSString *path = [[NSString alloc] initWithBytes:p+46 length:nameLength-directory
                                                   encoding:NSUTF8StringEncoding];
            if (!path.length || [path rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound)
                return NO;
            path = path.precomposedStringWithCanonicalMapping;
            NSString *key = path.lowercaseString;
            if ([names containsObject:key]) return NO;
            [names addObject:key];
            if (!directory) entries[path] = [NSValue valueWithBytes:&member objCType:@encode(WDZipMember)];
            p += n;
            left -= n;
        }
    }
    _entries = entries;
    return left == 0 && entries.count > 0;
}

- (BOOL)containsEntry:(NSString *)path {
    return path.length && _entries[path.precomposedStringWithCanonicalMapping] != nil;
}

- (NSData *)dataForEntry:(NSString *)path maximumBytes:(NSUInteger)limit error:(NSError **)error {
    NSValue *value = path.length ? _entries[path.precomposedStringWithCanonicalMapping] : nil;
    if (!value) return WDZipFailure(error, @"EPUB 中缺少所需文件。");
    WDZipMember member;
    [value getValue:&member];
    // Also bound repeated references to one compressed member.
    if (member.size > limit || _bytesRead + member.size > (uint64_t)WDZipMaxTotal * 2)
        return WDZipFailure(error, @"EPUB 章节或图片过大。");
    _bytesRead += member.size;
    NSMutableData *data = [NSMutableData dataWithLength:member.size + 1];
    if (!WDZipExtract(_file, &member, data.mutableBytes))
        return WDZipFailure(error, @"EPUB 章节或图片解压校验失败。");
    data.length = member.size;
    return data;
}
@end
