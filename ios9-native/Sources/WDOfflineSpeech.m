#import "WDOfflineSpeech.h"
#import <AVFoundation/AVSpeechSynthesis.h>

NSString * const WDSpeechRateDefaultsKey = @"wd.speech.rate";
NSString * const WDSpeechAccentDefaultsKey = @"wd.speech.accent";

static const float WDDefaultSpeechRate = 0.48f;

static float WDClampSpeechRate(float rate) {
    float minRate = AVSpeechUtteranceMinimumSpeechRate;
    float maxRate = AVSpeechUtteranceMaximumSpeechRate;
    if (!(rate > 0)) rate = WDDefaultSpeechRate;
    if (rate < minRate) return minRate;
    if (rate > maxRate) return maxRate;
    return rate;
}

// Only the selected English text goes to the system voice. Strip other
// scripts and controls without joining the words on opposite sides of them.
// Work on a bounded copy, never mutate a stored sentence or UTF-16 anchor.
static NSUInteger WDSpeechFilter(unichar *text, NSUInteger count, BOOL clipped) {
    NSUInteger used = 0, boundary = 0;
    NSUInteger firstLetter = NSNotFound;
    for (NSUInteger i = 0; i < count; ++i) {
        unichar c = text[i];
        if (c == 0x2019 || c == 0x2018) c = 0x27;
        if (c == 0x2013 || c == 0x2014) c = '-';
        // Preserve accented names in e.g. “Zoë’s café”.
        BOOL letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= 0xc0 && c <= 0x24f && c != 0xd7 && c != 0xf7);
        if (letter && firstLetter == NSNotFound) firstLetter = used;
        if (!letter && !(c >= '0' && c <= '9') && c != 0x27 && c != '-' &&
            c != '.' && c != ',' && c != '?' && c != '!' && c != ':' && c != ';') {
            if (!used || text[used - 1] == ' ') continue;
            boundary = used;
            c = ' ';
        }
        text[used++] = c;
    }
    if (clipped && boundary) used = boundary;
    while (used && text[used - 1] == ' ') --used;
    return firstLetter < used ? used : 0;
}

static NSString *WDSpeechText(NSString *source, NSUInteger limit) {
    unichar text[512];
    NSUInteger count = MIN(source.length, MIN(limit, (NSUInteger)512));
    [source getCharacters:text range:NSMakeRange(0, count)];
    return [NSString stringWithCharacters:text length:WDSpeechFilter(text, count, source.length > count)];
}

static AVSpeechSynthesisVoice *WDInstalledVoice(NSString *preferredAccent) {
    NSString *wanted = [preferredAccent isKindOfClass:[NSString class]] ? preferredAccent : @"en-US";
    NSString *alternate = [wanted caseInsensitiveCompare:@"en-GB"] == NSOrderedSame ? @"en-US" : @"en-GB";
    AVSpeechSynthesisVoice *alternateMatch = nil;
    AVSpeechSynthesisVoice *anyEnglish = nil;
    for (AVSpeechSynthesisVoice *candidate in [AVSpeechSynthesisVoice speechVoices]) {
        NSString *lang = [candidate.language stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
        if (!lang.length || !candidate.identifier.length) continue;
        NSString *lower = lang.lowercaseString;
        if (![lower isEqualToString:@"en"] && ![lower hasPrefix:@"en-"]) continue;
        // iOS 9 returns nil for a known but not installed voice identifier.
        AVSpeechSynthesisVoice *voice = [AVSpeechSynthesisVoice voiceWithIdentifier:candidate.identifier];
        if (!voice) continue;
        if ([lang caseInsensitiveCompare:wanted] == NSOrderedSame) return voice;
        if (!alternateMatch && [lang caseInsensitiveCompare:alternate] == NSOrderedSame) alternateMatch = voice;
        if (!anyEnglish) anyEnglish = voice;
    }
    return alternateMatch ?: anyEnglish;
}

@interface WDOfflineSpeech ()
@property (nonatomic, strong) UIButton *wordButton;
@property (nonatomic, strong) UIButton *sentenceButton;
@property (nonatomic, strong) UIButton *stopButton;
@property (nonatomic, copy) NSString *wordText;
@property (nonatomic, copy) NSString *sentenceText;
@property (nonatomic) BOOL excerpt;
@end

@implementation WDOfflineSpeech

static AVSpeechSynthesizer *player;
static __weak WDOfflineSpeech *speaker;

+ (void)initialize {
    if (self == [WDOfflineSpeech class]) {
        [[NSUserDefaults standardUserDefaults] registerDefaults:@{
            WDSpeechRateDefaultsKey: @(WDDefaultSpeechRate),
            WDSpeechAccentDefaultsKey: @"en-US"
        }];
    }
}

+ (float)preferredRate {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:WDSpeechRateDefaultsKey];
    float raw = [stored isKindOfClass:[NSNumber class]] ? [stored floatValue] : WDDefaultSpeechRate;
    return WDClampSpeechRate(raw);
}

+ (NSString *)preferredAccent {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:WDSpeechAccentDefaultsKey];
    if ([stored isKindOfClass:[NSString class]]) {
        NSString *trimmed = [(NSString *)stored stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed caseInsensitiveCompare:@"en-GB"] == NSOrderedSame) return @"en-GB";
        if ([trimmed caseInsensitiveCompare:@"en-US"] == NSOrderedSame) return @"en-US";
    }
    return @"en-US";
}

+ (instancetype)controlsForWord:(NSString *)word sentence:(NSString *)sentence {
    WDOfflineSpeech *row = [[self alloc] initWithFrame:CGRectZero];
    row.wordButton = [row addButton:@"朗读单词" identifier:@"wd.speech.word" action:@selector(speak:)];
    row.sentenceButton = [row addButton:@"朗读原句" identifier:@"wd.speech.sentence" action:@selector(speak:)];
    row.stopButton = [row addButton:@"停止" identifier:@"wd.speech.stop" action:@selector(stopPlayback)];
    row.stopButton.accessibilityLabel = @"停止朗读";
    row.distribution = UIStackViewDistributionFillEqually;
    row.spacing = 4;
    NSLayoutConstraint *height = [row.heightAnchor constraintEqualToConstant:44];
    height.priority = 999;
    height.active = YES;
    [row setWord:word sentence:sentence];
    return row;
}

- (UIButton *)addButton:(NSString *)title identifier:(NSString *)identifier action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.accessibilityIdentifier = identifier;
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    [button setTitle:title forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addArrangedSubview:button];
    return button;
}

- (void)identifyVocabularyRow:(NSInteger)row {
    self.wordButton.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.speech.word.%ld", (long)row];
    self.sentenceButton.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.speech.sentence.%ld", (long)row];
    self.stopButton.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.speech.stop.%ld", (long)row];
}

- (void)resetTitles {
    self.wordButton.accessibilityLabel = @"朗读单词";
    self.sentenceButton.accessibilityLabel = self.excerpt ? @"朗读原句节选" : @"朗读原句";
    [self.wordButton setTitle:@"朗读单词" forState:UIControlStateNormal];
    [self.sentenceButton setTitle:self.excerpt ? @"朗读节选" : @"朗读原句"
                         forState:UIControlStateNormal];
}

- (void)setWord:(NSString *)word sentence:(NSString *)sentence {
    if (self == speaker) [WDOfflineSpeech stop];
    self.wordText = WDSpeechText(word, 96);
    self.sentenceText = WDSpeechText(sentence, 512);
    self.excerpt = sentence.length > 512;
    self.sentenceButton.accessibilityHint = self.excerpt ? @"原句较长，仅朗读开头部分" : nil;
    self.wordButton.enabled = self.wordText.length > 0;
    self.sentenceButton.enabled = self.sentenceText.length > 0;
    [self resetTitles];
}

- (void)speak:(UIButton *)button {
    NSString *text = button == self.wordButton ? self.wordText : self.sentenceText;
    if (!text.length) return;
    [WDOfflineSpeech stop];
    AVSpeechSynthesisVoice *voice = WDInstalledVoice([WDOfflineSpeech preferredAccent]);
    if (voice && !player) player = [[AVSpeechSynthesizer alloc] init];
    if (!voice || !player) {
        button.accessibilityLabel = button == self.wordButton ? @"单词朗读不可用" : @"原句朗读不可用";
        [button setTitle:@"语音不可用" forState:UIControlStateNormal];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"英语语音不可用，请检查系统已安装的语音。");
        return;
    }
    [self resetTitles];
    AVSpeechUtterance *utterance = [AVSpeechUtterance speechUtteranceWithString:text];
    utterance.voice = voice;
    utterance.rate = [WDOfflineSpeech preferredRate];
    speaker = self;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(resignActive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    [player speakUtterance:utterance];
}

- (void)resignActive:(NSNotification *)note { [WDOfflineSpeech stop]; }
- (void)stopPlayback { [WDOfflineSpeech stop]; }

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window && self == speaker) [WDOfflineSpeech stop];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

+ (void)stop {
    WDOfflineSpeech *active = speaker;
    if (active) [[NSNotificationCenter defaultCenter] removeObserver:active
        name:UIApplicationWillResignActiveNotification object:nil];
    speaker = nil;
    [player stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
}
@end
