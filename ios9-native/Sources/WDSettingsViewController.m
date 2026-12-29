#import "AppDelegate.h"
#import "WDSettingsViewController.h"
#import "WDSettingsExchange.h"
#import "WDStorage.h"
#import "WDWiFiTransferServer.h"
#import "WDWiFiTransferInbox.h"
#import <math.h>

UIColor *WDSettingsColor(NSString *hex) {
    if (![hex isKindOfClass:[NSString class]] || hex.length != 7 || [hex characterAtIndex:0] != '#') return nil;
    unsigned int rgb = 0;
    for (NSUInteger i = 1; i <= 6; ++i) {
        unichar c = [hex characterAtIndex:i];
        unsigned int digit;
        if (c >= '0' && c <= '9') digit = c - '0';
        else if (c >= 'a' && c <= 'f') digit = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') digit = c - 'A' + 10;
        else return nil;
        rgb = rgb * 16 + digit;
    }
    return [UIColor colorWithRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0 alpha:1];
}

static NSString *WDPaletteKey(BOOL vocab) {
    return vocab ? @"wd.reader.vocabPalette" : @"wd.reader.frequencyPalette";
}

static NSString *WDCustomKey(BOOL vocab) {
    return vocab ? @"wd.reader.customVocabColors" : @"wd.reader.customFrequencyColors";
}

NSArray<NSString *> *WDSettingsCustomPalette(BOOL vocab) {
    NSArray *colors = [[NSUserDefaults standardUserDefaults] arrayForKey:WDCustomKey(vocab)];
    if (colors.count != (vocab ? 7 : 5)) return nil;
    for (NSUInteger i = 0; i < colors.count; ++i) {
        if (vocab && i >= 5 && [@"transparent" isEqual:colors[i]]) continue;
        if (!WDSettingsColor(colors[i])) return nil;
    }
    return colors;
}

// Preserve the native 0–2 ordering and colors. Presets leave w/i unhighlighted;
// the custom wordbook palette stores all seven colors explicitly.
NSArray<NSString *> *WDSettingsPalette(BOOL vocab, NSInteger index) {
    if (index == 3) {
        NSArray *custom = WDSettingsCustomPalette(vocab);
        if (custom) return custom;
    }
    if (vocab) {
        if (index == 1) return @[@"#34593D", @"#468C4B", @"#7DA66A", @"#C6D99C", @"#EDF2C2"];
        if (index == 2) return @[@"#013F99", @"#016AB3", @"#028FC7", @"#20ACD3", @"#80CBE1"];
        return @[@"#DB2121", @"#DB9021", @"#B6DB21", @"#46DB21", @"#21DB6B"];
    }
    if (index == 1) return @[@"#DCFCE7", @"#BBF7D0", @"#86EFAC", @"#4ADE80", @"#22C55E"];
    if (index == 2) return @[@"#BFDBFE", @"#93C5FD", @"#FCD34D", @"#FB923C", @"#F87171"];
    return @[@"#DBEAFE", @"#BFDBFE", @"#93C5FD", @"#60A5FA", @"#3B82F6"];
}

@interface WDSettingsCard : UIView
@property (nonatomic) BOOL night;
@end

@implementation WDSettingsCard
- (void)drawRect:(CGRect)rect {
    CGFloat line = 1.0 / self.contentScaleFactor;
    UIBezierPath *card = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, line/2, line/2)
                                                    cornerRadius:12];
    [WDSettingsColor(self.night ? @"#1F2937" : @"#FFFFFF") setFill];
    [card fill];
    [WDSettingsColor(self.night ? @"#475569" : @"#E5E7EB") setStroke];
    card.lineWidth = line;
    [card stroke];
}
@end

@interface WDSettingsViewController ()
@property (nonatomic, strong) WDWiFiTransferServer *transferServer;
@property (nonatomic, weak) UISwitch *transferSwitch;
@property (nonatomic, weak) UISwitch *passwordlessSwitch;
@property (nonatomic, weak) UILabel *passwordlessHint;
@property (nonatomic, weak) UIView *transferCredentialsBox;
@property (nonatomic, weak) UILabel *transferAddress;
@property (nonatomic, weak) UILabel *transferPINLabel;
@property (nonatomic, weak) UILabel *transferStatus;
@property (nonatomic, weak) UIButton *reviewTransfer;
@property (nonatomic, weak) UIAlertController *confirmationAlert;
@property (nonatomic, strong) NSMutableArray<WDWiFiTransferInbox *> *uploads;
@property (nonatomic, strong) NSMutableArray<WDWiFiTransferInbox *> *pendingSync;
@property (nonatomic, strong) UIButton *glossColorButton;
@property (nonatomic, strong) NSOperationQueue *dictionaryQueryQueue;
@property (nonatomic, weak) UIStackView *dictionaryOptions;
@property (nonatomic, copy) NSArray<NSDictionary *> *dictionaries;
@property (nonatomic, weak) UILabel *frequencyStatusLabel;
@property (nonatomic, weak) UIButton *frequencyReloadButton;
@property (nonatomic, weak) UIButton *frequencyRemoveButton;
@property (nonatomic, weak) UILabel *lookupFontSizeLabel;
@property (nonatomic, weak) UIButton *lookupFontMinusButton;
@property (nonatomic, weak) UIButton *lookupFontPlusButton;
@property (nonatomic, weak) UIAlertAction *saveColorAction;
@property (nonatomic, strong) NSMutableArray<UISegmentedControl *> *selectors;
@property (nonatomic, strong) NSMutableArray<UIStackView *> *previews;
@end

@implementation WDSettingsViewController

- (instancetype)initWithCatalogQueue:(NSOperationQueue *)queue onLibraryChanged:(void (^)(void))onLibraryChanged {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        if (queue) {
            _catalogQueue = queue;
        } else {
            _catalogQueue = [[NSOperationQueue alloc] init];
            _catalogQueue.maxConcurrentOperationCount = 1;
            _catalogQueue.qualityOfService = NSQualityOfServiceUserInitiated;
        }
        _dictionaryQueryQueue = [[NSOperationQueue alloc] init];
        _dictionaryQueryQueue.maxConcurrentOperationCount = 1;
        _dictionaryQueryQueue.qualityOfService = NSQualityOfServiceUserInitiated;
        _onLibraryChanged = [onLibraryChanged copy];
        _night = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.reader.theme"] == 2;
        self.title = @"设置与数据";
    }
    return self;
}

- (UIColor *)ink { return WDSettingsColor(self.night ? @"#F9FAFB" : @"#111827"); }
- (UIColor *)secondary { return WDSettingsColor(self.night ? @"#CBD5E1" : @"#4B5563"); }

- (UILabel *)label:(NSString *)title size:(CGFloat)size {
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.font = [UIFont systemFontOfSize:size];
    label.numberOfLines = 0;
    label.textColor = size < 16 ? self.secondary : self.ink;
    return label;
}

- (UIStackView *)addCard:(NSString *)title toStack:(UIStackView *)stack {
    WDSettingsCard *card = [[WDSettingsCard alloc] init];
    card.night = self.night;
    card.opaque = NO;
    card.backgroundColor = [UIColor clearColor];
    card.contentMode = UIViewContentModeRedraw;
    [stack addArrangedSubview:card];
    UIStackView *items = [[UIStackView alloc] init];
    items.axis = UILayoutConstraintAxisVertical;
    items.spacing = 12;
    items.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:items];
    [NSLayoutConstraint activateConstraints:@[
        [items.topAnchor constraintEqualToAnchor:card.topAnchor constant:20],
        [items.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20],
        [items.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [items.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20]
    ]];
    UILabel *heading = [self label:title size:20];
    heading.font = [UIFont boldSystemFontOfSize:20];
    heading.accessibilityTraits |= UIAccessibilityTraitHeader;
    [items addArrangedSubview:heading];
    return items;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;
    self.view.backgroundColor = WDSettingsColor(self.night ? @"#111827" : @"#F9FAFB");
    self.view.tintColor = WDSettingsColor(self.night ? @"#93C5FD" : @"#2563EB");
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.view addSubview:scroll];
    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 20;
    UIView *content = [[UIView alloc] init];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];
    [content addSubview:stack];
    // Pin the scroll content on all four sides; constrain its width to the
    // viewport, not the content guide introduced in a later SDK.
    NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:self.view.widthAnchor constant:-40];
    fill.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.topLayoutGuide.bottomAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.bottomLayoutGuide.topAnchor],
        [content.topAnchor constraintEqualToAnchor:scroll.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
        [content.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
        [content.widthAnchor constraintEqualToAnchor:self.view.widthAnchor],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-20],
        [stack.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:724], fill
    ]];
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        @"wd.reader.gloss": @YES, @"wd.reader.freq": @YES, @"wd.reader.vocab": @YES,
        @"wd.reader.glossSize": @1, @"wd.reader.glossHideMode": @1, @"wd.lookup.fontSize": @17,
        @"wd.wifi.passwordless": @NO,
        @"wd.speech.rate": @(0.48f), @"wd.speech.accent": @"en-US"
    }];
    UIStackView *reading = [self addCard:@"阅读偏好" toStack:stack];
    [self addChoice:@"词频门槛" key:@"wd.reader.userLevel" choices:@[@"全部", @"3k+", @"6k+", @"10k+", @"20k+"] to:reading];
    [self addSwitch:@"译 · 行间译文" key:@"wd.reader.gloss" to:reading];
    [self addSwitch:@"频 · 词频底色" key:@"wd.reader.freq" to:reading];
    [self addSwitch:@"词 · 生词底色" key:@"wd.reader.vocab" to:reading];
    [self addChoice:@"阅读方式" key:@"wd.reader.tapPaging" choices:@[@"连续滚动", @"点击翻页"] to:reading];
    [self addChoice:@"译文字号" key:@"wd.reader.glossSize" choices:@[@"小", @"中", @"大"] to:reading];
    [self addChoice:@"隐藏行间译文" key:@"wd.reader.glossHideMode" choices:@[@"仅 w / i", @"5 / w / i", @"3–5 / w / i"] to:reading];
    [self addLookupFontSizeTo:reading];
    self.glossColorButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.glossColorButton.accessibilityIdentifier = @"wd.reader.glossColor";
    [self.glossColorButton addTarget:self action:@selector(editGlossColor) forControlEvents:UIControlEventTouchUpInside];
    [self.glossColorButton.heightAnchor constraintEqualToConstant:44].active = YES;
    [reading addArrangedSubview:self.glossColorButton];
    [self refreshGlossButton];
    [self addChoice:@"朗读语速" key:@"wd.speech.rate" choices:@[@"慢速", @"标准", @"较快"] to:reading];
    [self addChoice:@"朗读口音" key:@"wd.speech.accent" choices:@[@"美式", @"英式"] to:reading];
    self.selectors = [NSMutableArray array];
    self.previews = [NSMutableArray array];
    [self addPalette:NO toStack:stack];
    [self addPalette:YES toStack:stack];
    [self addTransferToStack:stack];
    [self appendVocabularyAndSyncToStack:stack];
    UIStackView *dictionary = [self addCard:@"词典" toStack:stack];
    UIStackView *options = [[UIStackView alloc] init];
    options.axis = UILayoutConstraintAxisVertical;
    options.spacing = 6;
    options.accessibilityIdentifier = @"wd.settings.dictionary";
    [dictionary addArrangedSubview:options];
    self.dictionaryOptions = options;
    [options addArrangedSubview:[self label:@"正在检查离线词典…" size:15]];
    UIStackView *frequency = [self addCard:@"词频表" toStack:stack];
    UILabel *freqStatus = [self label:@"正在检查独立词频表…" size:15];
    freqStatus.accessibilityIdentifier = @"wd.settings.frequency.status";
    [frequency addArrangedSubview:freqStatus];
    self.frequencyStatusLabel = freqStatus;
    [frequency addArrangedSubview:[self label:
        @"可将精简 {\"word\": rank}、coca20000.json 或数组格式 JSON 上传为 Documents/WordDrizzle/frequency.json。启用后未收录的词归入第 4 档。无独立词频表时使用词典排名。手动评分独立保存。"
        size:14]];
    UIButton *reloadFreq = [UIButton buttonWithType:UIButtonTypeSystem];
    reloadFreq.accessibilityIdentifier = @"wd.settings.frequency.reload";
    [reloadFreq setTitle:@"重新扫描" forState:UIControlStateNormal];
    [reloadFreq.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [reloadFreq addTarget:self action:@selector(reloadFrequency) forControlEvents:UIControlEventTouchUpInside];
    self.frequencyReloadButton = reloadFreq;
    UIButton *removeFreq = [UIButton buttonWithType:UIButtonTypeSystem];
    removeFreq.accessibilityIdentifier = @"wd.settings.frequency.remove";
    [removeFreq setTitle:@"移除独立词频表" forState:UIControlStateNormal];
    [removeFreq setTitleColor:WDSettingsColor(self.night ? @"#FCA5A5" : @"#DC2626") forState:UIControlStateNormal];
    [removeFreq.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    removeFreq.hidden = YES;
    [removeFreq addTarget:self action:@selector(confirmRemoveFrequency) forControlEvents:UIControlEventTouchUpInside];
    self.frequencyRemoveButton = removeFreq;
    UIStackView *freqActions = [[UIStackView alloc] initWithArrangedSubviews:@[reloadFreq, removeFreq]];
    freqActions.distribution = UIStackViewDistributionFillEqually;
    freqActions.spacing = 12;
    [frequency addArrangedSubview:freqActions];
    __weak typeof(self) weakSelf = self;
    [self.dictionaryQueryQueue addOperationWithBlock:^{
        NSArray *catalog = [WDStorage dictionaryCatalog];
        NSDictionary *freqInfo = [WDStorage frequencyTableStatus];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            weakSelf.dictionaries = catalog;
            [weakSelf showDictionariesFocusing:nil];
            [weakSelf showFrequencyStatus:freqInfo];
        }];
    }];
}

- (void)addTransferToStack:(UIStackView *)stack {
    UIStackView *card = [self addCard:@"Wi-Fi 传书" toStack:stack];
    UILabel *caption = [self label:@"允许本次接收" size:16];
    caption.isAccessibilityElement = NO;
    UISwitch *toggle = [[UISwitch alloc] init];
    toggle.accessibilityIdentifier = @"wd.transfer.enabled";
    toggle.accessibilityLabel = @"允许本次 Wi-Fi 传书";
    [toggle addTarget:self action:@selector(changeTransfer:) forControlEvents:UIControlEventValueChanged];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[caption, toggle]];
    row.alignment = UIStackViewAlignmentCenter;
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [card addArrangedSubview:row];
    self.transferSwitch = toggle;
    UILabel *pwCaption = [self label:@"免口令传输（仅限家庭私密 Wi-Fi）" size:16];
    pwCaption.isAccessibilityElement = NO;
    UISwitch *pwToggle = [[UISwitch alloc] init];
    pwToggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:@"wd.wifi.passwordless"];
    pwToggle.accessibilityIdentifier = @"wd.wifi.passwordless";
    pwToggle.accessibilityLabel = @"免口令传输（仅限家庭私密 Wi-Fi）";
    [pwToggle addTarget:self action:@selector(changePasswordless:) forControlEvents:UIControlEventValueChanged];
    UIStackView *pwRow = [[UIStackView alloc] initWithArrangedSubviews:@[pwCaption, pwToggle]];
    pwRow.alignment = UIStackViewAlignmentCenter;
    pwRow.spacing = 12;
    [pwRow.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [card addArrangedSubview:pwRow];
    self.passwordlessSwitch = pwToggle;
    UILabel *pwHint = [self label:@"" size:14];
    pwHint.accessibilityIdentifier = @"wd.wifi.passwordless.hint";
    [card addArrangedSubview:pwHint];
    self.passwordlessHint = pwHint;
    [self refreshPasswordlessHintRunning:NO];
    [card addArrangedSubview:[self label:
        @"仅在可信的同一 Wi-Fi 下使用。HTTP 未加密，请勿分享临时地址。10 分钟或 10 个文件后关闭；离开设置或切到后台立即关闭。"
        size:15]];
    UIStackView *credentials = [[UIStackView alloc] init];
    credentials.axis = UILayoutConstraintAxisVertical;
    credentials.spacing = 6;
    credentials.hidden = YES;
    UILabel *addressPrompt = [self label:@"请在电脑浏览器输入下方地址：" size:14];
    [credentials addArrangedSubview:addressPrompt];
    UILabel *address = [self label:@"" size:20];
    address.font = [UIFont boldSystemFontOfSize:20];
    address.textColor = self.ink;
    address.lineBreakMode = NSLineBreakByCharWrapping;
    address.accessibilityIdentifier = @"wd.transfer.address";
    [credentials addArrangedSubview:address];
    self.transferAddress = address;
    UILabel *pinLabel = [self label:@"" size:26];
    pinLabel.font = [UIFont monospacedDigitSystemFontOfSize:26 weight:UIFontWeightBold];
    pinLabel.textColor = self.ink;
    pinLabel.accessibilityIdentifier = @"wd.transfer.pin";
    [credentials addArrangedSubview:pinLabel];
    self.transferPINLabel = pinLabel;
    [card addArrangedSubview:credentials];
    self.transferCredentialsBox = credentials;
    [card addArrangedSubview:[self label:
        @"EPUB、HTML、MD 与 WDDI 词典 (.sqlite) 自动导入。frequency.json / coca20000.json 将确认后替换独立词频表；import.json 仅支持 V3，需预览后确认；wordbook.yaml 需确认备份后导入。"
        size:15]];
    UILabel *status = [self label:@"" size:15];
    status.accessibilityIdentifier = @"wd.transfer.status";
    status.hidden = YES;
    [card addArrangedSubview:status];
    self.transferStatus = status;
    UIButton *review = [UIButton buttonWithType:UIButtonTypeSystem];
    review.accessibilityIdentifier = @"wd.transfer.review";
    review.hidden = YES;
    [review.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [review addTarget:self action:@selector(confirmTransfer) forControlEvents:UIControlEventTouchUpInside];
    [card addArrangedSubview:review];
    self.reviewTransfer = review;
    self.transferServer = [WDWiFiTransferServer new];
    self.uploads = [NSMutableArray array];
    self.pendingSync = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    self.transferServer.onStop = ^{
        // Natural expiry or PIN lockout also closes the listener. Files already delivered
        // to this foreground page may still be finishing on the catalog queue.
        WDSettingsViewController *settings = weakSelf;
        if (!settings) return;
        settings.transferSwitch.on = NO;
        settings.transferAddress.text = nil;
        settings.transferPINLabel.text = nil;
        settings.transferCredentialsBox.hidden = YES;
        settings.passwordlessSwitch.enabled = YES;
        [settings refreshPasswordlessHintRunning:NO];
    };
    self.transferServer.onUpload = ^(NSURL *file, NSString *name) {
        WDWiFiTransferInbox *upload = [[WDWiFiTransferInbox alloc] initWithTemporaryFile:file name:name];
        WDSettingsViewController *settings = weakSelf;
        if (!upload) { [settings reportTransfer:@"接收文件无效，未导入。"]; return; }
        if (!settings.transferSwitch.on) return;
        [settings.uploads addObject:upload];
        if (upload.requiresConfirmation) {
            [settings.pendingSync addObject:upload];
            [settings updateTransferReview];
        } else {
            [settings installUpload:upload confirmed:NO];
        }
    };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stopTransfers:)
        name:UIApplicationWillResignActiveNotification object:nil];
}

- (void)refreshPasswordlessHintRunning:(BOOL)running {
    BOOL passwordless = [[NSUserDefaults standardUserDefaults] boolForKey:@"wd.wifi.passwordless"];
    NSString *base = passwordless ?
        @"仅依赖同一局域网校验，无需输入 4 位数字" :
        @"默认开启 4 位数字口令，打开网页后输入即可连续传书；连续输错 5 次自动关闭。";
    self.passwordlessHint.text = running ?
        [base stringByAppendingString:@"（当前会话运行中，如需切换请先关闭传书再重开生效）"] : base;
}

- (void)changePasswordless:(UISwitch *)sender {
    if (self.transferSwitch.on) {
        sender.on = [[NSUserDefaults standardUserDefaults] boolForKey:@"wd.wifi.passwordless"];
        [self refreshPasswordlessHintRunning:YES];
        return;
    }
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"wd.wifi.passwordless"];
    [self refreshPasswordlessHintRunning:NO];
}

- (void)changeTransfer:(UISwitch *)sender {
    if (!sender.on) { [self stopTransfers:nil]; return; }
    if (self.uploads.count) {
        sender.on = NO;
        [self reportTransfer:@"请先处理上次接收的文件。"];
        return;
    }
    self.transferStatus.text = nil;
    self.transferStatus.hidden = YES;
    BOOL passwordless = [[NSUserDefaults standardUserDefaults] boolForKey:@"wd.wifi.passwordless"];
    self.transferServer.passwordless = passwordless;
    NSError *error = nil;
    NSURL *url = [self.transferServer startWithError:&error];
    if (!url) {
        sender.on = NO;
        self.passwordlessSwitch.enabled = YES;
        [self refreshPasswordlessHintRunning:NO];
        [self reportTransfer:error.localizedDescription ?: @"未能开启传输。"];
        return;
    }
    NSString *address = self.transferServer.serverAddress ?: url.absoluteString;
    NSString *pin = self.transferServer.sessionPIN;
    self.transferAddress.text = [@"地址：" stringByAppendingString:address];
    self.transferAddress.accessibilityLabel = [@"传书地址 " stringByAppendingString:address];
    if (pin.length) {
        self.transferPINLabel.text = [@"口令：" stringByAppendingString:pin];
        self.transferPINLabel.font = [UIFont monospacedDigitSystemFontOfSize:26 weight:UIFontWeightBold];
        self.transferPINLabel.textColor = self.ink;
        NSMutableString *spoken = [NSMutableString stringWithString:@"4 位传书口令"];
        for (NSUInteger i = 0; i < pin.length; i++) {
            [spoken appendFormat:@" %C", [pin characterAtIndex:i]];
        }
        self.transferPINLabel.accessibilityLabel = spoken;
    } else {
        self.transferPINLabel.text = @"口令：免口令模式";
        self.transferPINLabel.font = [UIFont boldSystemFontOfSize:20];
        self.transferPINLabel.textColor = WDSettingsColor(self.night ? @"#FCD34D" : @"#B45309");
        self.transferPINLabel.accessibilityLabel = @"当前为免口令模式，无需输入口令";
    }
    self.transferCredentialsBox.hidden = NO;
    self.passwordlessSwitch.enabled = NO;
    [self refreshPasswordlessHintRunning:YES];
}

- (void)reportTransfer:(NSString *)message {
    NSString *previous = self.transferStatus.text;
    self.transferStatus.text = previous.length && previous.length < 2048 ?
        [NSString stringWithFormat:@"%@\n%@", previous, message] : message;
    self.transferStatus.hidden = NO;
    if (self.navigationController.topViewController == self)
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
}

- (void)updateTransferReview {
    WDWiFiTransferInbox *first = self.pendingSync.firstObject;
    self.reviewTransfer.hidden = !first;
    if (!first) return;
    NSString *title = [NSString stringWithFormat:@"确认导入 %@（待处理 %@）", first.name, @(self.pendingSync.count)];
    [self.reviewTransfer setTitle:title forState:UIControlStateNormal];
    self.reviewTransfer.accessibilityLabel = title;
}

- (void)confirmTransfer {
    WDWiFiTransferInbox *first=self.pendingSync.firstObject;
    if(!first||self.exchangeBusy||self.presentedViewController)return;
    if([first.name isEqual:@"import.json"]){
        self.exchangeBusy=YES;__weak typeof(self) weakSelf=self;
        [self.catalogQueue addOperationWithBlock:^{
            NSError *error=nil;NSDictionary *plan=[first previewLearningImportWithError:&error];
            [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                WDSettingsViewController *settings=weakSelf;if(!settings)return;
                settings.exchangeBusy=NO;
                if(settings.pendingSync.firstObject!=first)return;
                if(!plan){
                    [settings reportTransfer:error.localizedDescription?:@"V3 学习文件校验失败。"];
                    [settings.pendingSync removeObjectAtIndex:0];[settings.uploads removeObject:first];[settings updateTransferReview];return;
                }
                [settings showTransferConfirmation:first preview:plan];
            }];
        }];
        return;
    }
    [self showTransferConfirmation:first preview:nil];
}
- (void)showTransferConfirmation:(WDWiFiTransferInbox *)first preview:(NSDictionary *)preview {
    if(self.pendingSync.firstObject!=first||self.presentedViewController||self.navigationController.topViewController!=self)return;
    BOOL isFrequency = [first.name isEqual:@"frequency.json"] || [first.name isEqual:@"coca20000.json"];
    NSString *message = isFrequency ?
        @"请确认这是你刚刚发送的词频文件。校验通过后将原子替换本地 Documents/WordDrizzle/frequency.json，不会修改学习记录。" :
        (preview?[NSString stringWithFormat:@"V3 预览：新增 %@、更新 %@、跳过 %@、删除 %@、冲突 %@。\n确认后完整备份并合并，书架和位置不变。",preview[@"added"],preview[@"updated"],preview[@"skipped"],preview[@"removed"],preview[@"conflicts"]]:@"请确认刚发送的 YAML。导入前完整备份，词汇评级只补入未评级词。");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:first.name
        message:message
        preferredStyle:UIAlertControllerStyleAlert];
    self.confirmationAlert = alert;
    __weak typeof(self) weakSelf = self;
    void (^decide)(BOOL) = ^(BOOL accept) {
        WDSettingsViewController *settings = weakSelf;
        if (settings.pendingSync.firstObject != first) return;
        [settings.pendingSync removeObjectAtIndex:0];
        [settings updateTransferReview];
        if (accept) [settings installUpload:first confirmed:YES];
        else [settings.uploads removeObject:first];
    };
    [alert addAction:[UIAlertAction actionWithTitle:@"放弃此文件" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *choice) { decide(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:isFrequency ? @"校验并替换" : @"备份并导入" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *choice) { decide(YES); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)installUpload:(WDWiFiTransferInbox *)upload confirmed:(BOOL)confirmed {
    __weak typeof(self) weakSelf = self;
    void (^refresh)(void) = self.onLibraryChanged;
    BOOL isFrequency = [upload.name isEqual:@"frequency.json"] || [upload.name isEqual:@"coca20000.json"];
    [self.catalogQueue addOperationWithBlock:^{
        BOOL changed = NO;
        NSString *result = [upload installConfirmed:confirmed changed:&changed];
        if (changed && upload.dictionary) {
            [WDStorage notifyDictionaryCatalogChanged];
        }
        NSArray *catalog = changed && upload.dictionary ? [WDStorage dictionaryCatalog] : nil;
        NSDictionary *freqInfo = changed && isFrequency ? [WDStorage frequencyTableStatus] : nil;
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSettingsViewController *settings = weakSelf;
            if (catalog && settings) {
                // Preserve implicit choices too, when a new name sorts first.
                NSArray *old = settings.dictionaries;
                NSString *brief = [WDStorage briefDictionaryIDForCatalog:old];
                NSArray *details = [WDStorage detailDictionaryIDsForCatalog:old];
                if (brief && ![brief isEqual:[WDStorage briefDictionaryIDForCatalog:catalog]])
                    [WDStorage setBriefDictionaryID:brief];
                if (details.count && ![details isEqual:[WDStorage detailDictionaryIDsForCatalog:catalog]])
                    [WDStorage setDetailDictionaryIDs:details];
                settings.dictionaries = catalog;
                [settings showDictionariesFocusing:nil];
            }
            if (freqInfo && settings) [settings showFrequencyStatus:freqInfo];
            if (changed && refresh) refresh();
            if (!changed && !settings.view.window)
                [[NSUserDefaults standardUserDefaults] setObject:result forKey:@"wd.transfer.lastError"];
            if (![settings.uploads containsObject:upload]) return;
            [settings.uploads removeObject:upload];
            [settings reportTransfer:[NSString stringWithFormat:@"%@：%@", upload.name, result]];
        }];
    }];
}

- (void)stopTransfers:(NSNotification *)note {
    [self.transferServer stop];
    for (WDWiFiTransferInbox *file in self.uploads) file.cancelled = YES;
    [self.uploads removeAllObjects];
    [self.pendingSync removeAllObjects];
    [self updateTransferReview];
    if (self.confirmationAlert) [self.confirmationAlert dismissViewControllerAnimated:NO completion:nil];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.night ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *failure = [defaults stringForKey:@"wd.transfer.lastError"];
    if (failure) {
        [self reportTransfer:failure];
        [defaults removeObjectForKey:@"wd.transfer.lastError"];
    }
    NSInteger theme = WDCurrentReaderTheme();
    WDApplyNavigationBarTheme(self.navigationController.navigationBar, theme);
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Leave accepted book conversions on the shelf's serial queue.
    [self.transferServer stop];
    for (WDWiFiTransferInbox *file in self.pendingSync) file.cancelled = YES;
    [self.uploads removeObjectsInArray:self.pendingSync];
    [self.pendingSync removeAllObjects];
    [self updateTransferReview];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_transferServer stop];
    for (WDWiFiTransferInbox *file in _pendingSync) file.cancelled = YES;
}

- (void)showFrequencyStatus:(NSDictionary *)status {
    BOOL loaded = [status[@"loaded"] boolValue];
    BOOL exists = [status[@"exists"] boolValue];
    NSString *error = status[@"error"];
    NSString *filename = status[@"filename"];
    if (!filename.length) filename = @"frequency.json";
    NSString *text;
    if (loaded) {
        NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        NSString *countText = [formatter stringFromNumber:status[@"count"] ?: @0] ?: @"0";
        text = [NSString stringWithFormat:@"独立词频表已加载 · %@ 词（%@）%@",
            countText, filename, [status[@"hasDefinitions"] boolValue] ? @" · 含极简释义兜底" : @""];
        self.frequencyRemoveButton.hidden = NO;
    } else if (error.length) {
        text = [NSString stringWithFormat:@"独立词频表加载失败：%@。当前回退使用词典自带词频。", error];
        self.frequencyRemoveButton.hidden = !exists;
    } else {
        text = @"未安装独立词频表，当前回退使用词典自带词频。";
        self.frequencyRemoveButton.hidden = YES;
    }
    self.frequencyStatusLabel.text = text;
    self.frequencyStatusLabel.accessibilityLabel = text;
}

- (void)reloadFrequency {
    self.frequencyReloadButton.enabled = NO;
    self.frequencyStatusLabel.text = @"正在重新扫描独立词频表…";
    __weak typeof(self) weakSelf = self;
    [self.dictionaryQueryQueue addOperationWithBlock:^{
        [WDStorage reloadFrequencyTable];
        NSDictionary *status = [WDStorage frequencyTableStatus];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSettingsViewController *settings = weakSelf;
            if (!settings) return;
            settings.frequencyReloadButton.enabled = YES;
            [settings showFrequencyStatus:status];
            UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
                settings.frequencyStatusLabel.text ?: @"词频表扫描完成。");
        }];
    }];
}

- (void)confirmRemoveFrequency {
    if (self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"移除独立词频表"
        message:@"将删除 Documents/WordDrizzle/frequency.json，并回退使用词典自带词频。学习记录不受影响。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    void (^refresh)(void) = self.onLibraryChanged;
    [alert addAction:[UIAlertAction actionWithTitle:@"移除" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            WDSettingsViewController *settings = weakSelf;
            if (!settings) return;
            settings.frequencyRemoveButton.enabled = NO;
            [settings.dictionaryQueryQueue addOperationWithBlock:^{
                NSError *error = nil;
                BOOL ok = [WDStorage removeFrequencyJSONWithError:&error];
                NSDictionary *status = [WDStorage frequencyTableStatus];
                [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                    WDSettingsViewController *inner = weakSelf;
                    if (!inner) return;
                    inner.frequencyRemoveButton.enabled = YES;
                    [inner showFrequencyStatus:status];
                    if (ok && refresh) refresh();
                    NSString *notice = ok ? @"已移除独立词频表。" : (error.localizedDescription ?: @"未能移除独立词频表。");
                    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, notice);
                }];
            }];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

// Use the immutable catalog index as a button tag, never the displayed order
// or a possibly duplicated filename. Reorder only the detail track.
- (void)showDictionariesFocusing:(NSString *)focus {
    UIStackView *stack = self.dictionaryOptions;
    for (UIView *row in stack.arrangedSubviews) [row removeFromSuperview];
    NSArray *catalog = self.dictionaries;
    if (!catalog.count) {
        [stack addArrangedSubview:[self label:@"未发现外部词典，使用书内词典。将转换好的 .sqlite 放入 WordDrizzle/dictionaries，重新打开设置即可选择。" size:15]];
        return;
    }
    [stack addArrangedSubview:[self label:@"最多列出 16 本有效词典。未命中时尝试书内词典。" size:15]];
    NSString *brief = [WDStorage briefDictionaryIDForCatalog:catalog];
    NSArray *details = [WDStorage detailDictionaryIDsForCatalog:catalog];
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSString *key in details) {
        for (NSDictionary *item in catalog)
            if ([item[@"dictionaryID"] isEqual:key]) [ordered addObject:item];
    }
    for (NSDictionary *item in catalog)
        if (![details containsObject:item[@"dictionaryID"]]) [ordered addObject:item];

    for (NSInteger track = 0; track < 2; ++track) {
        NSString *heading = track ? @"点按详查 · 至少选一本，按下方顺序显示命中的词典" : @"行间极简 · 单选，只读取短释义和词频";
        [stack addArrangedSubview:[self label:heading size:15]];
        for (NSDictionary *item in (track ? ordered : catalog)) {
            NSString *key = item[@"dictionaryID"], *title = item[@"title"];
            NSUInteger position = [details indexOfObject:key];
            BOOL selected = track ? position != NSNotFound : [brief isEqual:key];
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            button.tag = [catalog indexOfObjectIdenticalTo:item];
            button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
            button.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
            NSString *mark = track ? (selected ? [NSString stringWithFormat:@"✓ %lu", (unsigned long)position+1] : @"＋") :
                                     (selected ? @"●" : @"○");
            [button setTitle:[NSString stringWithFormat:@"  %@  %@", mark, title] forState:UIControlStateNormal];
            if (selected) {
                button.accessibilityTraits |= UIAccessibilityTraitSelected;
                button.backgroundColor = [self.view.tintColor colorWithAlphaComponent:0.09];
            }
            button.accessibilityIdentifier = [NSString stringWithFormat:@"wd.dictionary.%@.%ld",
                track ? @"detail" : @"brief", (long)button.tag];
            button.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", track ? @"详查" : @"行间", title];
            if (track && selected)
                button.accessibilityValue = [NSString stringWithFormat:@"第 %lu 位", (unsigned long)position + 1];
            [button addTarget:self action:track ? @selector(toggleDetail:) : @selector(chooseBrief:)
                forControlEvents:UIControlEventTouchUpInside];
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[button]];
            row.spacing = 4;
            [row.heightAnchor constraintEqualToConstant:44].active = YES;
            if (track && selected && details.count > 1) {
                for (NSInteger d = -1; d <= 1; d += 2) {
                    UIButton *move = [UIButton buttonWithType:UIButtonTypeSystem];
                    move.tag = button.tag;
                    NSString *action = d < 0 ? @"上移" : @"下移";
                    [move setTitle:action forState:UIControlStateNormal];
                    move.accessibilityIdentifier = [button.accessibilityIdentifier
                        stringByAppendingString:d < 0 ? @".up" : @".down"];
                    move.accessibilityLabel = [action stringByAppendingString:title];
                    move.enabled = d < 0 ? position > 0 : position+1 < details.count;
                    [move addTarget:self action:d < 0 ? @selector(moveUp:) : @selector(moveDown:)
                        forControlEvents:UIControlEventTouchUpInside];
                    [move.widthAnchor constraintEqualToConstant:44].active = YES;
                    [row addArrangedSubview:move];
                }
            }
            [stack addArrangedSubview:row];
            if ([button.accessibilityIdentifier isEqual:focus])
                UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, button);
        }
    }
}

- (void)chooseBrief:(UIButton *)sender {
    [WDStorage setBriefDictionaryID:self.dictionaries[sender.tag][@"dictionaryID"]];
    [self showDictionariesFocusing:sender.accessibilityIdentifier];
}

- (void)toggleDetail:(UIButton *)sender { [self changeDetail:sender delta:0]; }
- (void)moveUp:(UIButton *)sender { [self changeDetail:sender delta:-1]; }
- (void)moveDown:(UIButton *)sender { [self changeDetail:sender delta:1]; }

- (void)changeDetail:(UIButton *)sender delta:(NSInteger)delta {
    NSString *key = self.dictionaries[sender.tag][@"dictionaryID"];
    NSMutableArray *keys = [[WDStorage detailDictionaryIDsForCatalog:self.dictionaries] mutableCopy];
    NSUInteger old = [keys indexOfObject:key];
    if (delta) {
        if (old == NSNotFound || (delta < 0 ? old == 0 : old+1 >= keys.count)) return;
        [keys exchangeObjectAtIndex:old withObjectAtIndex:delta < 0 ? old-1 : old+1];
    } else if (old == NSNotFound) [keys addObject:key];
    else if (keys.count > 1) [keys removeObjectAtIndex:old];
    else {
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"请至少保留一本详查词典。");
        return;
    }
    [WDStorage setDetailDictionaryIDs:keys];
    [self showDictionariesFocusing:[NSString stringWithFormat:@"wd.dictionary.detail.%ld", (long)sender.tag]];
}

static NSArray<NSNumber *> *WDLevels(void) {
    return @[@0, @3000, @6000, @10000, @20000];
}

static NSInteger WDNormalizedSettingsLevel(NSInteger level) {
    if (level == 2000 || level == 3000) return 3000;
    if (level == 5000 || level == 6000) return 6000;
    if (level == 9000 || level == 10000) return 10000;
    if (level == 15000 || level == 20000) return 20000;
    return 0;
}

static NSArray<NSNumber *> *WDSpeechRates(void) {
    return @[@(0.40f), @(0.48f), @(0.55f)];
}

static NSArray<NSString *> *WDSpeechAccents(void) {
    return @[@"en-US", @"en-GB"];
}

- (void)addLookupFontSizeTo:(UIStackView *)items {
    UILabel *caption = [self label:@"查词字号" size:16];
    caption.isAccessibilityElement = NO;
    UIButton *minus = [UIButton buttonWithType:UIButtonTypeSystem];
    [minus setTitle:@"A-" forState:UIControlStateNormal];
    minus.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    minus.accessibilityIdentifier = @"wd.lookup.fontSize.decrease";
    minus.accessibilityLabel = @"减小查词字号";
    minus.layer.cornerRadius = 6;
    minus.layer.borderWidth = 0.5;
    minus.layer.borderColor = WDSettingsColor(self.night ? @"#475569" : @"#CBD5E1").CGColor;
    [minus.widthAnchor constraintEqualToConstant:48].active = YES;
    [minus.heightAnchor constraintEqualToConstant:36].active = YES;
    [minus addTarget:self action:@selector(decreaseLookupFontSize) forControlEvents:UIControlEventTouchUpInside];

    UILabel *value = [self label:@"17 pt" size:16];
    value.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightMedium];
    value.textAlignment = NSTextAlignmentCenter;
    value.accessibilityIdentifier = @"wd.lookup.fontSize";
    [value.widthAnchor constraintEqualToConstant:60].active = YES;

    UIButton *plus = [UIButton buttonWithType:UIButtonTypeSystem];
    [plus setTitle:@"A+" forState:UIControlStateNormal];
    plus.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    plus.accessibilityIdentifier = @"wd.lookup.fontSize.increase";
    plus.accessibilityLabel = @"增大查词字号";
    plus.layer.cornerRadius = 6;
    plus.layer.borderWidth = 0.5;
    plus.layer.borderColor = WDSettingsColor(self.night ? @"#475569" : @"#CBD5E1").CGColor;
    [plus.widthAnchor constraintEqualToConstant:48].active = YES;
    [plus.heightAnchor constraintEqualToConstant:36].active = YES;
    [plus addTarget:self action:@selector(increaseLookupFontSize) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *controls = [[UIStackView alloc] initWithArrangedSubviews:@[minus, value, plus]];
    controls.alignment = UIStackViewAlignmentCenter;
    controls.spacing = 8;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[caption, controls]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [items addArrangedSubview:row];
    self.lookupFontSizeLabel = value;
    self.lookupFontMinusButton = minus;
    self.lookupFontPlusButton = plus;
    [self refreshLookupFontSize];
}

- (NSInteger)currentLookupFontSize {
    NSInteger size = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.lookup.fontSize"];
    return (size >= 14 && size <= 26) ? size : 17;
}

- (void)refreshLookupFontSize {
    NSInteger size = [self currentLookupFontSize];
    NSString *text = [NSString stringWithFormat:@"%ld pt", (long)size];
    self.lookupFontSizeLabel.text = text;
    self.lookupFontSizeLabel.accessibilityLabel = [@"查词字号 " stringByAppendingString:text];
    self.lookupFontMinusButton.enabled = size > 14;
    self.lookupFontPlusButton.enabled = size < 26;
}

- (void)decreaseLookupFontSize { [self adjustLookupFontSize:-1]; }
- (void)increaseLookupFontSize { [self adjustLookupFontSize:1]; }

- (void)adjustLookupFontSize:(NSInteger)delta {
    NSInteger current = [self currentLookupFontSize];
    NSInteger next = MIN(26, MAX(14, current + delta));
    if (next == current) return;
    [[NSUserDefaults standardUserDefaults] setInteger:next forKey:@"wd.lookup.fontSize"];
    [self refreshLookupFontSize];
}

- (void)addSwitch:(NSString *)title key:(NSString *)key to:(UIStackView *)items {
    UISwitch *toggle = [[UISwitch alloc] init];
    toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:key];
    toggle.onTintColor = WDSettingsColor(@"#2563EB");
    toggle.accessibilityIdentifier = key;
    toggle.accessibilityLabel = title;
    [toggle addTarget:self action:@selector(changeSwitch:) forControlEvents:UIControlEventValueChanged];
    UILabel *caption = [self label:title size:16];
    caption.isAccessibilityElement = NO;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[caption, toggle]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [items addArrangedSubview:row];
}

- (void)changeSwitch:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:sender.accessibilityIdentifier];
}

- (UISegmentedControl *)addChoice:(NSString *)title key:(NSString *)key
                          choices:(NSArray<NSString *> *)choices to:(UIStackView *)items {
    UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:choices];
    if (title.length) [items addArrangedSubview:[self label:title size:16]];
    control.accessibilityIdentifier = key;
    control.accessibilityLabel = title;
    NSInteger index = [[NSUserDefaults standardUserDefaults] integerForKey:key];
    if ([key isEqualToString:@"wd.reader.userLevel"]) {
        index = (NSInteger)[WDLevels() indexOfObject:@(WDNormalizedSettingsLevel(index))];
    } else if ([key isEqualToString:@"wd.reader.glossHideMode"]) {
        id stored = [[NSUserDefaults standardUserDefaults] objectForKey:key];
        index = [stored isKindOfClass:[NSNumber class]] ? [stored integerValue] : 1;
        if (index < 0 || index > 2) index = 1;
    } else if ([key isEqualToString:@"wd.speech.rate"]) {
        id stored = [[NSUserDefaults standardUserDefaults] objectForKey:key];
        float rate = [stored isKindOfClass:[NSNumber class]] ? [stored floatValue] : 0.48f;
        NSArray<NSNumber *> *rates = WDSpeechRates();
        NSInteger best = 1;
        float bestDiff = fabsf(rate - rates[1].floatValue);
        for (NSUInteger i = 0; i < rates.count; ++i) {
            float diff = fabsf(rate - rates[i].floatValue);
            if (diff < bestDiff) {
                bestDiff = diff;
                best = (NSInteger)i;
            }
        }
        index = best;
    } else if ([key isEqualToString:@"wd.speech.accent"]) {
        NSString *accent = [[NSUserDefaults standardUserDefaults] stringForKey:key];
        index = [accent caseInsensitiveCompare:@"en-GB"] == NSOrderedSame ? 1 : 0;
    }
    if (index < 0 || index >= (NSInteger)choices.count) index = [key isEqualToString:@"wd.reader.glossSize"] ? 1 : 0;
    control.selectedSegmentIndex = index;
    [control.heightAnchor constraintEqualToConstant:44].active = YES;
    [control addTarget:self action:@selector(changeChoice:) forControlEvents:UIControlEventValueChanged];
    [items addArrangedSubview:control];
    return control;
}

- (void)changeChoice:(UISegmentedControl *)sender {
    NSInteger index = sender.selectedSegmentIndex;
    if (index < 0) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *key = sender.accessibilityIdentifier;
    if ([key isEqualToString:@"wd.reader.tapPaging"]) {
        [defaults setBool:index == 1 forKey:key];
    } else if ([key isEqualToString:@"wd.reader.userLevel"]) {
        [defaults setObject:WDLevels()[index] forKey:key];
    } else if ([key isEqualToString:@"wd.reader.glossSize"] || [key isEqualToString:@"wd.reader.glossHideMode"]) {
        [defaults setInteger:index forKey:key];
    } else if ([key isEqualToString:@"wd.speech.rate"]) {
        [defaults setFloat:WDSpeechRates()[index].floatValue forKey:key];
    } else if ([key isEqualToString:@"wd.speech.accent"]) {
        [defaults setObject:WDSpeechAccents()[index] forKey:key];
    } else {
        BOOL vocab = [key isEqualToString:WDPaletteKey(YES)];
        if (index == 3 && !WDSettingsCustomPalette(vocab)) {
            [defaults setObject:[self editablePalette:vocab] forKey:WDCustomKey(vocab)];
        }
        [defaults setInteger:index forKey:key];
        [self refreshPreview:vocab];
    }
}

- (void)addPalette:(BOOL)vocab toStack:(UIStackView *)stack {
    NSString *title = vocab ? @"生词调色板" : @"词频调色板";
    UIStackView *card = [self addCard:title toStack:stack];
    NSArray *choices = vocab ? @[@"经典彩", @"清新绿", @"研读蓝", @"自定义"] :
                               @[@"经典蓝", @"翠绿", @"日落", @"自定义"];
    UISegmentedControl *picker = [self addChoice:nil key:WDPaletteKey(vocab) choices:choices to:card];
    picker.accessibilityLabel = title;
    if (picker.selectedSegmentIndex == 3 && !WDSettingsCustomPalette(vocab)) picker.selectedSegmentIndex = 0;
    [self.selectors addObject:picker];
    UIStackView *preview = [[UIStackView alloc] init];
    preview.distribution = UIStackViewDistributionFillEqually;
    preview.spacing = 6;
    [preview.heightAnchor constraintEqualToConstant:50].active = YES;
    NSArray *labels = vocab ? @[@"1", @"2", @"3", @"4", @"5", @"w", @"i"] :
                              @[@"1–3k", @"3k–6k", @"6k–10k", @"10k–20k", @"20k+"];
    for (NSUInteger i = 0; i < labels.count; ++i) {
        UIButton *swatch = [UIButton buttonWithType:UIButtonTypeCustom];
        [swatch setTitle:labels[i] forState:UIControlStateNormal];
        swatch.titleLabel.font = [UIFont boldSystemFontOfSize:15];
        swatch.tag = (vocab ? 10 : 0) + i;
        swatch.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，编辑颜色", title, labels[i]];
        swatch.accessibilityIdentifier = [NSString stringWithFormat:@"%@.%@", WDCustomKey(vocab), @(i)];
        [swatch addTarget:self action:@selector(editSwatch:) forControlEvents:UIControlEventTouchUpInside];
        [preview addArrangedSubview:swatch];
    }
    [self.previews addObject:preview];
    [card addArrangedSubview:preview];
    [self refreshPreview:vocab];
    [card addArrangedSubview:[self label:vocab ?
        @"点色块编辑自定义配色。w、i 默认透明，可单独设置或恢复透明。" :
        @"点色块编辑自定义配色。切换预设不会删除已保存的自定义颜色。" size:14]];
}

- (NSMutableArray<NSString *> *)editablePalette:(BOOL)vocab {
    // Always edit the saved custom slot, if any; selecting a preset is non-destructive.
    NSArray *old = WDSettingsCustomPalette(vocab);
    if (old) return [old mutableCopy];
    // The segment may already say Custom. Read the previously active preset.
    NSInteger active = [[NSUserDefaults standardUserDefaults] integerForKey:WDPaletteKey(vocab)];
    NSMutableArray *colors = [WDSettingsPalette(vocab, active) mutableCopy];
    if (vocab && colors.count == 5) [colors addObjectsFromArray:@[@"transparent", @"transparent"]];
    return colors;
}

static CGFloat WDLinear(CGFloat component) {
    return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4);
}

- (void)refreshPreview:(BOOL)vocab {
    NSArray *colors = WDSettingsPalette(vocab, self.selectors[vocab].selectedSegmentIndex);
    NSArray *buttons = self.previews[vocab].arrangedSubviews;
    for (NSUInteger i = 0; i < buttons.count; ++i) {
        UIButton *button = buttons[i];
        NSString *hex = i < colors.count ? colors[i] : nil;
        UIColor *color = WDSettingsColor(hex);
        button.backgroundColor = color ?: WDSettingsColor(self.night ? @"#374151" : @"#F3F4F6");
        button.accessibilityValue = color ? hex : @"透明";
        CGFloat r = 0, g = 0, b = 0;
        [button.backgroundColor getRed:&r green:&g blue:&b alpha:NULL];
        CGFloat luminance = 0.2126 * WDLinear(r) + 0.7152 * WDLinear(g) + 0.0722 * WDLinear(b);
        UIColor *ink = luminance > 0.179 ? [UIColor blackColor] : [UIColor whiteColor];
        [button setTitleColor:ink forState:UIControlStateNormal];
    }
}

- (void)refreshGlossButton {
    NSString *hex = [[NSUserDefaults standardUserDefaults] stringForKey:@"wd.reader.glossColor"];
    NSString *value = WDSettingsColor(hex) ? hex : @"跟随主题";
    self.glossColorButton.accessibilityLabel = @"编辑译文颜色";
    self.glossColorButton.accessibilityValue = value;
    [self.glossColorButton setTitle:[@"译文颜色 · " stringByAppendingString:value] forState:UIControlStateNormal];
}

- (void)editGlossColor {
    NSString *key = @"wd.reader.glossColor";
    NSString *hex = [[NSUserDefaults standardUserDefaults] stringForKey:key];
    __weak WDSettingsViewController *weakSelf = self;
    [self editHex:@"译文颜色" current:WDSettingsColor(hex) ? hex : (self.night ? @"#96D1C7" : @"#174D40")
         reset:@"跟随主题" save:^(NSString *value) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (value) [defaults setObject:value forKey:key];
        else [defaults removeObjectForKey:key];
        [weakSelf refreshGlossButton];
    }];
}

- (void)editSwatch:(UIButton *)sender {
    BOOL vocab = sender.tag >= 10;
    NSUInteger index = sender.tag % 10;
    NSMutableArray *colors = [self editablePalette:vocab];
    NSString *title = [NSString stringWithFormat:@"自定义%@ · %@", vocab ? @"生词" : @"词频", sender.currentTitle];
    __weak WDSettingsViewController *weakSelf = self;
    [self editHex:title current:colors[index] reset:(vocab && index >= 5) ? @"透明" : nil save:^(NSString *value) {
        colors[index] = value ?: @"transparent";
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setObject:colors forKey:WDCustomKey(vocab)];
        [defaults setInteger:3 forKey:WDPaletteKey(vocab)];
        weakSelf.selectors[vocab].selectedSegmentIndex = 3;
        [weakSelf refreshPreview:vocab];
    }];
}

- (void)editHex:(NSString *)title current:(NSString *)current reset:(NSString *)reset save:(void (^)(NSString *))save {
    if (self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:@"请输入六位颜色值，例如 #2563EB。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = WDSettingsColor(current) ? current : @"";
        field.placeholder = @"#RRGGBB";
        field.keyboardType = UIKeyboardTypeASCIICapable;
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.accessibilityIdentifier = @"wd.settings.color.hex";
        field.accessibilityLabel = @"十六进制颜色值";
        [field addTarget:self action:@selector(checkHex:) forControlEvents:UIControlEventEditingChanged];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    if (reset) [alert addAction:[UIAlertAction actionWithTitle:reset style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { save(nil); }]];
    __weak UITextField *field = alert.textFields.firstObject;
    UIAlertAction *apply = [UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) {
            NSString *value = field.text;
            if (WDSettingsColor(value)) save(value.uppercaseString);
        }];
    apply.enabled = WDSettingsColor(field.text) != nil;
    self.saveColorAction = apply;
    [alert addAction:apply];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)checkHex:(UITextField *)field {
    UIAlertController *editor = (UIAlertController *)self.presentedViewController;
    if ([editor isKindOfClass:[UIAlertController class]] && editor.textFields.firstObject == field)
        self.saveColorAction.enabled = WDSettingsColor(field.text) != nil;
}
@end
