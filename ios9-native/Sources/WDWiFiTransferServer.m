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

// Only a fixed, self-contained page is served. The fragment never appears in
// the HTTP request target; no file or metadata can be read from the device.
static NSString *WDTransferPage(void) {
    return @"<!doctype html><html lang=zh><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>"
    "<title>WordDrizzle 传书</title><style>body{font:17px/1.7 system-ui,sans-serif;margin:10vh auto;padding:1em;max-width:34em;"
    "background:#f9f6ef;color:#243637}label{display:block;border:2px dashed #337567;border-radius:16px;padding:3em 1em;"
    "text-align:center;cursor:pointer;background:white}input{display:block;margin:1em auto;max-width:100%}</style>"
    "<h1>WordDrizzle · Wi-Fi 传书</h1><p>仅限可信 Wi-Fi，传输未加密。请保持 iPad 设置页打开。</p>"
    "<label>把文件拖到这里，或点选文件<input type=file multiple id=f accept='.epub,.html,.htm,.md,.sqlite,.yaml,.json'></label>"
    "<p>EPUB、HTML、MD、WDDI 词典（.sqlite）。wordbook.yaml 和 import.json 需在 iPad 确认。私密地址 10 分钟有效，请在设置页查看结果。</p>"
    "<div id=s role=status></div><script>"
    "var key=location.hash.slice(1),f=document.getElementById('f'),s=document.getElementById('s'),q=[],busy=false;"
    "if(key)history.replaceState(null,'','/');else s.textContent='请重新输入 iPad 上的完整地址（含 # 后的口令）。';"
    "function next(){if(busy||!q.length)return;busy=true;var file=q.shift(),x=new XMLHttpRequest(),p=document.createElement('p');"
    "s.appendChild(p);function show(t){p.textContent=file.name+'：'+t}show('发送中');"
    "x.open('POST','/upload');x.setRequestHeader('X-WD-Key',key);x.setRequestHeader('X-WD-Name',encodeURIComponent(file.name));"
    "x.setRequestHeader('Content-Type','application/octet-stream');x.timeout=185000;"
    "x.upload.onprogress=function(e){if(e.total)show(Math.floor(100*e.loaded/e.total)+'%')};"
    "x.onloadend=function(){show(x.status===202?'已送达，请在 iPad 确认结果':'未送达，请检查地址、文件或重新开启传输');busy=false;next()};x.send(file)}"
    "function add(files){if(!key)return;for(var i=0;i<files.length;i++)q.push(files[i]);next()}"
    "f.onchange=function(){add(f.files);f.value=''};window.ondragover=function(e){e.preventDefault()};"
    "window.ondrop=function(e){e.preventDefault();add(e.dataTransfer.files)};</script></html>";
}

enum { WDHeaderCap = 8192, WDMiB = 1024 * 1024, WDGetPage = 1, WDPostFile = 2 };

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
                     char **name, size_t *length) {
    char *line = strstr(header, "\r\n");
    if (!line) return 0;
    *line = 0;
    int page = WDSameBytes(header, "GET / HTTP/1.1");
    if (!page && !WDSameBytes(header, "POST /upload HTTP/1.1")) return 0;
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
        if (p == field || *p != ':' || ++count > 64) return 0;
        *p++ = 0;
        while (*p == ' ') p++;
        if (!strcasecmp(field, "Transfer-Encoding") || !strcasecmp(field, "Content-Encoding") ||
            !strcasecmp(field, "Expect") || !strcasecmp(field, "Upgrade")) return 0;
        for (int i = 0; i < 6; i++) {
            if (strcasecmp(fields[i], field)) continue;
            if (values[i] || !*p) return 0;
            values[i] = p;
        }
    }
    if (!values[0] || !WDSameBytes(values[0], host)) return 0;
    if (page) return values[4] ? 0 : WDGetPage;
    for (int i = 1; i < 6; i++) if (!values[i]) return 0;
    if (!WDSameBytes(values[1], origin) || !WDSameBytes(values[2], key) || strlen(values[3]) > 768 ||
        !WDSameBytes(values[5], "application/octet-stream")) return 0;
    size_t bytes = 0;
    for (char *p = values[4]; *p; p++) {
        if (*p < '0' || *p > '9') return 0;
        bytes = bytes * 10 + (size_t)(*p - '0');
        if (bytes > 256 * WDMiB) return 0;
    }
    if (!bytes) return 0;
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
    NSString *ext = name.pathExtension.lowercaseString;
    if ([ext isEqual:@"sqlite"] || [ext isEqual:@"epub"]) return 256 * WDMiB;
    if ([ext isEqual:@"html"] || [ext isEqual:@"htm"] || [ext isEqual:@"md"]) return 8 * WDMiB;
    return 0;
}

static double WDNow(void) { return NSProcessInfo.processInfo.systemUptime; }

static BOOL WDSend(int fd, NSData *data) {
    const char *p = data.bytes;
    size_t remaining = data.length;
    while (remaining) {
        ssize_t n = send(fd, p, remaining, 0);
        if (n <= 0) return NO;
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

// One worker per live session. Only stop crosses threads: close the listener
// immediately and interrupt recv/send; the worker owns final close of client.
@interface WDTransferSession : NSObject {
    int _listener, _client;
    uint32_t _address, _mask;
    NSString *_host, *_origin, *_key;
    double _expires;
    size_t _budget;
    unsigned _files;
}
- (NSURL *)open;
- (void)run:(void (^)(NSURL *, NSString *))receive;
- (void)cancel;
@end

@implementation WDTransferSession
- (instancetype)init {
    if ((self = [super init])) _listener = _client = -1;
    return self;
}

- (NSURL *)open {
    if (!WDWiFiAddress(&_address, &_mask)) return nil;
    unsigned index = if_nametoindex("en0");
    if (!index) return nil;
    struct sockaddr_in addr = {.sin_len = sizeof(addr), .sin_family = AF_INET};
    addr.sin_addr.s_addr = htonl(_address);
    socklen_t len = sizeof(addr);
    _listener = socket(AF_INET, SOCK_STREAM, 0);
    if (_listener < 0 || setsockopt(_listener, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index)) ||
        fcntl(_listener, F_SETFL, O_NONBLOCK) || bind(_listener, (struct sockaddr *)&addr, len) ||
        getsockname(_listener, (struct sockaddr *)&addr, &len) || listen(_listener, 2)) {
        [self cancel];
        return nil;
    }
    char ip[INET_ADDRSTRLEN];
    if (!inet_ntop(AF_INET, &addr.sin_addr, ip, sizeof(ip))) { [self cancel]; return nil; }
    _host = [NSString stringWithFormat:@"%s:%u", ip, (unsigned)ntohs(addr.sin_port)];
    _origin = [@"http://" stringByAppendingString:_host];
    unsigned char random[16];
    arc4random_buf(random, sizeof(random));
    NSString *b64 = [[NSData dataWithBytes:random length:sizeof(random)] base64EncodedStringWithOptions:0];
    _key = [[[b64 stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
             stringByReplacingOccurrencesOfString:@"/" withString:@"_"] substringToIndex:22];
    _expires = WDNow() + 600;
    _budget = 512 * WDMiB;
    return [NSURL URLWithString:[NSString stringWithFormat:@"%@/#%@", _origin, _key]];
}

- (void)cancel {
    @synchronized (self) {
        if (_listener >= 0) { close(_listener); _listener = -1; }
        if (_client >= 0) shutdown(_client, SHUT_RDWR);
    }
}

- (BOOL)active {
    @synchronized (self) { return _listener >= 0 && WDNow() < _expires; }
}

// Only generated paths under the app's temporary directory reach open(2).
- (NSURL *)receiveFile:(NSString *)name length:(size_t)length prefix:(const char *)prefix
                  size:(size_t)size from:(int)client {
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
    char buffer[32768];
    double deadline = WDNow() + 180;
    size_t remaining = length;
    while (remaining && [self active] && WDNow() < deadline) {
        if (!size) {
            ssize_t n = recv(client, buffer, MIN(sizeof(buffer), remaining), 0);
            if (n <= 0) break;
            prefix = buffer;
            size = (size_t)n;
        }
        ssize_t written = write(fd, prefix, size);
        if (written <= 0) break;
        remaining -= (size_t)written;
        size -= (size_t)written;
        prefix += written;
    }
    BOOL ok = !remaining && [self active] && !fchmod(fd, 0400);
    if (close(fd) || !ok) { unlink(file.fileSystemRepresentation); return nil; }
    return file;
}

- (void)serve:(int)client receive:(void (^)(NSURL *, NSString *))receive {
    int yes = 1;
    struct timeval timeout = {.tv_sec = 5};
    if (fcntl(client, F_SETFL, 0) ||
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) ||
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout))) return;
    char header[WDHeaderCap];
    size_t used = 0, scan = 0;
    double deadline = WDNow() + 8;
    while (used < sizeof(header) && [self active] && WDNow() < deadline) {
        ssize_t n = recv(client, header + used, sizeof(header) - used, 0);
        if (n <= 0) return;
        used += (size_t)n;
        while (scan + 3 < used) {
            if (header[scan] == '\r' && header[scan+1] == '\n') {
                if (header[scan+2] == '\r' && header[scan+3] == '\n') {
                    header[scan] = 0;
                    size_t size = used - (scan + 4), length = 0;
                    char *encoded = NULL;
                    int type = WDRequest(header, _host.UTF8String, _origin.UTF8String, _key.UTF8String, &encoded, &length);
                    if (type == WDGetPage && !size) { WDReply(client, @"200 OK", WDTransferPage()); return; }
                    NSString *name = encoded ? [NSString stringWithUTF8String:encoded].stringByRemovingPercentEncoding : nil;
                    if (type != WDPostFile || size > length || length > _budget || length > WDUploadLimit(name)) {
                        WDReply(client, @"400 Bad Request", nil); return;
                    }
                    NSURL *file = [self receiveFile:name length:length prefix:header+scan+4 size:size from:client];
                    if (!file) { WDReply(client, @"400 Bad Request", nil); return; }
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
}

- (void)run:(void (^)(NSURL *, NSString *))receive {
    while ([self active] && _files < 10 && _budget) @autoreleasepool {
        int listener;
        @synchronized (self) { listener = _listener; }
        struct pollfd waiting = {.fd = listener, .events = POLLIN};
        int ready = poll(&waiting, 1, 250);
        if (!ready || (ready < 0 && errno == EINTR)) continue;
        if (ready < 0 || !(waiting.revents & POLLIN)) break;
        struct sockaddr_in peer;
        socklen_t size = sizeof(peer);
        int client;
        @synchronized (self) {
            if (_listener < 0) break;
            _client = client = accept(listener, (struct sockaddr *)&peer, &size);
        }
        if (client < 0) {
            if (errno == EAGAIN || errno == EINTR || errno == ECONNABORTED) continue;
            break;
        }
        uint32_t ip = ntohl(peer.sin_addr.s_addr), current = 0, mask = 0;
        BOOL valid = WDWiFiAddress(&current, &mask) && current == _address && mask == _mask;
        if (valid && WDPrivateIPv4(ip) && (ip & mask) == (_address & mask)) [self serve:client receive:receive];
        @synchronized (self) { close(client); _client = -1; }
        if (!valid) break;
    }
    [self cancel];
}
@end

@implementation WDWiFiTransferServer {
    WDTransferSession *_session;
}
- (nullable NSURL *)startWithError:(NSError **)error {
    [self stop];
    WDTransferSession *session = [[WDTransferSession alloc] init];
    NSURL *url = self.onUpload && UIApplication.sharedApplication.applicationState == UIApplicationStateActive ?
        [session open] : nil;
    if (!url) {
        [session cancel];
        if (error) *error = [NSError errorWithDomain:@"WordDrizzle.WiFi" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"请连接可信的家庭 Wi-Fi 后重新开启传输。"}];
        return nil;
    }
    _session = session;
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
    if (self.onStop) self.onStop();
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_session cancel];
}
@end
