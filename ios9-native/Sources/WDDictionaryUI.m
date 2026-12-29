#import "WDDictionaryUI.h"
#import "WDBookImportContent.h"

@implementation WDDictionaryTabs {
    UIStackView *_row;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.accessibilityIdentifier = @"wd.lookup.dictionaries";
        self.delaysContentTouches = NO;
        _row = [[UIStackView alloc] init];
        _row.spacing = 6;
        _row.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_row];
        [NSLayoutConstraint activateConstraints:@[
            [_row.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_row.heightAnchor constraintEqualToAnchor:self.heightAnchor]
        ]];
    }
    return self;
}

- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    return [view isKindOfClass:[UIButton class]] || [super touchesShouldCancelInContentView:view];
}

- (void)displayEntries:(NSArray<NSDictionary *> *)entries target:(id)target action:(SEL)action {
    for (UIView *button in _row.arrangedSubviews) [button removeFromSuperview];
    self.hidden = !entries.count;
    [self setContentOffset:CGPointZero animated:NO];
    for (NSDictionary *entry in entries) {
        NSString *name = entry[@"dictionaryTitle"] ?: @"本书词典";
        UIButton *tab = [UIButton buttonWithType:UIButtonTypeSystem];
        tab.tag = _row.arrangedSubviews.count;
        tab.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        tab.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
        tab.layer.cornerRadius = 6;
        tab.clipsToBounds = YES;
        [tab setTitle:name forState:UIControlStateNormal];
        tab.accessibilityLabel = [@"查词来源，" stringByAppendingString:name];
        tab.accessibilityIdentifier = [NSString stringWithFormat:@"wd.lookup.dictionary.%ld", (long)tab.tag];
        [tab.widthAnchor constraintLessThanOrEqualToConstant:220].active = YES;
        [tab.widthAnchor constraintGreaterThanOrEqualToConstant:64].active = YES;
        [tab addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
        [_row addArrangedSubview:tab];
    }
}

- (void)selectTabAtIndex:(NSUInteger)index {
    for (UIButton *tab in _row.arrangedSubviews) {
        BOOL active = tab.tag == (NSInteger)index;
        tab.accessibilityTraits = UIAccessibilityTraitButton | (active ? UIAccessibilityTraitSelected : 0);
        tab.titleLabel.font = active ? [UIFont boldSystemFontOfSize:14] : [UIFont systemFontOfSize:14];
        tab.backgroundColor = active ? [self.tintColor colorWithAlphaComponent:0.18] : [self.tintColor colorWithAlphaComponent:0.04];
        tab.layer.borderWidth = active ? 1.0 : 0.5;
        tab.layer.borderColor = [self.tintColor colorWithAlphaComponent:active ? 0.50 : 0.18].CGColor;
        if (active && self.window && !CGRectIsEmpty(tab.frame))
            [self scrollRectToVisible:tab.frame animated:NO];
    }
}
@end

// This is a bounded text tokenizer, not an HTML importer. No attributes,
// links, styles, attachments or resource requests are ever constructed.
static NSUInteger WDTagEnd(NSString *text, NSUInteger at) {
    unichar quote = 0;
    for (; at < text.length; ++at) {
        unichar c = [text characterAtIndex:at];
        if (quote) { if (c == quote) quote = 0; }
        else if (c == '"' || c == '\'') quote = c;
        else if (c == '>') return at;
    }
    return NSNotFound;
}

NSAttributedString *WDStyledDefinition(NSString *text, BOOL markup, UIColor *ink, UIColor *accent) {
    return WDStyledDefinitionWithFontSize(text, markup, 17.0, ink, accent);
}

NSAttributedString *WDStyledDefinitionWithFontSize(NSString *text, BOOL markup, CGFloat fontSize, UIColor *ink, UIColor *accent) {
    // Bound work per selected tab on older devices, independently of DB size.
    BOOL clipped = text.length > 32768;
    if (clipped) text = [text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:32768].location];
    if (!text.length) return nil;
    CGFloat size = (fontSize > 0.0) ? MIN(26.0, MAX(14.0, fontSize)) : 17.0;
    NSDictionary *normal = @{NSFontAttributeName:[UIFont systemFontOfSize:size], NSForegroundColorAttributeName:ink};
    if (!markup || ![text containsString:@"<"]) {
        if (markup) text = WDDecodeHTMLEntities(text);
        if (![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return nil;
        return [[NSAttributedString alloc] initWithString:clipped ? [text stringByAppendingString:@"…"] : text
                                              attributes:normal];
    }

    UIFont *baseFont = [UIFont systemFontOfSize:size];
    UIFont *boldFont = [UIFont boldSystemFontOfSize:size];
    UIFont *italicFont = [UIFont italicSystemFontOfSize:size];
    UIFontDescriptor *boldItalicDesc = [baseFont.fontDescriptor
        fontDescriptorWithSymbolicTraits:(UIFontDescriptorTraitBold | UIFontDescriptorTraitItalic)];
    UIFont *boldItalicFont = boldItalicDesc ? [UIFont fontWithDescriptor:boldItalicDesc size:size] : boldFont;
    if (!boldItalicFont) boldItalicFont = boldFont;
    NSDictionary *bold = @{NSFontAttributeName:boldFont, NSForegroundColorAttributeName:accent};
    NSDictionary *italic = @{NSFontAttributeName:italicFont, NSForegroundColorAttributeName:ink};
    NSDictionary *boldItalic = @{NSFontAttributeName:boldItalicFont, NSForegroundColorAttributeName:accent};
    NSCharacterSet *letters = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"];
    NSCharacterSet *names = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789:_-"];
    NSSet *omit = [NSSet setWithArray:@[@"script", @"style", @"iframe", @"object", @"svg", @"head", @"template"]];
    NSSet *strong = [NSSet setWithArray:@[@"b", @"strong", @"h1", @"h2", @"h3", @"h4", @"h5", @"h6", @"dt", @"th"]];
    NSSet *blocks = [NSSet setWithArray:@[@"p", @"div", @"li", @"ul", @"ol", @"blockquote", @"tr",
        @"h1", @"h2", @"h3", @"h4", @"h5", @"h6", @"dt", @"dd"]];
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSUInteger weight = 0, emphasis = 0, tokens = 0;
    BOOL newline = NO;
    for (NSUInteger i = 0; i < text.length;) @autoreleasepool {
        if (++tokens > 2048) { clipped = YES; break; }
        NSRange next = [text rangeOfString:@"<" options:0 range:NSMakeRange(i, text.length-i)];
        NSUInteger end = next.location == NSNotFound ? text.length : next.location;
        if (end > i) {
            NSString *part = WDDecodeHTMLEntities([text substringWithRange:NSMakeRange(i, end-i)]);
            if (newline || !out.length) {
                NSUInteger start = 0;
                NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
                while (start < part.length && [space characterIsMember:[part characterAtIndex:start]]) ++start;
                part = [part substringFromIndex:start];
            }
            if (part.length) {
                if (newline && out.length) [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:normal]];
                newline = NO;
                NSDictionary *attrs = (weight && emphasis) ? boldItalic : weight ? bold : emphasis ? italic : normal;
                [out appendAttributedString:[[NSAttributedString alloc] initWithString:part attributes:attrs]];
            }
        }
        if (end == text.length) break;
        i = end + 1;
        if (i+3 <= text.length && [[text substringWithRange:NSMakeRange(i,3)] isEqual:@"!--"]) {
            NSRange close = [text rangeOfString:@"-->" options:0 range:NSMakeRange(i+3,text.length-i-3)];
            if (close.location == NSNotFound) break;
            i = NSMaxRange(close);
            continue;
        }
        if (i < text.length && ([text characterAtIndex:i] == '!' || [text characterAtIndex:i] == '?')) {
            NSUInteger close = WDTagEnd(text, i);
            if (close == NSNotFound) break;
            i = close + 1;
            continue;
        }
        BOOL closing = i < text.length && [text characterAtIndex:i] == '/';
        NSUInteger begin = i + (closing ? 1 : 0);
        if (begin == text.length || ![letters characterIsMember:[text characterAtIndex:begin]]) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"<" attributes:normal]];
            continue;
        }
        NSUInteger stop = WDTagEnd(text, begin);
        if (stop == NSNotFound) {
            if (!clipped) [out appendAttributedString:[[NSAttributedString alloc]
                initWithString:[text substringFromIndex:end] attributes:normal]];
            break;
        }
        i = begin;
        while (i < stop && [names characterIsMember:[text characterAtIndex:i]]) ++i;
        NSString *name = [text substringWithRange:NSMakeRange(begin, i-begin)].lowercaseString;
        i = stop + 1;
        BOOL single = [text characterAtIndex:stop-1] == '/';
        if (!closing && !single && [omit containsObject:name]) {
            NSString *closePrefix = [NSString stringWithFormat:@"</%@", name];
            NSUInteger searchFrom = i;
            BOOL closed = NO;
            while (searchFrom < text.length) {
                NSRange match = [text rangeOfString:closePrefix options:NSCaseInsensitiveSearch
                                              range:NSMakeRange(searchFrom, text.length - searchFrom)];
                if (match.location == NSNotFound) break;
                NSUInteger after = NSMaxRange(match);
                if (after < text.length) {
                    unichar c = [text characterAtIndex:after];
                    if (c == '>') {
                        i = after + 1;
                        closed = YES;
                        break;
                    }
                    if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f') {
                        NSUInteger tagEnd = WDTagEnd(text, after);
                        if (tagEnd != NSNotFound) {
                            i = tagEnd + 1;
                            closed = YES;
                        }
                        break;
                    }
                }
                searchFrom = after;
            }
            if (!closed) break;
            continue;
        }
        if ([blocks containsObject:name] || [name isEqual:@"br"] || [name isEqual:@"hr"]) newline = YES;
        if (closing && ([name isEqual:@"td"] || [name isEqual:@"th"]))
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"  " attributes:normal]];
        if (single) continue;
        if ([strong containsObject:name]) {
            if (!closing) ++weight;
            else if (weight) --weight;
        }
        if ([name isEqual:@"em"] || [name isEqual:@"i"]) {
            if (!closing) ++emphasis;
            else if (emphasis) --emphasis;
        }
    }
    if (![out.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return nil;
    if (clipped) [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"…" attributes:normal]];
    return out;
}
