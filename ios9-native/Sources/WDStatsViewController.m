#import "AppDelegate.h"
#import "WDStatsViewController.h"
#import "WDStorage.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static UIColor *WDColor(unsigned rgb) {
    return [UIColor colorWithRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0
                             blue:(rgb & 255) / 255.0 alpha:1];
}

static UIColor *WDRatingColor(NSUInteger index) {
    static const unsigned palette[] = {0xD45555, 0xF59E42, 0xE6C43B, 0x53B8AC, 0x208457, 0x608AED, 0x9E93CA};
    return WDColor(palette[index]);
}

static NSString *WDRatingName(NSUInteger index) {
    return @[@"1", @"2", @"3", @"4", @"5", @"w", @"i"][index];
}

static NSString *WDDuration(long long seconds) {
    if (seconds < 60) return [NSString stringWithFormat:@"%lld 秒", seconds];
    if (seconds < 3600) return [NSString stringWithFormat:@"%lld 分", seconds / 60];
    return [NSString stringWithFormat:@"%lld 时 %02lld 分", seconds / 3600, seconds / 60 % 60];
}

static NSString *WDCounts(NSArray *counts) {
    NSMutableString *summary = [NSMutableString string];
    for (NSUInteger n = 0; n < 7; n++) {
        [summary appendFormat:@"，评级 %@：%@ 个", WDRatingName(n), counts[n]];
    }
    return summary;
}

typedef NS_ENUM(NSInteger, WDChart) { WDOverview, WDTrend, WDRing, WDHeat };

// Both the chart and its tap / VoiceOver cursor address the same ordered day array.
// The last 84 dates form twelve rolling seven-day columns, newest at bottom right.
static CGRect WDTrendPlot(CGFloat width) {
    return CGRectMake(18, 72, width - 36, 124);
}

static CGRect WDHeatPlot(CGFloat width) {
    CGFloat w = MIN(396, width - 32);
    return CGRectMake((width - w) / 2, 69, w, 7 * 24);
}

static NSInteger WDIndexAtPoint(CGPoint p, CGRect plot, NSInteger count, BOOL heat) {
    if (CGRectIsEmpty(plot)) return -1;
    CGFloat x = (p.x - plot.origin.x) / plot.size.width;
    CGFloat y = (p.y - plot.origin.y) / plot.size.height;
    if (x < 0 || x > 1 || y < 0 || y > 1) return -1;
    return heat ? MIN(11, (NSInteger)(x * 12)) * 7 + MIN(6, (NSInteger)(y * 7))
                : (NSInteger)round(x * (count - 1));
}

@interface WDStatsCard : UIView
@property (nonatomic) WDChart kind;
@property (nonatomic, strong) UIColor *ink, *subtle, *rule;
@property (nonatomic, copy) NSDictionary *snapshot;
@property (nonatomic, copy) NSArray *days;
@property (nonatomic) NSInteger focus;
@end

@implementation WDStatsCard

- (instancetype)initWithChart:(WDChart)kind night:(BOOL)night {
    if ((self = [super initWithFrame:CGRectZero])) {
        _kind = kind;
        self.contentMode = UIViewContentModeRedraw;
        self.layer.cornerRadius = 12;
        self.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
        [self applyTheme:night];
        self.isAccessibilityElement = YES;
        self.accessibilityIdentifier = @[@"wd.stats.overview", @"wd.stats.trend", @"wd.stats.distribution", @"wd.stats.activity"][kind];
        self.accessibilityLabel = @[@"学习概览", @"词汇掌握变化", @"当前评级分布", @"近十二周阅读活跃度"][kind];
        if (kind == WDHeat || kind == WDTrend) {
            self.accessibilityTraits = UIAccessibilityTraitAdjustable;
            self.accessibilityHint = @"上下轻扫，按日查看记录。";
            [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(selectDate:)]];
        }
    }
    return self;
}

- (void)applyTheme:(BOOL)night {
    self.ink = WDColor(night ? 0xF8FAFC : 0x111827);
    self.subtle = WDColor(night ? 0xCBD5E1 : 0x475569);
    self.rule = WDColor(night ? 0x475569 : 0xE2E8F0);
    self.backgroundColor = WDColor(night ? 0x1F2937 : 0xFFFFFF);
    self.layer.borderColor = self.rule.CGColor;
    if (self.kind == WDRing) [self setNeedsLayout];
    [self setNeedsDisplay];
}

- (NSArray *)overviewValues {
    return @[WDDuration([self.snapshot[@"seconds"] longLongValue]), self.snapshot[@"total"],
             self.snapshot[@"mastered"], self.snapshot[@"streak"]];
}

- (void)display:(NSDictionary *)snapshot span:(NSInteger)span {
    self.snapshot = snapshot;
    if (self.kind == WDOverview) {
        NSArray *v = [self overviewValues];
        self.accessibilityValue = [NSString stringWithFormat:@"累计阅读 %@，总词汇 %@ 个，已掌握即评级五 %@ 个，连续阅读 %@ 天", v[0], v[1], v[2], v[3]];
    } else if (self.kind == WDRing) {
        self.accessibilityValue = WDCounts(snapshot[@"distribution"]);
        [self setNeedsLayout];
    } else {
        NSArray *days = snapshot[@"days"];
        NSUInteger length = self.kind == WDHeat ? 84 : span;
        self.days = [days subarrayWithRange:NSMakeRange(days.count - length, length)];
        [self focusOn:length - 1];
    }
    [self setNeedsDisplay];
}

- (void)focusOn:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.days.count) return;
    self.focus = index;
    NSDictionary *day = self.days[index];
    NSString *detail = self.kind == WDHeat ?
        [NSString stringWithFormat:@"，%@ 秒，%@ 字", day[@"seconds"], day[@"chars"]] : WDCounts(day[@"distribution"]);
    self.accessibilityValue = [day[@"date"] stringByAppendingString:detail];
    [self setNeedsDisplay];
}

- (void)accessibilityIncrement { [self focusOn:self.focus + 1]; }
- (void)accessibilityDecrement { [self focusOn:self.focus - 1]; }

- (void)selectDate:(UITapGestureRecognizer *)tap {
    BOOL heat = self.kind == WDHeat;
    CGFloat width = CGRectGetWidth(self.bounds);
    [self focusOn:WDIndexAtPoint([tap locationInView:self], heat ? WDHeatPlot(width) : WDTrendPlot(width),
                                 self.days.count, heat)];
}

// Build layer paths only on data/size changes. No per-frame display link or bitmap cache.
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.kind != WDRing || !self.snapshot || CGRectGetWidth(self.bounds) < 240) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *layer in [self.layer.sublayers copy])
        if ([layer isKindOfClass:[CAShapeLayer class]]) [layer removeFromSuperlayer];
    CGFloat cx = CGRectGetWidth(self.bounds) * 0.26, radius = MIN(76, cx - 23);
    NSArray *counts = self.snapshot[@"distribution"];
    double total = [self.snapshot[@"total"] doubleValue], start = -M_PI_2;
    for (NSUInteger i = 0; i < (total ? 7 : 1); i++) {
        double share = total ? [counts[i] doubleValue] / total : 1;
        if (!share) continue;
        double end = start + share * 2 * M_PI;
        CAShapeLayer *arc = [CAShapeLayer layer];
        arc.frame = self.bounds;
        arc.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, 157) radius:radius
            startAngle:start endAngle:end clockwise:YES].CGPath;
        arc.fillColor = nil;
        arc.strokeColor = (total ? WDRatingColor(i) : self.rule).CGColor;
        arc.lineWidth = 17;
        [self.layer addSublayer:arc];
        start = end;
    }
    [CATransaction commit];
}

- (void)text:(NSString *)text center:(CGFloat)x y:(CGFloat)y width:(CGFloat)width size:(CGFloat)size strong:(BOOL)strong {
    UIFont *font = strong ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:strong ? self.ink : self.subtle};
    if (width <= 0) return;
    CGFloat measured = [text sizeWithAttributes:attrs].width;
    if (measured > width) {
        font = [font fontWithSize:size * width / measured];
        attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:strong ? self.ink : self.subtle};
        measured = [text sizeWithAttributes:attrs].width;
    }
    [text drawAtPoint:CGPointMake(round(x - measured / 2), round(y - font.lineHeight / 2)) withAttributes:attrs];
}

- (void)drawOverview:(CGFloat)width {
    NSArray *titles = @[@"累计阅读", @"总词汇", @"已掌握 · 5 级", @"连续阅读天数"];
    NSArray *values = [self overviewValues];
    NSInteger columns = width >= 600 ? 4 : 2;
    CGFloat cell = width / columns;
    for (NSUInteger n = 0; n < 4; n++) {
        CGFloat x = (n % columns + 0.5) * cell, y = n / columns * 84;
        [self text:titles[n] center:x y:y + 24 width:cell - 16 size:14 strong:NO];
        [self text:[values[n] description] center:x y:y + 55 width:cell - 16 size:24 strong:YES];
    }
}

- (void)drawTrend:(CGFloat)width {
    CGRect plot = WDTrendPlot(width);
    NSInteger count = self.days.count;
    CGFloat step = plot.size.width / (count - 1);
    double heights[90], peak = 0;
    for (NSDictionary *day in self.days) {
        double total = 0;
        for (NSNumber *v in day[@"distribution"]) total += v.doubleValue;
        peak = MAX(peak, total);
    }
    [self text:@"词汇掌握变化" center:width/2 y:23 width:width-24 size:18 strong:YES];
    [self text:peak ? [NSString stringWithFormat:@"最高 %.0f 词 · 仅按已有评级记录还原", peak] : @"暂无评级记录，阅读时可点词评级"
         center:width/2 y:49 width:width-24 size:14 strong:NO];
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, self.rule.CGColor);
    for (NSInteger i = 0; i <= 4; i++) {
        CGFloat y = plot.origin.y + plot.size.height * i / 4;
        CGContextMoveToPoint(ctx, plot.origin.x, y);
        CGContextAddLineToPoint(ctx, CGRectGetMaxX(plot), y);
    }
    CGContextStrokePath(ctx);
    for (NSInteger band = 0; band < 7 && peak > 0; band++) {
        CGContextBeginPath(ctx);
        for (NSInteger i = count - 1; i >= 0; i--) {
            CGFloat x = plot.origin.x + i * step;
            // The first band starts at the baseline and initializes each point.
            // Avoid a bulk zero initializer that links to _bzero on this SDK.
            double previous = band == 0 ? 0 : heights[i];
            CGFloat y = CGRectGetMaxY(plot) - plot.size.height * previous / peak;
            if (i == count - 1) CGContextMoveToPoint(ctx, x, y);
            else CGContextAddLineToPoint(ctx, x, y);
            heights[i] = previous + [self.days[i][@"distribution"][band] doubleValue];
        }
        for (NSInteger i = 0; i < count; i++) {
            CGContextAddLineToPoint(ctx, plot.origin.x + i * step,
                CGRectGetMaxY(plot) - plot.size.height * heights[i] / peak);
        }
        CGContextClosePath(ctx);
        CGContextSetFillColorWithColor(ctx, WDRatingColor(band).CGColor);
        CGContextFillPath(ctx);
    }
    CGFloat cursor = plot.origin.x + self.focus * step;
    CGContextSetStrokeColorWithColor(ctx, self.ink.CGColor);
    CGContextMoveToPoint(ctx, cursor, plot.origin.y);
    CGContextAddLineToPoint(ctx, cursor, CGRectGetMaxY(plot));
    CGContextStrokePath(ctx);
    [self text:[self.days.firstObject[@"date"] substringFromIndex:5] center:39 y:214 width:60 size:13 strong:NO];
    [self text:[self.days.lastObject[@"date"] substringFromIndex:5] center:width-39 y:214 width:60 size:13 strong:NO];
    NSDictionary *day = self.days[self.focus];
    [self text:[NSString stringWithFormat:@"%@ · 点图选日期", day[@"date"]]
         center:width/2 y:214 width:width - 150 size:13 strong:YES];
    CGFloat cell = (width - 24) / 7;
    for (NSUInteger i = 0; i < 7; i++) {
        CGFloat x = 12 + cell * (i + 0.5);
        [WDRatingColor(i) setFill];
        UIRectFill(CGRectMake(x - cell * 0.39, 235, cell * 0.78, 4));
        [self text:WDRatingName(i) center:x y:254 width:cell - 4 size:14 strong:NO];
        [self text:[day[@"distribution"][i] stringValue] center:x y:277 width:cell - 4 size:17 strong:YES];
    }
}

- (void)drawRing:(CGFloat)width {
    [self text:@"当前评级分布" center:width/2 y:25 width:width-24 size:18 strong:YES];
    CGFloat cx = width * 0.26;
    [self text:[self.snapshot[@"total"] stringValue] center:cx y:147 width:MIN(112, 2*cx-78) size:24 strong:YES];
    [self text:@"总词汇" center:cx y:172 width:MIN(112, 2*cx-78) size:13 strong:NO];
    for (NSUInteger n = 0; n < 7; n++) {
        CGFloat y = 68 + 29 * n;
        [WDRatingColor(n) setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(width*0.55, y - 6, 12, 12)] fill];
        [self text:WDRatingName(n) center:width*0.55+30 y:y width:22 size:15 strong:NO];
        [self text:[self.snapshot[@"distribution"][n] stringValue] center:width*0.82 y:y width:width*0.26 size:16 strong:YES];
    }
    [self text:@"包含 1–5 级和 w、i 标记" center:width/2 y:279 width:width-24 size:13 strong:NO];
}

- (void)drawHeat:(CGFloat)width {
    CGRect plot = WDHeatPlot(width);
    [self text:@"近 12 周阅读" center:width/2 y:23 width:width-24 size:18 strong:YES];
    [self text:@"每列一周 · 右下为今天 · 格内为分钟" center:width/2 y:48 width:width-24 size:13 strong:NO];
    CGFloat cell = plot.size.width / 12;
    for (NSInteger i = 0; i < 84; i++) {
        CGRect box = CGRectMake(plot.origin.x + i / 7 * cell, plot.origin.y + i % 7 * 24, cell, 24);
        long long sec = [self.days[i][@"seconds"] longLongValue];
        BOOL read = sec > 0 || [self.days[i][@"chars"] longLongValue] > 0;
        CGFloat strength = sec < 300 ? 0.16 : sec < 900 ? 0.26 : sec < 1800 ? 0.36 : 0.46;
        UIColor *color = read ? [self.tintColor colorWithAlphaComponent:strength] : self.rule;
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(box, 1.5, 1.5) cornerRadius:4];
        [color setFill];
        [path fill];
        if (i == self.focus) {
            [self.ink setStroke];
            path.lineWidth = 2;
            [path stroke];
        }
        if (read) [self text:sec < 60 ? @"<1" : sec >= 6000 ? @"99+" : [@(sec / 60) stringValue] center:CGRectGetMidX(box)
                      y:CGRectGetMidY(box) width:cell - 6 size:12 strong:YES];
    }
    NSDictionary *day = self.days[self.focus];
    [self text:[NSString stringWithFormat:@"%@ · %@ · %@ 字", day[@"date"],
            WDDuration([day[@"seconds"] longLongValue]), day[@"chars"]]
         center:width/2 y:258 width:width - 22 size:15 strong:YES];
    [self text:@"点格子看当天记录，空格表示没有阅读记录" center:width/2 y:281 width:width-24 size:13 strong:NO];
}

- (void)drawRect:(CGRect)rect {
    if (!self.snapshot || CGRectGetWidth(self.bounds) < 240) return;
    CGFloat width = CGRectGetWidth(self.bounds);
    switch (self.kind) {
        case WDOverview: [self drawOverview:width]; break;
        case WDTrend: [self drawTrend:width]; break;
        case WDRing: [self drawRing:width]; break;
        case WDHeat: [self drawHeat:width]; break;
    }
}
@end

@interface WDStatsViewController ()
@property (nonatomic, strong) NSOperationQueue *queue;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UILabel *notice;
@property (nonatomic, strong) UISegmentedControl *period;
@property (nonatomic, copy) NSArray<WDStatsCard *> *cards;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL night;
@end

@implementation WDStatsViewController

- (instancetype)initWithCatalogQueue:(NSOperationQueue *)queue {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        if (queue) {
            _queue = queue;
        } else {
            _queue = [[NSOperationQueue alloc] init];
            _queue.maxConcurrentOperationCount = 1;
            _queue.qualityOfService = NSQualityOfServiceUserInitiated;
        }
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"学习统计";
    self.automaticallyAdjustsScrollViewInsets = NO;
    NSInteger theme = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.reader.theme"];
    BOOL night = theme == 2;
    self.view.backgroundColor = WDColor(night ? 0x111827 : theme == 1 ? 0xF9FAFB : 0xF5F0E6);
    self.view.tintColor = WDColor(night ? 0x93C5FD : 0x2563EB);
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refresh)];
    self.navigationItem.rightBarButtonItem.accessibilityLabel = @"刷新学习统计";
    self.navigationItem.rightBarButtonItem.accessibilityIdentifier = @"wd.stats.refresh";
    self.scroll = [[UIScrollView alloc] init];
    [self.view addSubview:self.scroll];
    self.notice = [[UILabel alloc] init];
    self.notice.textColor = WDColor(night ? 0xF8FAFC : 0x111827);
    self.notice.textAlignment = NSTextAlignmentCenter;
    self.notice.numberOfLines = 0;
    self.notice.accessibilityIdentifier = @"wd.stats.status";
    [self.view addSubview:self.notice];
    self.period = [[UISegmentedControl alloc] initWithItems:@[@"7 天", @"30 天", @"90 天"]];
    self.period.selectedSegmentIndex = 1;
    self.period.accessibilityIdentifier = @"wd.stats.period";
    self.period.accessibilityLabel = @"词汇变化天数";
    [self.period addTarget:self action:@selector(changeSpan) forControlEvents:UIControlEventValueChanged];
    NSMutableArray *cards = [NSMutableArray array];
    for (WDChart kind = WDOverview; kind <= WDHeat; kind++) {
        WDStatsCard *card = [[WDStatsCard alloc] initWithChart:kind night:night];
        if (kind == WDTrend) [self.scroll addSubview:self.period];
        [cards addObject:card];
        [self.scroll addSubview:card];
    }
    self.cards = cards;
    [self applyTheme];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dayChanged:)
        name:UIApplicationSignificantTimeChangeNotification object:nil];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.night ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)applyTheme {
    NSInteger theme = WDCurrentReaderTheme();
    BOOL night = (theme == 2);
    self.night = night;
    self.view.backgroundColor = WDColor(night ? 0x111827 : theme == 1 ? 0xF9FAFB : 0xF5F0E6);
    self.view.tintColor = WDColor(night ? 0x93C5FD : 0x2563EB);
    self.scroll.backgroundColor = self.view.backgroundColor;
    self.notice.textColor = WDColor(night ? 0xF8FAFC : 0x111827);
    self.period.tintColor = self.view.tintColor;
    for (WDStatsCard *card in self.cards) [card applyTheme:night];
    WDApplyNavigationBarTheme(self.navigationController.navigationBar, theme);
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)dayChanged:(NSNotification *)notification {
    if (self.view.window) [self refresh];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
    [self refresh];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    self.generation++;
}

- (NSInteger)span {
    return [@[@7, @30, @90][self.period.selectedSegmentIndex] integerValue];
}

- (void)changeSpan {
    WDStatsCard *trend = self.cards[WDTrend];
    [trend display:trend.snapshot span:self.span];
}

- (void)refresh {
    NSUInteger token = ++self.generation;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    self.scroll.hidden = YES;
    self.notice.hidden = NO;
    self.notice.text = @"正在读取学习记录…";
    __weak WDStatsViewController *weakSelf = self;
    [self.queue addOperationWithBlock:^{
        NSError *error = nil;
        NSDictionary *snapshot = [WDStorage statisticsWithError:&error];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDStatsViewController *stats = weakSelf;
            if (!stats || token != stats.generation) return;
            stats.navigationItem.rightBarButtonItem.enabled = YES;
            if ([snapshot[@"days"] count] != 90 || [snapshot[@"distribution"] count] != 7) {
                stats.notice.text = error.localizedDescription ?: @"暂时无法读取统计，请点右上角刷新。";
                return;
            }
            for (WDStatsCard *card in stats.cards) [card display:snapshot span:stats.span];
            stats.notice.hidden = YES;
            stats.scroll.hidden = NO;
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, stats.cards.firstObject);
        }];
    }];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds), top = self.topLayoutGuide.length;
    self.scroll.frame = CGRectMake(0, top, w, MAX(0, CGRectGetHeight(self.view.bounds) - top - self.bottomLayoutGuide.length));
    self.notice.frame = CGRectInset(self.scroll.frame, 16, 0);
    CGFloat width = MIN(1120, w - (w < 600 ? 24 : 40));
    CGFloat x = (w - width) / 2, h = width >= 600 ? 84 : 168;
    self.cards[WDOverview].frame = CGRectMake(x, 16, width, h);
    self.period.frame = CGRectMake((w - MIN(360, width)) / 2, h + 30, MIN(360, width), 44);
    self.cards[WDTrend].frame = CGRectMake(x, h + 86, width, 302);
    BOOL pair = width >= 680;
    CGFloat lower = pair ? (width - 16) / 2 : width, y = h + 404;
    self.cards[WDRing].frame = CGRectMake(x, y, lower, 302);
    self.cards[WDHeat].frame = CGRectMake(pair ? x + lower + 16 : x, pair ? y : y + 318, lower, 302);
    self.scroll.contentSize = CGSizeMake(w, CGRectGetMaxY(self.cards[WDHeat].frame) + 18);
}
@end
