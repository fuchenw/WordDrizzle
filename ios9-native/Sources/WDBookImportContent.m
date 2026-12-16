#import "WDBookImportContent.h"
#import "WDZipArchive.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSData *WDReadPlain(NSURL *url) {
    const char *name = url.path.fileSystemRepresentation;
    if (!name) return nil;
    int fd = open(name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    struct stat st;
    BOOL ok = fstat(fd,&st) == 0 && S_ISREG(st.st_mode) && st.st_nlink == 1 &&
              st.st_size > 0 && st.st_size <= 16*1024*1024;
    NSMutableData *data = ok ? [NSMutableData dataWithLength:(NSUInteger)st.st_size] : nil;
    NSUInteger n = 0;
    while (n < data.length) {
        ssize_t bytes = read(fd,(uint8_t *)data.mutableBytes+n,data.length-n);
        if (bytes <= 0) break;
        n += bytes;
    }
    close(fd);
    return n == data.length ? data : nil;
}

static NSString *WDDecode(NSData *data) {
    if (!data.length) return nil;
    const uint8_t *b = data.bytes;
    BOOL utf16 = data.length >= 2 && ((b[0] == 0xff && b[1] == 0xfe) || (b[0] == 0xfe && b[1] == 0xff));
    NSString *s = [[NSString alloc] initWithData:data encoding:utf16 ? NSUTF16StringEncoding : NSUTF8StringEncoding];
    if ([s hasPrefix:@"\ufeff"]) s = [s substringFromIndex:1];
    if (!s.length || [s rangeOfString:@"\0"].location != NSNotFound) return nil;
    return s;
}

static NSString *WDClean(NSString *s) {
    // Same collapse, ECMAScript trim and NFC order as prepare-native-db.mjs.
    NSString *flat = [s stringByReplacingOccurrencesOfString:@"[\\t\\r\\n\\f \u00a0]+" withString:@" "
        options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
    NSCharacterSet *space = [NSCharacterSet characterSetWithCharactersInString:
        @"\t\n\v\f\r \u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"];
    return [[flat stringByTrimmingCharactersInSet:space] precomposedStringWithCanonicalMapping];
}

static NSString *WDMember(NSString *base, NSString *href) {
    if (!href.length || href.length > 4096) return nil;
    NSString *s = [href stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSRange end = [s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    if (end.location != NSNotFound) s = [s substringToIndex:end.location];
    s = s.stringByRemovingPercentEncoding;
    if (!s.length || [s hasPrefix:@"/"] || [s containsString:@":"] || [s containsString:@"\\"] ||
        [s rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    if (base.length) {
        [parts addObjectsFromArray:[base componentsSeparatedByString:@"/"]];
        [parts removeLastObject];
    }
    for (NSString *part in [s componentsSeparatedByString:@"/"]) {
        if (!part.length || [part isEqual:@"."]) continue;
        if ([part isEqual:@".."]) {
            if (!parts.count) return nil;
            [parts removeLastObject];
        } else [parts addObject:part];
    }
    return parts.count ? [parts componentsJoinedByString:@"/"] : nil;
}

static BOOL WDToken(NSString *list, NSString *word) {
    return [[list componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] containsObject:word];
}

static BOOL WDParse(NSData *data, id<NSXMLParserDelegate> delegate) {
    NSString *xml = WDDecode(data);
    if (!xml) return NO;
    // Discard only a simple external doctype. Never parse a custom DTD or
    // resolve an external entity, including through a second XML encoding.
    NSRange dtd = [xml rangeOfString:@"<!DOCTYPE" options:NSCaseInsensitiveSearch];
    if (dtd.location != NSNotFound) {
        NSRange rest = NSMakeRange(dtd.location, xml.length - dtd.location);
        NSRange end = [xml rangeOfString:@">" options:0 range:rest];
        if (end.location == NSNotFound || end.location - dtd.location > 2048) return NO;
        NSRange whole = NSMakeRange(dtd.location, NSMaxRange(end) - dtd.location);
        if ([xml rangeOfString:@"[" options:0 range:whole].location != NSNotFound) return NO;
        xml = [xml stringByReplacingCharactersInRange:whole withString:@""];
    }
    if ([xml rangeOfString:@"<!DOCTYPE" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [xml rangeOfString:@"<!ENTITY" options:NSCaseInsensitiveSearch].location != NSNotFound) return NO;
    if ([xml hasPrefix:@"<?xml "]) {
        NSRange end = [xml rangeOfString:@"?>"];
        if (end.location == NSNotFound || end.location > 1024) return NO;
        xml = [xml substringFromIndex:NSMaxRange(end)];
    }
    xml = [xml stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@"&#160;"];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:[xml dataUsingEncoding:NSUTF8StringEncoding]];
    parser.shouldResolveExternalEntities = NO;
    parser.externalEntityResolvingPolicy = NSXMLParserResolveExternalEntitiesNever;
    parser.delegate = delegate;
    return [parser parse] && !parser.parserError;
}

static NSString *WDLocal(NSString *name) {
    return [name componentsSeparatedByString:@":"].lastObject.lowercaseString;
}

// Only package metadata and navigation use a small bounded tree. Chapter markup
// is consumed as events and does not build a DOM or load external resources.
@interface WDIndexNode : NSObject <NSXMLParserDelegate>
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) NSDictionary *attr;
@property(nonatomic, strong) NSMutableArray *children;
@property(nonatomic, weak) WDIndexNode *parent;
@property(nonatomic, strong) WDIndexNode *current;
@property(nonatomic) NSUInteger depth, count;
@end

@implementation WDIndexNode
+ (instancetype)read:(WDZipArchive *)zip path:(NSString *)path {
    if (!path.length) return nil;
    WDIndexNode *doc = [self new];
    doc.children = [NSMutableArray array];
    BOOL ok = WDParse([zip dataForEntry:path maximumBytes:2*1024*1024 error:NULL], doc);
    doc.current = nil;
    return ok ? doc.children.firstObject : nil;
}
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)ns
  qualifiedName:(NSString *)q attributes:(NSDictionary *)attrs {
    if (++_depth > 96 || ++_count > 32000) { [parser abortParsing]; return; }
    WDIndexNode *node = [WDIndexNode new];
    node.name = WDLocal(name);
    node.attr = attrs;
    node.children = [NSMutableArray array];
    node.parent = _current ?: self;
    [node.parent.children addObject:node];
    self.current = node;
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)name namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
    --_depth;
    self.current = _depth ? _current.parent : nil;
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)s {
    if (!_current) return;
    if (++_count > 32000) { [parser abortParsing]; return; }
    [_current.children addObject:s];
}
- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)data {
    [self parser:parser foundCharacters:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @""];
}
- (NSArray *)nodes:(NSString *)name recursive:(BOOL)recursive {
    NSMutableArray *out = [NSMutableArray array];
    for (id child in _children) if ([child isKindOfClass:WDIndexNode.class]) {
        if ([[child name] isEqual:name]) [out addObject:child];
        if (recursive) [out addObjectsFromArray:[child nodes:name recursive:YES]];
    }
    return out;
}
- (WDIndexNode *)child:(NSString *)name { return [self nodes:name recursive:NO].firstObject; }
- (void)appendTo:(NSMutableString *)text {
    for (id child in _children) {
        if ([child isKindOfClass:NSString.class]) [text appendString:child];
        else [child appendTo:text];
    }
}
- (NSString *)label {
    NSMutableString *s = [NSMutableString string];
    [self appendTo:s];
    return WDClean(s);
}
@end

static void WDTitles(WDZipArchive *zip, NSString *path, BOOL ncx, NSMutableDictionary *labels) {
    WDIndexNode *doc = [WDIndexNode read:zip path:path], *section = nil;
    if (ncx) section = [doc child:@"navmap"];
    else for (WDIndexNode *nav in [doc nodes:@"nav" recursive:YES]) {
        NSString *type = [nav.attr[@"epub:type"] length] ? nav.attr[@"epub:type"] : nav.attr[@"role"];
        if (WDToken(type, @"toc") || WDToken(type, @"doc-toc")) { section = nav; break; }
        if (!type.length && !section) section = nav;
    }
    for (WDIndexNode *entry in [section nodes:ncx ? @"navpoint" : @"a" recursive:YES]) {
        NSString *href = ncx ? [entry child:@"content"].attr[@"src"] : entry.attr[@"href"];
        NSString *key = WDMember(path, href);
        if (!key || labels[key]) continue;
        NSString *text = ncx ? [entry child:@"navlabel"].label : entry.label;
        if (text.length) labels[key] = text;
    }
}

@implementation WDImportChapter
- (instancetype)init {
    if ((self = [super init])) {
        _paragraphs = [NSMutableArray array];
        _images = [NSMutableArray array];
    }
    return self;
}
@end

@interface WDTextEvents : NSObject <NSXMLParserDelegate>
@property(nonatomic, copy) NSString *base;
@property(nonatomic, strong) WDImportChapter *chapter;
@property(nonatomic, strong) NSMutableString *pending, *heading, *docTitle;
@property(nonatomic, strong) NSMutableArray *pendingImages;
@property(nonatomic) NSUInteger depth, hidden, headingDepth, titleDepth, length, budget, events;
@property(nonatomic) BOOL body, sawBody, bad;
@end

@implementation WDTextEvents
- (instancetype)init {
    if ((self = [super init])) {
        _chapter = [WDImportChapter new];
        _pending = [NSMutableString string]; _pendingImages = [NSMutableArray array];
    }
    return self;
}
- (void)flush {
    if (_bad || (!_pending.length && !_pendingImages.count)) return;
    NSString *s = WDClean(_pending);
    NSUInteger start = _length + (_length != 0);
    if (s.length) {
        if (_chapter.paragraphs.count >= 100000 || start + s.length > 4000000) { _bad = YES; return; }
        [_chapter.paragraphs addObject:s];
        _length = start + s.length;
    }
    for (NSDictionary *pair in _pendingImages) {
        NSUInteger end = [pair[@"offset"] unsignedIntegerValue];
        if ((_budget += end) > 16000000 || _chapter.images.count >= 2048) { _bad = YES; return; }
        NSString *prefix = [[_pending substringToIndex:end] stringByAppendingString:@"!"];
        NSUInteger anchor = s.length ? start + MIN(s.length, WDClean(prefix).length - 1) : start;
        [_chapter.images addObject:@{@"ref":pair[@"ref"], @"offset":@(anchor)}];
    }
    [_pendingImages removeAllObjects];
    [_pending setString:@""];
}
- (void)image:(NSString *)ref {
    if (!ref.length || _bad) return;
    NSString *key = [ref hasPrefix:@"data:image/"] ? ref : (_base.length ? WDMember(_base, ref) : nil);
    if (!key) return; // Never dereference local disk paths or network URLs.
    if (_pendingImages.count >= 2048) { _bad = YES; return; }
    [_pendingImages addObject:@{@"ref":key, @"offset":@(_pending.length)}];
}
- (BOOL)block:(NSString *)name {
    return [@[@"p",@"div",@"li",@"h1",@"h2",@"h3",@"h4",@"h5",@"h6",@"br",@"blockquote",
              @"tr",@"section",@"pre",@"article",@"aside",@"dt",@"dd",@"figcaption",@"hr"] containsObject:name];
}
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)element namespaceURI:(NSString *)ns
 qualifiedName:(NSString *)q attributes:(NSDictionary *)attrs {
    [self start:element attributes:attrs];
    if (_bad) [parser abortParsing];
}
- (void)start:(NSString *)element attributes:(NSDictionary *)attrs {
    if (++_depth > 256 || ++_events > 250000 || _bad) { _bad = YES; return; }
    NSString *name = WDLocal(element);
    if (_hidden) return;
    if ([name isEqual:@"body"]) { _body = _sawBody = YES; return; }
    if ([name isEqual:@"title"] && !_body && !_docTitle) { _docTitle = [NSMutableString string]; _titleDepth = _depth; }
    if (!_body) return;
    NSString *css = attrs[@"style"];
    if (attrs[@"hidden"] || [attrs[@"aria-hidden"] isEqual:@"true"] ||
        (css.length && [css rangeOfString:@"(?:^|;)\\s*(?:display\\s*:\\s*none|visibility\\s*:\\s*hidden)\\s*(?:!important\\s*)?(?:;|$)"
             options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound) ||
        [@[@"script",@"style",@"rt",@"rp",@"svg",@"iframe",@"object",@"noscript",@"audio",@"video",@"template",@"head"] containsObject:name]) {
        _hidden = _depth; return;
    }
    if ([self block:name]) [self flush];
    if (!_chapter.title.length && !_headingDepth && [@[@"h1",@"h2",@"h3"] containsObject:name]) {
        _headingDepth = _depth; _heading = [NSMutableString string];
    }
    if ([name isEqual:@"img"]) [self image:attrs[@"src"]];
    if ([name isEqual:@"image"]) [self image:attrs[@"xlink:href"] ?: attrs[@"href"]];
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)s {
    [self text:s];
    if (_bad) [parser abortParsing];
}
- (void)text:(NSString *)s {
    if (_hidden || _bad) return;
    if (_titleDepth && _docTitle.length < 1024) [_docTitle appendString:s];
    if (!_body) return;
    if (_headingDepth && _heading.length < 1024) [_heading appendString:s];
    [_pending appendString:s];
    if (_pending.length > 4000000) { _bad = YES; }
}
- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)data {
    [self parser:parser foundCharacters:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @""];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)element namespaceURI:(NSString *)ns qualifiedName:(NSString *)q {
    [self end:element];
}
- (void)end:(NSString *)element {
    if (!_depth) { _bad = YES; return; }
    NSString *name = WDLocal(element);
    if (!_hidden && _body && ([self block:name] || [name isEqual:@"body"])) [self flush];
    if (_depth == _hidden) _hidden = 0;
    if (_depth == _headingDepth) { _chapter.title = WDClean(_heading); _headingDepth = 0; }
    if (_depth == _titleDepth) _titleDepth = 0;
    if ([name isEqual:@"body"]) _body = NO;
    --_depth;
}
- (WDImportChapter *)finish {
    [self flush];
    if (_bad || !_sawBody) return nil;
    if (!_chapter.title.length) _chapter.title = WDClean(_docTitle);
    return _chapter;
}
@end

// Plain HTML is often not XML. Tokenize as inert text, never through a web view.
// Strings have already passed strict Unicode decoding. Ignore unknown entities.
NSString *WDDecodeHTMLEntities(NSString *s) {
    if (![s containsString:@"&"]) return s;
    NSDictionary *known = @{@"amp":@"&", @"lt":@"<", @"gt":@">", @"apos":@"'", @"quot":@"\"", @"nbsp":@" ",
        @"ndash":@"–", @"mdash":@"—", @"lsquo":@"‘", @"rsquo":@"’", @"ldquo":@"“", @"rdquo":@"”", @"hellip":@"…"};
    NSMutableString *out = [NSMutableString string];
    NSUInteger start = 0;
    while (start < s.length) {
        NSRange amp = [s rangeOfString:@"&" options:0 range:NSMakeRange(start,s.length-start)];
        if (amp.location == NSNotFound) { [out appendString:[s substringFromIndex:start]]; break; }
        [out appendString:[s substringWithRange:NSMakeRange(start,amp.location-start)]];
        start = NSMaxRange(amp);
        NSRange semi = [s rangeOfString:@";" options:0 range:NSMakeRange(start, MIN(12, s.length-start))];
        if (semi.location == NSNotFound) { [out appendString:@"&"]; continue; }
        NSString *key = [s substringWithRange:NSMakeRange(start,semi.location-start)];
        NSString *value = known[key];
        if (!value && [key hasPrefix:@"#"]) {
            BOOL hex = [key.lowercaseString hasPrefix:@"#x"];
            NSScanner *scan = [NSScanner scannerWithString:[key substringFromIndex:hex ? 2 : 1]];
            unsigned int n = 0; int decimal = 0;
            BOOL ok = hex ? [scan scanHexInt:&n] : [scan scanInt:&decimal];
            if (!hex) n = (unsigned int)decimal;
            if (ok && scan.isAtEnd && n && n <= 0x10ffff && (n < 0xd800 || n > 0xdfff)) {
                value = [[NSString alloc] initWithBytes:&n length:4 encoding:NSUTF32LittleEndianStringEncoding];
            }
        }
        [out appendString:value ?: @"&"];
        if (value) start = NSMaxRange(semi);
    }
    return out;
}

static WDImportChapter *WDHTML(NSString *s) {
    WDTextEvents *events = [WDTextEvents new];
    events.body = events.sawBody = YES;
    NSMutableArray *open = [NSMutableArray array];
    NSCharacterSet *word = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:-"];
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (NSUInteger i = 0; i < s.length && !events.bad;) @autoreleasepool {
        NSRange tag = [s rangeOfString:@"<" options:0 range:NSMakeRange(i, s.length-i)];
        NSUInteger stop = tag.location == NSNotFound ? s.length : tag.location;
        if (stop > i) [events text:WDDecodeHTMLEntities([s substringWithRange:NSMakeRange(i,stop-i)])];
        if (stop == s.length) break;
        i = stop+1;
        if (i+3 <= s.length && [[s substringWithRange:NSMakeRange(i,3)] isEqual:@"!--"]) {
            NSRange end = [s rangeOfString:@"-->" options:0 range:NSMakeRange(i+3,s.length-i-3)];
            if (end.location == NSNotFound) break;
            i = NSMaxRange(end); continue;
        }
        BOOL closing = i < s.length && [s characterAtIndex:i] == '/';
        if (closing) ++i;
        NSUInteger a = i;
        while (i < s.length && [word characterIsMember:[s characterAtIndex:i]]) ++i;
        if (a == i && (i == s.length || ([s characterAtIndex:i] != '!' && [s characterAtIndex:i] != '?'))) {
            [events text:@"<"]; continue;
        }
        NSString *name = [s substringWithRange:NSMakeRange(a,i-a)].lowercaseString;
        NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
        BOOL single = NO;
        while (i < s.length && [s characterAtIndex:i] != '>') {
            if ([s characterAtIndex:i] == '/') { single = YES; ++i; continue; }
            if (![word characterIsMember:[s characterAtIndex:i]]) { ++i; continue; }
            NSUInteger x = i;
            while (i < s.length && [word characterIsMember:[s characterAtIndex:i]]) ++i;
            NSString *key = [s substringWithRange:NSMakeRange(x,i-x)].lowercaseString;
            while (i < s.length && [space characterIsMember:[s characterAtIndex:i]]) ++i;
            NSString *value = @"";
            if (i < s.length && [s characterAtIndex:i] == '=') {
                ++i;
                while (i < s.length && [space characterIsMember:[s characterAtIndex:i]]) ++i;
                unichar quote = i < s.length ? [s characterAtIndex:i] : 0;
                if (quote == '\'' || quote == '"') ++i; else quote = 0;
                x = i;
                while (i < s.length) {
                    unichar c = [s characterAtIndex:i];
                    if (quote ? c == quote : c == '>' || [space characterIsMember:c]) break;
                    ++i;
                }
                value = [s substringWithRange:NSMakeRange(x,i-x)];
                if (quote && i < s.length) ++i;
            }
            if (attrs.count >= 128) return nil;
            attrs[key] = WDDecodeHTMLEntities(value);
        }
        ++i;
        if (!name.length) continue;
        if (closing) {
            if (![open containsObject:name]) continue;
            while (open.count) {
                NSString *last = open.lastObject;
                [events end:last];
                [open removeLastObject];
                if ([last isEqual:name]) break;
            }
            continue;
        }
        if ([name isEqual:@"p"] && [open.lastObject isEqual:name]) {
            [events end:name]; [open removeLastObject];
        }
        [events start:name attributes:attrs];
        if (single || [@[@"img",@"br",@"hr",@"input",@"area",@"meta",@"source",@"param",@"base",@"link",@"wbr",@"col",@"embed",@"track"] containsObject:name])
            [events end:name];
        else {
            [open addObject:name];
            if ([name isEqual:@"script"] || [name isEqual:@"style"]) {
                if (i > s.length) break;
                NSRange end = [s rangeOfString:[@"</" stringByAppendingString:name]
                    options:NSCaseInsensitiveSearch range:NSMakeRange(i,s.length-i)];
                if (end.location == NSNotFound) break;
                i = end.location;
            }
        }
    }
    return [events finish];
}

static NSUInteger WDHeading(NSString *line) {
    NSUInteger n = 0;
    while (n < line.length && n < 6 && [line characterAtIndex:n] == '#') ++n;
    return n && n < line.length && [NSCharacterSet.whitespaceCharacterSet characterIsMember:[line characterAtIndex:n]] ? n : 0;
}

static WDImportChapter *WDMarkdown(NSString *s) {
    WDTextEvents *events = [WDTextEvents new];
    events.sawBody = events.body = YES;
    NSRegularExpression *img = [NSRegularExpression regularExpressionWithPattern:@"!\\[[^\\]\\n]{0,256}\\]\\(([^)\\n]+)\\)"
        options:0 error:NULL];
    [s enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        @autoreleasepool {
            NSString *row = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (line.length > 4000000 || events.bad) { events.bad = YES; *stop = YES; return; }
            if (!row.length) { [events flush]; return; }
            NSUInteger n = WDHeading(row);
            if (n) {
                [events flush];
                row = WDClean([row substringFromIndex:n]);
                if (!events.chapter.title.length) events.chapter.title = row;
            }
            if (events.pending.length) [events.pending appendString:@" "];
            __block NSUInteger pos = 0;
            [img enumerateMatchesInString:row options:0 range:NSMakeRange(0,row.length)
                usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *done) {
                    [events.pending appendString:[row substringWithRange:NSMakeRange(pos,match.range.location-pos)]];
                    [events image:[row substringWithRange:[match rangeAtIndex:1]]];
                    pos = NSMaxRange(match.range);
                    if (events.bad) *done = YES;
                }];
            [events text:[row substringFromIndex:pos]];
            if (n) [events flush];
        }
    }];
    return [events finish];
}

@implementation WDBookImportContent {
    WDZipArchive *_zip;
    NSArray *_spine;
    NSDictionary *_labels;
    NSString *_plain;
    BOOL _md;
    NSUInteger _textBytes;
}

- (BOOL)readPackage {
    WDIndexNode *root = [WDIndexNode read:_zip path:@"META-INF/container.xml"];
    NSString *path = WDMember(nil, [[root child:@"rootfiles"] child:@"rootfile"].attr[@"full-path"]);
    WDIndexNode *opf = [WDIndexNode read:_zip path:path];
    WDIndexNode *spine = [opf child:@"spine"], *meta = [opf child:@"metadata"];
    if (![opf.name isEqual:@"package"] || !spine) return NO;
    NSString *title = [meta child:@"title"].label;
    _title = title.length ? title : @"WordDrizzle";
    _author = [meta child:@"creator"].label ?: @"";
    NSString *coverID = nil;
    for (WDIndexNode *node in [meta nodes:@"meta" recursive:NO])
        if ([node.attr[@"name"] isEqual:@"cover"]) coverID = node.attr[@"content"];
    NSString *nav = nil, *ncx = nil;
    NSMutableDictionary *manifest = [NSMutableDictionary dictionary];
    for (WDIndexNode *node in [[opf child:@"manifest"] nodes:@"item" recursive:NO]) {
        NSString *key = node.attr[@"id"], *member = WDMember(path,node.attr[@"href"]);
        if (!key.length || manifest[key]) return NO;
        manifest[key] = node.attr;
        if (!nav && WDToken(node.attr[@"properties"],@"nav")) nav = member;
        if (!ncx && [node.attr[@"media-type"] isEqual:@"application/x-dtbncx+xml"]) ncx = member;
        if (WDToken(node.attr[@"properties"],@"cover-image")) _cover = member;
    }
    if (!_cover && coverID.length) _cover = WDMember(path,manifest[coverID][@"href"]);
    if ([spine.attr[@"toc"] length]) ncx = WDMember(path,manifest[spine.attr[@"toc"]][@"href"]) ?: ncx;
    NSMutableDictionary *labels = [NSMutableDictionary dictionary];
    if (nav) WDTitles(_zip,nav,NO,labels);
    if (ncx) WDTitles(_zip,ncx,YES,labels);
    _labels = labels;
    NSMutableArray *paths = [NSMutableArray array];
    for (WDIndexNode *ref in [spine nodes:@"itemref" recursive:NO]) {
        NSDictionary *item = manifest[ref.attr[@"idref"] ?: @""];
        NSString *mime = [item[@"media-type"] lowercaseString];
        NSString *member = WDMember(path,item[@"href"]);
        if (!member || ![_zip containsEntry:member] || paths.count >= 4096 ||
            (![mime isEqual:@"application/xhtml+xml"] && ![mime isEqual:@"text/html"])) return NO;
        [paths addObject:member];
    }
    _spine = paths;
    return paths.count != 0;
}

+ (instancetype)contentAtURL:(NSURL *)source archive:(WDZipArchive *)archive {
    WDBookImportContent *book = [self new];
    book->_zip = archive;
    if (archive) {
        @autoreleasepool { if (![book readPackage]) return nil; }
    } else {
        book->_plain = WDDecode(WDReadPlain(source));
        if (!book->_plain.length) return nil;
        book->_author = @"";
        book->_title = source.lastPathComponent.stringByDeletingPathExtension;
        if (!book->_title.length) book->_title = @"WordDrizzle";
        book->_md = [source.pathExtension.lowercaseString isEqual:@"md"];
        NSMutableArray *parts = [NSMutableArray array];
        NSString *plain = book->_plain;
        NSUInteger start = 0;
        if (book->_md) {
            for (NSUInteger i = 0; i < plain.length;) @autoreleasepool {
                NSUInteger next, end;
                [plain getLineStart:NULL end:&next contentsEnd:&end forRange:NSMakeRange(i,0)];
                if (end > i && [plain characterAtIndex:i] == '#' && i > start &&
                    WDHeading([plain substringWithRange:NSMakeRange(i,end-i)])) {
                    NSRange range = NSMakeRange(start,i-start);
                    if (WDClean([plain substringWithRange:range]).length) [parts addObject:[NSValue valueWithRange:range]];
                    if (parts.count >= 4096) return nil;
                    start = i;
                }
                if (next <= i) return nil;
                i = next;
            }
        }
        [parts addObject:[NSValue valueWithRange:NSMakeRange(start,plain.length-start)]];
        book->_spine = parts;
    }
    return book;
}
- (NSUInteger)chapterCount { return _spine.count; }
- (WDImportChapter *)chapter:(NSUInteger)index {
    if (index >= _spine.count) return nil;
    WDImportChapter *result;
    if (!_zip) {
        NSString *s = [_plain substringWithRange:[_spine[index] rangeValue]];
        result = _md ? WDMarkdown(s) : WDHTML(s);
        if (!index && result.title.length) _title = result.title;
    } else {
        NSString *path = _spine[index];
        NSData *data = [_zip dataForEntry:path maximumBytes:16*1024*1024 error:NULL];
        if (!data || (_textBytes += data.length) > 128*1024*1024) return nil;
        WDTextEvents *events = [WDTextEvents new];
        events.base = path;
        if (!WDParse(data,events)) return nil;
        result = [events finish];
        if (_labels[path]) result.title = _labels[path];
    }
    if (!result.title.length) result.title = [NSString stringWithFormat:@"Chapter %lu",(unsigned long)index+1];
    return result;
}
@end
