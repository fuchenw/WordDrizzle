#import "WDWiFiTransferServer.h"
#import <UIKit/UIKit.h>
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <poll.h>
#import <stdlib.h>
#import <string.h>
#import <strings.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <unistd.h>

// Only a fixed, self-contained page is served. No file or metadata can be read
// from the device. In PIN mode, the page accepts either manual 4-digit entry or
// an optional URL fragment (#1234) for auto-fill without hitting the server.
static NSString *WDTransferPage(BOOL passwordless) {
    if (passwordless) {
        return @"<!doctype html><html lang=zh><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>"
        "<title>WordDrizzle 传书</title><style>body{font:17px/1.7 system-ui,sans-serif;margin:10vh auto;padding:1em;max-width:34em;"
        "background:#f9f6ef;color:#243637}label{display:block;border:2px dashed #337567;border-radius:16px;padding:3em 1em;"
        "text-align:center;cursor:pointer;background:white}input{display:block;margin:1em auto;max-width:100%}"
        ".note{padding:.6em .9em;border-radius:10px;background:#fef3c7;color:#92400e;font-size:15px}</style>"
        "<h1>WordDrizzle · Wi-Fi 传书</h1><p>仅限可信 Wi-Fi，传输未加密。请保持 iPad 设置页打开。</p>"
        "<p class=note>当前为免口令模式（仅限家庭私密 Wi-Fi），打开即可拖拽或选择文件上传。</p>"
        "<label>把文件拖到这里，或点选文件<input type=file multiple id=f accept='.epub,.html,.htm,.md,.sqlite,.yaml,.json'></label>"
        "<p>EPUB、HTML、MD、WDDI 词典（.sqlite）。frequency.json / coca20000.json 将确认后更新独立词频表；wordbook.yaml 和 import.json 需在 iPad 确认。私密地址 10 分钟有效，请在设置页查看结果。</p>"
        "<div id=s role=status></div><script>"
        "var f=document.getElementById('f'),s=document.getElementById('s'),q=[],busy=false;"
        "if(location.hash)history.replaceState(null,'','/');"
        "function next(){if(busy||!q.length)return;busy=true;var file=q.shift(),x=new XMLHttpRequest(),p=document.createElement('p');"
        "if(!s.firstElementChild)s.textContent='';s.appendChild(p);function show(t){p.textContent=file.name+'：'+t}show('发送中');"
        "x.open('POST','/upload');x.setRequestHeader('X-WD-Name',encodeURIComponent(file.name));"
        "x.setRequestHeader('Content-Type','application/octet-stream');x.timeout=185000;"
        "x.upload.onprogress=function(e){if(e.total)show(Math.floor(100*e.loaded/e.total)+'%')};"
        "x.onloadend=function(){show(x.status===202?'已送达，请在 iPad 确认结果':'未送达，请检查地址、文件或重新开启传输');busy=false;next()};x.send(file)}"
        "function add(files){for(var i=0;i<files.length;i++)q.push(files[i]);next()}"
        "f.onchange=function(){add(f.files);f.value=''};window.ondragover=function(e){e.preventDefault()};"
        "window.ondrop=function(e){e.preventDefault();add(e.dataTransfer.files)};</script></html>";
    }
    return @"<!doctype html><html lang=zh><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>"
    "<title>WordDrizzle 传书</title><style>body{font:17px/1.7 system-ui,sans-serif;margin:10vh auto;padding:1em;max-width:34em;"
    "background:#f9f6ef;color:#243637}label{display:block;border:2px dashed #337567;border-radius:16px;padding:3em 1em;"
    "text-align:center;cursor:pointer;background:white}input{display:block;margin:1em auto;max-width:100%}"
    ".pin{width:8em;font:24px/1.2 monospace;text-align:center;letter-spacing:.25em;padding:.45em;border:1px solid #337567;border-radius:10px;background:white;color:#243637}"
    ".tip{text-align:center;font-size:15px;margin:.2em 0 1em;color:#4a5d5e}</style>"
    "<h1>WordDrizzle · Wi-Fi 传书</h1><p>仅限可信 Wi-Fi，传输未加密。请保持 iPad 设置页打开。</p>"
    "<div id=pinbox><input id=k class=pin type=text inputmode=numeric maxlength=4 pattern='[0-9]{4}' autocomplete=off placeholder='0000' aria-label='4 位传书口令'>"
    "<p class=tip>请输入 iPad 上显示的 4 位数字口令（连续输错 5 次会话将自动终止）</p></div>"
    "<label>把文件拖到这里，或点选文件<input type=file multiple id=f accept='.epub,.html,.htm,.md,.sqlite,.yaml,.json'></label>"
    "<p>EPUB、HTML、MD、WDDI 词典（.sqlite）。frequency.json / coca20000.json 将确认后更新独立词频表；wordbook.yaml 和 import.json 需在 iPad 确认。私密地址 10 分钟有效，请在设置页查看结果。</p>"
    "<div id=s role=status></div><script>"
    "var k=document.getElementById('k'),f=document.getElementById('f'),s=document.getElementById('s'),q=[],busy=false,locked=false;"
    "var h=location.hash.slice(1);if(/^[0-9]{4}$/.test(h)){k.value=h;history.replaceState(null,'','/')}else if(h){history.replaceState(null,'','/')}"
    "k.oninput=function(){k.value=k.value.replace(/[^0-9]/g,'').slice(0,4)};"
    "function pin(){return k.value.replace(/[^0-9]/g,'')}"
    "function next(){if(busy||locked||!q.length)return;var key=pin();"
    "if(!/^[0-9]{4}$/.test(key)){q.length=0;s.textContent='请先输入 iPad 上显示的 4 位数字口令。';k.focus();return}"
    "busy=true;var file=q.shift(),x=new XMLHttpRequest(),p=document.createElement('p');"
    "if(!s.firstElementChild)s.textContent='';s.appendChild(p);function show(t){p.textContent=file.name+'：'+t}show('发送中');"
    "x.open('POST','/upload');x.setRequestHeader('X-WD-Key',key);x.setRequestHeader('X-WD-Name',encodeURIComponent(file.name));"
    "x.setRequestHeader('Content-Type','application/octet-stream');x.timeout=185000;"
    "x.upload.onprogress=function(e){if(e.total)show(Math.floor(100*e.loaded/e.total)+'%')};"
    "x.onloadend=function(){if(x.status===202){show('已送达，请在 iPad 确认结果')}"
    "else if(x.status===403){locked=true;q.length=0;k.disabled=true;f.disabled=true;show('口令错误次数过多，本次会话已终止，请在 iPad 重新开启传输')}"
    "else if(x.status===401){q.length=0;show('口令错误，请核对 iPad 上显示的 4 位数字后重试');k.focus()}"
    "else{show('未送达，请检查地址、文件或重新开启传输')}busy=false;next()};x.send(file)}"
    "function add(files){if(locked)return;var key=pin();if(!/^[0-9]{4}$/.test(key)){s.textContent='请先输入 iPad 上显示的 4 位数字口令。';k.focus();return}"
    "for(var i=0;i<files.length;i++)q.push(files[i]);next()}"
    "f.onchange=function(){add(f.files);f.value=''};window.ondragover=function(e){e.preventDefault()};"
    "window.ondrop=function(e){e.preventDefault();add(e.dataTransfer.files)};</script></html>";
}

enum {
    WDHeaderCap = 8192,
    WDMiB = 1024 * 1024,
    WDReqInvalid = 0,
    WDGetPage = 1,
    WDPostFile = 2,
    WDReqAuthFailed = 3,
    WDHeaderTimeoutSeconds = 4,
    WDBodyTimeoutSeconds = 18,
    WDSendTimeoutSeconds = 5,
    WDMaxFailedKeyAttempts = 5,
};

// Compare complete strings, without an early exit for differing key bytes.
static int WDSameBytes(const char *a, const char *b) {
    size_t length = strlen(a);
    if (length != strlen(b)) return 0;
    unsigned diff = 0;
    for (size_t i = 0; i < length; i++) diff |= (unsigned char)a[i] ^ (unsigned char)b[i];
    return !diff;
}

// Strict HTTP/1.1 subset, one request per connection, never a path router.
// 'header' is a writable ASCII copy ending immediately after the last header.
static int WDRequest(char *header, const char *host, const char *origin, const char *key,
                     BOOL passwordless, char **name, size_t *length) {
    char *line = strstr(header, "\r\n");
    if (!line) return WDReqInvalid;
    *line = 0;
    int page = WDSameBytes(header, "GET / HTTP/1.1");
    if (!page && !WDSameBytes(header, "POST /upload HTTP/1.1")) return WDReqInvalid;
    const char *fields[] = {"Host", "Origin", "X-WD-Key", "X-WD-Name", "Content-Length", "Content-Type"};
    char *values[6] = {NULL};
    unsigned count = 0;
    while (line) {
        char *field = line + 2;
        line = strstr(field, "\r\n");
        if (line) *line = 0;
        char *p = field;
        while ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') ||
               (*p >= '0' && *p <= '9') || *p == '-') p++;
        if (p == field || *p != ':' || ++count > 64) return WDReqInvalid;
        *p++ = 0;
        while (*p == ' ') p++;
        if (!strcasecmp(field, "Transfer-Encoding") || !strcasecmp(field, "Content-Encoding") ||
            !strcasecmp(field, "Expect") || !strcasecmp(field, "Upgrade")) return WDReqInvalid;
        for (int i = 0; i < 6; i++) {
            if (strcasecmp(fields[i], field)) continue;
            if (values[i] || !*p) return WDReqInvalid;
            values[i] = p;
        }
    }
    if (!values[0] || !WDSameBytes(values[0], host)) return WDReqInvalid;
    if (page) return values[4] ? WDReqInvalid : WDGetPage;
    if (!values[1] || !values[3] || !values[4] || !values[5]) return WDReqInvalid;
    if (!WDSameBytes(values[1], origin) || strlen(values[3]) > 768 ||
        !WDSameBytes(values[5], "application/octet-stream")) return WDReqInvalid;
    size_t bytes = 0;
    for (char *p = values[4]; *p; p++) {
        if (*p < '0' || *p > '9') return WDReqInvalid;
        bytes = bytes * 10 + (size_t)(*p - '0');
        if (bytes > 256 * WDMiB) return WDReqInvalid;
    }
    if (!bytes) return WDReqInvalid;
    if (!passwordless) {
        if (!values[2] || !key || !WDSameBytes(values[2], key)) return WDReqAuthFailed;
    }
    *name = values[3];
    *length = bytes;
    return WDPostFile;
}

static BOOL WDPrivateIPv4(uint32_t ip) {
    return (ip >> 24) == 10 || (ip >> 20) == 0xac1 || (ip >> 16) == 0xc0a8;
}

static BOOL WDWiFiAddress(uint32_t *address, uint32_t *mask) {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces)) return NO;
    BOOL found = NO;
    for (struct ifaddrs *it = interfaces; it; it = it->ifa_next) {
        if (!it->ifa_addr || !it->ifa_netmask || it->ifa_addr->sa_family != AF_INET ||
            !WDSameBytes(it->ifa_name, "en0") || !(it->ifa_flags & IFF_UP) || !(it->ifa_flags & IFF_RUNNING)) continue;
        uint32_t ip = ntohl(((struct sockaddr_in *)it->ifa_addr)->sin_addr.s_addr);
        uint32_t network = ntohl(((struct sockaddr_in *)it->ifa_netmask)->sin_addr.s_addr);
        if (!WDPrivateIPv4(ip) || !network) continue;
        *address = ip;
        *mask = network;
        found = YES;
        break;
    }
    freeifaddrs(interfaces);
    return found;
}

static size_t WDUploadLimit(NSString *name) {
    if (!name.length || [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 240 ||
        [name hasPrefix:@"."] || ![name isEqual:name.lastPathComponent] ||
        ![name isEqual:[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:"]].location != NSNotFound) return 0;
    if ([name isEqual:@"wordbook.yaml"] || [name isEqual:@"import.json"]) return 16 * WDMiB;
    if ([name isEqual:@"frequency.json"] || [name isEqual:@"coca20000.json"]) return 32 * WDMiB;
    NSString *ext = name.pathExtension.lowercaseString;
    if ([ext isEqual:@"sqlite"] || [ext isEqual:@"epub"]) return 256 * WDMiB;
    if ([ext isEqual:@"html"] || [ext isEqual:@"htm"] || [ext isEqual:@"md"]) return 8 * WDMiB;
    return 0;
}

static double WDNow(void) { return NSProcessInfo.processInfo.systemUptime; }

static BOOL WDSetNonBlockCloExec(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) return NO;
    int fdFlags = fcntl(fd, F_GETFD, 0);
    if (fdFlags < 0 || fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC) < 0) return NO;
    return YES;
}

static BOOL WDSend(int fd, NSData *data) {
    const char *p = data.bytes;
    size_t remaining = data.length;
    while (remaining) {
        ssize_t n = send(fd, p, remaining, 0);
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

static ssize_t WDRecvSome(int fd, void *buffer, size_t length) {
    ssize_t n;
    do {
        n = recv(fd, buffer, length, 0);
    } while (n < 0 && errno == EINTR);
    return n;
}

static BOOL WDWriteAll(int fd, const void *buffer, size_t length) {
    const char *p = (const char *)buffer;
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

static void WDReply(int fd, NSString *status, NSString *page) {
    NSData *body = [page dataUsingEncoding:NSUTF8StringEncoding];
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 %@\r\nConnection: close\r\nContent-Length: %lu\r\nContent-Type: text/html; charset=utf-8\r\n"
        "Cache-Control: no-store\r\nReferrer-Policy: same-origin\r\nX-Content-Type-Options: nosniff\r\n"
        "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
        "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\n\r\n",
        status, (unsigned long)body.length];
    if (WDSend(fd, [head dataUsingEncoding:NSASCIIStringEncoding]) && body.length) WDSend(fd, body);
}

// One worker per live session. cancel() only sets _cancelled, wakes poll via
// _wakePipe[1], and shuts down _client; the worker thread exclusively closes
// _listener, _client, and _wakePipe via closeAllFDs (or open/startWithError:
// before a worker is launched).
@interface WDTransferSession : NSObject {
    int _listener, _client, _wakePipe[2];
    BOOL _cancelled;
    BOOL _passwordless;
    uint32_t _address, _mask;
    NSString *_host, *_origin, *_key;
    double _expires;
    size_t _budget;
    unsigned _files;
    unsigned _failedKeyAttempts;
}
@property (nonatomic, readonly, copy, nullable) NSString *origin;
@property (nonatomic, readonly, copy, nullable) NSString *pin;
- (instancetype)initWithPasswordless:(BOOL)passwordless;
- (NSURL *)open;
- (void)run:(void (^)(NSURL *, NSString *))receive;
- (void)cancel;
- (void)closeAllFDs;
@end

@implementation WDTransferSession
- (instancetype)init {
    return [self initWithPasswordless:NO];
}

- (instancetype)initWithPasswordless:(BOOL)passwordless {
    if ((self = [super init])) {
        _listener = _client = -1;
        _wakePipe[0] = _wakePipe[1] = -1;
        _cancelled = NO;
        _passwordless = passwordless;
        _failedKeyAttempts = 0;
    }
    return self;
}

- (NSString *)origin { return _origin; }
- (NSString *)pin { return _key; }

- (void)dealloc {
    // Sole owner during dealloc; avoid @synchronized (self) on a dying object.
    if (_client >= 0) { close(_client); _client = -1; }
    if (_listener >= 0) { close(_listener); _listener = -1; }
    if (_wakePipe[0] >= 0) { close(_wakePipe[0]); _wakePipe[0] = -1; }
    if (_wakePipe[1] >= 0) { close(_wakePipe[1]); _wakePipe[1] = -1; }
}

- (void)closeAllFDs {
    @synchronized (self) {
        _cancelled = YES;
        if (_client >= 0) { close(_client); _client = -1; }
        if (_listener >= 0) { close(_listener); _listener = -1; }
        if (_wakePipe[0] >= 0) { close(_wakePipe[0]); _wakePipe[0] = -1; }
        if (_wakePipe[1] >= 0) { close(_wakePipe[1]); _wakePipe[1] = -1; }
    }
}

- (NSURL *)open {
    if (!WDWiFiAddress(&_address, &_mask)) return nil;
    unsigned index = if_nametoindex("en0");
    if (!index) return nil;
    if (pipe(_wakePipe)) {
        _wakePipe[0] = _wakePipe[1] = -1;
        return nil;
    }
    if (!WDSetNonBlockCloExec(_wakePipe[0]) || !WDSetNonBlockCloExec(_wakePipe[1])) {
        [self closeAllFDs];
        return nil;
    }
    struct sockaddr_in addr = {.sin_len = sizeof(addr), .sin_family = AF_INET};
    addr.sin_addr.s_addr = htonl(_address);
    socklen_t len = sizeof(addr);
    _listener = socket(AF_INET, SOCK_STREAM, 0);
    if (_listener < 0 || setsockopt(_listener, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index)) ||
        !WDSetNonBlockCloExec(_listener) || bind(_listener, (struct sockaddr *)&addr, len) ||
        getsockname(_listener, (struct sockaddr *)&addr, &len) || listen(_listener, 2)) {
        [self closeAllFDs];
        return nil;
    }
    char ip[INET_ADDRSTRLEN];
    if (!inet_ntop(AF_INET, &addr.sin_addr, ip, sizeof(ip))) {
        [self closeAllFDs];
        return nil;
    }
    _host = [NSString stringWithFormat:@"%s:%u", ip, (unsigned)ntohs(addr.sin_port)];
    _origin = [@"http://" stringByAppendingString:_host];
    if (_passwordless) {
        _key = nil;
    } else {
        _key = [NSString stringWithFormat:@"%04u", arc4random_uniform(10000)];
    }
    _failedKeyAttempts = 0;
    _expires = WDNow() + 600;
    _budget = 512 * WDMiB;
    return [NSURL URLWithString:_origin];
}

- (void)cancel {
    @synchronized (self) {
        _cancelled = YES;
        if (_wakePipe[1] >= 0) {
            char byte = 1;
            ssize_t n;
            do {
                n = write(_wakePipe[1], &byte, 1);
            } while (n < 0 && errno == EINTR);
            // EAGAIN/EWOULDBLOCK means the non-blocking pipe already has pending wake data.
            (void)n;
        }
        if (_client >= 0) shutdown(_client, SHUT_RDWR);
    }
}

- (BOOL)active {
    @synchronized (self) { return !_cancelled && _listener >= 0 && WDNow() < _expires; }
}

// Only generated paths under the app's temporary directory reach open(2).
- (NSURL *)receiveFile:(NSString *)name length:(size_t)length prefix:(const char *)prefix
                  size:(size_t)size from:(int)client aborted:(BOOL *)aborted {
    if (aborted) *aborted = NO;
    NSString *root = NSTemporaryDirectory();
    if (!root.length) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *stats = [fm attributesOfFileSystemForPath:root error:nil];
    if ([stats[NSFileSystemFreeSize] unsignedLongLongValue] < length + 64 * WDMiB) return nil;
    NSString *leaf = [NSString stringWithFormat:@"wdwifi-%@.%@", NSUUID.UUID.UUIDString,
                      name.pathExtension.lowercaseString];
    NSURL *file = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:leaf] isDirectory:NO];
    int fd = open(file.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return nil;
    struct timeval bodyTimeout = {.tv_sec = WDBodyTimeoutSeconds};
    if (setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &bodyTimeout, sizeof(bodyTimeout))) {
        close(fd);
        unlink(file.fileSystemRepresentation);
        if (aborted) *aborted = YES;
        return nil;
    }
    char buffer[32768];
    double deadline = WDNow() + 180;
    size_t remaining = length;
    while (remaining && [self active] && WDNow() < deadline) {
        if (!size) {
            ssize_t n = WDRecvSome(client, buffer, MIN(sizeof(buffer), remaining));
            if (n <= 0) {
                if (aborted) *aborted = YES;
                break;
            }
            prefix = buffer;
            size = (size_t)n;
        }
        if (!WDWriteAll(fd, prefix, size)) {
            if (aborted) *aborted = YES;
            break;
        }
        remaining -= size;
        size = 0;
    }
    BOOL ok = !remaining && [self active] && !fchmod(fd, 0400);
    if (close(fd) || !ok) {
        unlink(file.fileSystemRepresentation);
        if (aborted) *aborted = YES;
        return nil;
    }
    return file;
}

- (void)serve:(int)client receive:(void (^)(NSURL *, NSString *))receive {
    int yes = 1;
    struct timeval headerTimeout = {.tv_sec = WDHeaderTimeoutSeconds};
    struct timeval sendTimeout = {.tv_sec = WDSendTimeoutSeconds};
    if (fcntl(client, F_SETFL, 0) ||
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) ||
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &headerTimeout, sizeof(headerTimeout)) ||
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, sizeof(sendTimeout))) return;
    char header[WDHeaderCap];
    size_t used = 0, scan = 0;
    double deadline = WDNow() + 8;
    while (used < sizeof(header) && [self active] && WDNow() < deadline) {
        ssize_t n = WDRecvSome(client, header + used, sizeof(header) - used);
        if (n <= 0) return;
        used += (size_t)n;
        while (scan + 3 < used) {
            if (header[scan] == '\r' && header[scan+1] == '\n') {
                if (header[scan+2] == '\r' && header[scan+3] == '\n') {
                    header[scan] = 0;
                    size_t size = used - (scan + 4), length = 0;
                    char *encoded = NULL;
                    int type = WDRequest(header, _host.UTF8String, _origin.UTF8String, _key.UTF8String,
                                         _passwordless, &encoded, &length);
                    if (type == WDGetPage && !size) { WDReply(client, @"200 OK", WDTransferPage(_passwordless)); return; }
                    if (type == WDReqAuthFailed) {
                        _failedKeyAttempts++;
                        if (_failedKeyAttempts >= WDMaxFailedKeyAttempts) {
                            WDReply(client, @"403 Forbidden", nil);
                            [self cancel];
                        } else {
                            WDReply(client, @"401 Unauthorized", nil);
                        }
                        return;
                    }
                    if (type == WDPostFile) _failedKeyAttempts = 0;
                    NSString *name = encoded ? [NSString stringWithUTF8String:encoded].stringByRemovingPercentEncoding : nil;
                    if (type != WDPostFile || size > length || length > _budget || length > WDUploadLimit(name)) {
                        WDReply(client, @"400 Bad Request", nil); return;
                    }
                    BOOL aborted = NO;
                    NSURL *file = [self receiveFile:name length:length prefix:header+scan+4 size:size from:client aborted:&aborted];
                    if (!file) {
                        if (!aborted && [self active]) WDReply(client, @"400 Bad Request", nil);
                        return;
                    }
                    _budget -= length;
                    _files++;
                    receive(file, name);
                    WDReply(client, @"202 Accepted", nil);
                    return;
                }
                scan += 2;
            } else {
                if (header[scan] < 32 || header[scan] > 126) return;
                scan++;
            }
        }
    }
    if (used == sizeof(header) && [self active]) {
        WDReply(client, @"431 Request Header Fields Too Large", nil);
    }
}

- (void)run:(void (^)(NSURL *, NSString *))receive {
    while ([self active] && _files < 10 && _budget) @autoreleasepool {
        int listener, wakeRead;
        @synchronized (self) {
            if (_cancelled || _listener < 0 || _wakePipe[0] < 0) break;
            listener = _listener;
            wakeRead = _wakePipe[0];
        }
        struct pollfd waiting[2] = {
            {.fd = listener, .events = POLLIN},
            {.fd = wakeRead, .events = POLLIN},
        };
        int ready = poll(waiting, 2, 250);
        if (ready == 0) continue;
        if (ready < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (waiting[1].revents) break;
        if (!(waiting[0].revents & POLLIN)) {
            if (waiting[0].revents & (POLLERR | POLLHUP | POLLNVAL)) break;
            continue;
        }
        struct sockaddr_in peer;
        socklen_t size = sizeof(peer);
        int client;
        @synchronized (self) {
            if (_cancelled || _listener < 0) break;
            _client = client = accept(listener, (struct sockaddr *)&peer, &size);
        }
        if (client < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR || errno == ECONNABORTED) continue;
            break;
        }
        uint32_t ip = ntohl(peer.sin_addr.s_addr), current = 0, mask = 0;
        BOOL valid = WDWiFiAddress(&current, &mask) && current == _address && mask == _mask;
        if (valid && WDPrivateIPv4(ip) && (ip & mask) == (_address & mask)) [self serve:client receive:receive];
        @synchronized (self) { close(client); _client = -1; }
        if (!valid) break;
    }
    [self closeAllFDs];
}
@end

@interface WDWiFiTransferServer ()
@property (nonatomic, readwrite, copy, nullable) NSString *sessionPIN;
@property (nonatomic, readwrite, copy, nullable) NSString *serverAddress;
@end

@implementation WDWiFiTransferServer {
    WDTransferSession *_session;
}
- (nullable NSURL *)startWithError:(NSError **)error {
    [self stop];
    WDTransferSession *session = [[WDTransferSession alloc] initWithPasswordless:self.passwordless];
    NSURL *url = self.onUpload && UIApplication.sharedApplication.applicationState == UIApplicationStateActive ?
        [session open] : nil;
    if (!url) {
        [session closeAllFDs];
        if (error) *error = [NSError errorWithDomain:@"WordDrizzle.WiFi" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"请连接可信的家庭 Wi-Fi 后重新开启传输。"}];
        return nil;
    }
    _session = session;
    self.serverAddress = session.origin;
    self.sessionPIN = session.pin;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(background:)
        name:UIApplicationWillResignActiveNotification object:nil];
    __weak WDWiFiTransferServer *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [session run:^(NSURL *file, NSString *name) {
            dispatch_async(dispatch_get_main_queue(), ^{
                WDWiFiTransferServer *server = weakSelf;
                if (server && server->_session == session && server.onUpload &&
                    UIApplication.sharedApplication.applicationState == UIApplicationStateActive)
                    server.onUpload(file, name);
                else unlink(file.fileSystemRepresentation);
            });
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            WDWiFiTransferServer *server = weakSelf;
            if (server && server->_session == session) [server stop];
        });
    });
    return url;
}
- (void)background:(NSNotification *)note { [self stop]; }
- (void)stop {
    if (!_session) return;
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
    [_session cancel];
    _session = nil;
    self.serverAddress = nil;
    self.sessionPIN = nil;
    if (self.onStop) self.onStop();
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_session cancel];
}
@end
