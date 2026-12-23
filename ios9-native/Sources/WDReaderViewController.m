#import "AppDelegate.h"
#import "WDReaderViewController.h"
#import "WDSettingsViewController.h"
#import "WDDictionaryUI.h"
#import "WDStorage.h"
#import "WDOfflineSpeech.h"
#import "WDReaderNavigator.h"
#import "WDTextLayout.h"
#import "WDBookMedia.h"
#import "WDImagePreviewViewController.h"
#import "WDBenchLogger.h"
#import "WDGlossLayoutManager.h"
#import <math.h>
#import <QuartzCore/QuartzCore.h>

static NSArray<NSString *> *WDRatings(void) {
    return @[@"1", @"2", @"3", @"4", @"5", @"w", @"i"];
}

static NSArray<NSNumber *> *WDWordLevels(void) {
    return @[@0, @3000, @6000, @10000, @20000];
}

static NSInteger WDNormalizedWordLevel(NSInteger level) {
    if (level == 2000 || level == 3000) return 3000;
    if (level == 5000 || level == 6000) return 6000;
    if (level == 9000 || level == 10000) return 10000;
    if (level == 15000 || level == 20000) return 20000;
    return 0;
}

static BOOL WDHasASCIILetter(NSString *word) {
    for (NSUInteger i = 0; i < word.length; ++i) {
        unichar c = [word characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return YES;
    }
    return NO;
}

enum { WDPhraseMargin = 512 };

// Only horizontal whitespace can join two tokens. Never cross punctuation,
// a paragraph break, or two touching tokens split by the tokenizer.
static BOOL WDCanJoin(NSString *text, NSRange left, NSRange right) {
    NSUInteger end = NSMaxRange(left);
    if (end >= right.location) return NO;
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    for (NSUInteger i = end; i < right.location; ++i)
        if (![space characterIsMember:[text characterAtIndex:i]]) return NO;
    return YES;
}

// Probing the two buttons must not scan the chapter. Reject a token clipped
// by the search bound rather than making a key out of a partial word.
static NSRange WDNeighbor(NSString *text, NSRange sentence, NSRange selection, BOOL before) {
    NSRange none = NSMakeRange(NSNotFound, 0);
    NSUInteger start = before ? selection.location - MIN(selection.location - sentence.location, WDPhraseMargin)
                              : NSMaxRange(selection);
    NSUInteger end = before ? selection.location : MIN(NSMaxRange(sentence), start + WDPhraseMargin);
    if (start >= end) return none;
    NSRange search = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end - start)];
    __block NSRange result = none;
    [text enumerateSubstringsInRange:search options:NSStringEnumerationByWords |
        NSStringEnumerationSubstringNotRequired | (before ? NSStringEnumerationReverse : 0)
        usingBlock:^(NSString *substring, NSRange word, NSRange enclosing, BOOL *stop) {
            *stop = YES;
            if (before) {
                if (word.location == search.location && search.location > sentence.location) return;
                if (WDCanJoin(text, word, selection)) result = word;
            } else {
                if (NSMaxRange(word) == NSMaxRange(search) && NSMaxRange(search) < NSMaxRange(sentence)) return;
                if (WDCanJoin(text, selection, word)) result = word;
            }
        }];
    return result;
}

static NSString *WDShortGloss(NSString *brief) {
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@";；,，\r\n"];
    brief = [brief stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange stop = [brief rangeOfCharacterFromSet:separators];
    if (stop.location != NSNotFound) brief = [brief substringToIndex:stop.location];
    NSUInteger end = 0;
    for (NSUInteger i = 0; i < 8 && end < brief.length; i++)
        end = NSMaxRange([brief rangeOfComposedCharacterSequenceAtIndex:end]);
    return [brief substringToIndex:end];
}

static NSString *WDDefinition(NSDictionary *entry) {
    NSString *detail = entry[@"detail_text"];
    if (detail.length) return detail;
    NSString *brief = entry[@"brief_zh"];
    NSString *json = entry[@"detail_json"];
    if (json.length) {
        id parsed = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
            options:NSJSONReadingAllowFragments error:NULL];
        if ([parsed isKindOfClass:[NSString class]]) detail = parsed;
        else if ([parsed isKindOfClass:[NSArray class]] || [parsed isKindOfClass:[NSDictionary class]]) {
            if ([parsed count]) {
                NSData *pretty = [NSJSONSerialization dataWithJSONObject:parsed options:NSJSONWritingPrettyPrinted error:NULL];
                detail = [[NSString alloc] initWithData:pretty encoding:NSUTF8StringEncoding];
            }
        }
    }
    if (detail.length) return brief.length ? [NSString stringWithFormat:@"%@\n\n%@", brief, detail] : detail;
    return brief.length ? brief : @"词典未收录，可直接标记。";
}

// An off-screen illustration owns neither a decoded bitmap nor a pending job.
@interface WDReaderPicture : UIButton
@property(nonatomic, strong) NSOperation *request;
@property(nonatomic, copy) NSString *assetID;
@property(nonatomic) NSUInteger pixels;
@end
@implementation WDReaderPicture
- (void)dealloc { [_request cancel]; }
@end

// A swipe that starts on an image should scroll the chapter, not pin a button.
@interface WDChapterView : UITextView
@end
@implementation WDChapterView
- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    return [view isKindOfClass:[WDReaderPicture class]] || [super touchesShouldCancelInContentView:view];
}
@end

@interface WDReaderViewController () <UITextViewDelegate, UIPopoverPresentationControllerDelegate, NSLayoutManagerDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, WDReaderPicture *> *pictureViews;
@property (nonatomic, strong, nullable) NSNumber *openingSourceIndex;
@property (nonatomic, strong) WDStorage *storage;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *chapters;
@property (nonatomic) NSUInteger currentChapter;
@property (nonatomic, strong, nullable) WDTextLayout *chapterLayout;
@property (nonatomic, strong, nullable) WDTextLayout *initialLayout;
@property (nonatomic, strong) UITextView *reader;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UIButton *previousButton;
@property (nonatomic, strong) UIButton *nextButton;
@property (nonatomic, strong) UILabel *chapterProgress;
@property (nonatomic, strong) UILabel *chapterTitle;
@property (nonatomic, strong) UIProgressView *chapterMeter;
@property (nonatomic) NSInteger chapterPercent;
@property (nonatomic) BOOL tapPaging;
@property (nonatomic) NSRange dragAnchor;
@property (nonatomic) NSRange dragRange;
@property (nonatomic) CGPoint dragPoint;
@property (nonatomic, strong) CADisplayLink *dragLink;
@property (nonatomic, strong) CAShapeLayer *dragLayer;
@property (nonatomic, weak) WDTextLayout *dragLayout;
@property (nonatomic, strong) NSMutableDictionary *definitionCache;
@property (nonatomic) BOOL immersive;
@property (nonatomic) BOOL rotating;
// Preserve the original character, not a progressively earlier line start after every reflow.
@property (nonatomic, strong, nullable) NSNumber *restoredAnchor;
@property (nonatomic) CGFloat restoredY;
@property (nonatomic, strong) UIButton *chapterEndButton;
@property (nonatomic, strong) UIView *lookupCard;
@property (nonatomic, strong) UIView *lookupTopBorder;
@property (nonatomic, strong) UIStackView *lookupHeaderRow;
@property (nonatomic, strong) UIStackView *lookupTitleRow;
@property (nonatomic, strong) UIStackView *lookupHeaderControls;
@property (nonatomic, strong) UIStackView *lookupCompactSpeechRow;
@property (nonatomic, strong) UIStackView *lookupBottomBar;
@property (nonatomic, strong) UIStackView *lookupExpandRow;
@property (nonatomic, strong) UILabel *lookupWord;
@property (nonatomic, strong) UILabel *lookupRank;
@property (nonatomic, strong) UILabel *lookupSourceBadge;
@property (nonatomic, strong) UILabel *lookupExcerpt;
@property (nonatomic, strong) UIButton *lookupFontMinus;
@property (nonatomic, strong) UIButton *lookupFontPlus;
@property (nonatomic, strong) UIButton *lookupExpandButton;
@property (nonatomic, strong) UIButton *lookupCloseButton;
@property (nonatomic, strong) NSLayoutConstraint *lookupCardHeight;
@property (nonatomic, strong) NSLayoutConstraint *lookupHeaderHeight;
@property (nonatomic, strong) NSLayoutConstraint *lookupCompactSpeechHeight;
@property (nonatomic, strong) NSLayoutConstraint *lookupBottomHeight;
@property (nonatomic, strong) NSLayoutConstraint *lookupExpandRowHeight;
@property (nonatomic, strong) NSLayoutConstraint *lookupRatingsHeight;
@property (nonatomic, strong) NSLayoutConstraint *lookupExtendLeftWidth;
@property (nonatomic, strong) NSLayoutConstraint *lookupExtendRightWidth;
@property (nonatomic) NSInteger lookupFontSize;
@property (nonatomic) BOOL lookupExpanded;
@property (nonatomic) BOOL lookupExcerptExpanded;
@property (nonatomic) BOOL lookupCompactMode;
@property (nonatomic) BOOL lookupLayoutInitialized;
@property (nonatomic, strong) WDOfflineSpeech *speech;
@property (nonatomic, strong) UIStackView *lookupRatings;
@property (nonatomic) NSRange lookupSentence;
@property (nonatomic) NSUInteger lookupWordCount;
@property (nonatomic, strong) UIButton *extendLeft;
@property (nonatomic, strong) UIButton *extendRight;
@property (nonatomic, copy, nullable) NSDictionary<NSValue *, NSString *> *phraseHighlights;
@property (nonatomic, strong) UITextView *lookupDefinition;
@property (nonatomic, strong) WDDictionaryTabs *lookupTabs;
@property (nonatomic, strong) NSLayoutConstraint *lookupTabHeight;
@property (nonatomic, copy) NSArray<NSDictionary *> *lookupEntries;
@property (nonatomic) NSUInteger lookupTabIndex;
@property (nonatomic, strong) UILabel *lookupRating;
@property (nonatomic, strong) WDGlossLayoutManager *glossLayout;
@property (nonatomic, strong) NSTextStorage *body;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *summaries;
@property (nonatomic, strong) NSArray<UIButton *> *layers;
@property (nonatomic, strong) UIBarButtonItem *contentsButton;
@property (nonatomic, strong) UIBarButtonItem *searchButton;
@property (nonatomic) BOOL openingBookmark;
@property (nonatomic, strong) UIBarButtonItem *appearanceButton;
@property (nonatomic) NSRange preparedRange;
@property (nonatomic) BOOL refreshQueued;
@property (nonatomic) BOOL preparing;
@property (nonatomic) NSInteger theme;
@property (nonatomic) NSInteger pointSize;
@property (nonatomic) NSInteger userLevel;
@property (nonatomic) NSInteger glossSize;
@property (nonatomic) NSInteger glossHideMode;
@property (nonatomic) NSInteger frequencyPalette;
@property (nonatomic) NSInteger vocabPalette;
@property (nonatomic, copy) NSArray<UIColor *> *frequencyColors;
@property (nonatomic, copy) NSDictionary<NSString *, UIColor *> *vocabColors;
@property (nonatomic) CGFloat clearance;
@property (nonatomic, copy, nullable) NSString *lookupKey;
@property (nonatomic, strong, nullable) NSNumber *pendingRestore;
@property (nonatomic, strong, nullable) NSNumber *savedChapterID;
@property (nonatomic) NSUInteger savedOffset;
@property (nonatomic) NSRange highlightedWord;
@property (nonatomic) BOOL readerVisible;
@property (nonatomic) BOOL startAfterRestore;
@property (nonatomic, strong) NSDate *readingStart;
@property (nonatomic) NSTimeInterval readingUptime;
@property (nonatomic) NSTimeInterval readingDeadline;
@property (nonatomic) NSTimeInterval readingFraction;
@property (nonatomic) NSUInteger pendingCharacters;
@property (nonatomic) NSRange dragSource;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *readSpans;
@end

@implementation WDReaderViewController

- (instancetype)initWithStorage:(WDStorage *)storage {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _storage = storage;
    _highlightedWord = NSMakeRange(NSNotFound, 0);
    _readSpans = [NSMutableDictionary dictionary];
    return self;
}

- (nullable instancetype)initWithStorage:(WDStorage *)storage
                                  bookID:(NSString *)bookID
                            chapterIndex:(NSUInteger)chapterIndex
                              charOffset:(NSUInteger)offset {
    self = [self initWithStorage:storage];
    if (!self || ![storage.bookID isEqualToString:bookID]) return nil;
    NSArray *chapters = [storage chapters];
    if (chapterIndex >= chapters.count) return nil;
    NSDictionary *chapter = chapters[chapterIndex];
    NSUInteger length = [chapter[@"char_count"] unsignedIntegerValue];
    if (![chapter[@"chapter_index"] isEqual:@(chapterIndex)] || offset >= length) return nil;
    // Validate the actual chapter, not just a filename or an imported offset.
    // Keep the parsed layout for showChapter: so the jump reads it only once.
    _initialLayout = [[WDTextLayout alloc] initWithParagraphs:[storage paragraphsForChapterID:(NSInteger)chapterIndex]
                                               expectedLength:length];
    if (!_initialLayout || [_initialLayout.text rangeOfComposedCharacterSequenceAtIndex:offset].location != offset) return nil;
    _currentChapter = chapterIndex;
    _openingSourceIndex = @(offset);
    return self;
}

static NSInteger WDNormalizedGlossHideMode(NSUserDefaults *defaults) {
    id stored = [defaults objectForKey:@"wd.reader.glossHideMode"];
    if (![stored isKindOfClass:[NSNumber class]]) return 1;
    NSInteger mode = [stored integerValue];
    return (mode >= 0 && mode <= 2) ? mode : 1;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults registerDefaults:@{@"wd.reader.theme": @0, @"wd.reader.size": @19,
        @"wd.reader.tapPaging": @NO, @"wd.reader.userLevel": @0, @"wd.reader.glossSize": @1,
        @"wd.reader.glossHideMode": @1,
        @"wd.reader.frequencyPalette": @0, @"wd.reader.vocabPalette": @0,
        @"wd.reader.gloss": @YES, @"wd.reader.freq": @YES, @"wd.reader.vocab": @YES,
        @"wd.vocab.saveByForm": @NO, @"wd.lookup.fontSize": @17}];
    self.theme = MIN(2, MAX(0, [defaults integerForKey:@"wd.reader.theme"]));
    self.pointSize = MIN(32, MAX(15, [defaults integerForKey:@"wd.reader.size"]));
    NSInteger lookupSize = [defaults integerForKey:@"wd.lookup.fontSize"];
    self.lookupFontSize = (lookupSize >= 14 && lookupSize <= 26) ? lookupSize : 17;
    self.userLevel = WDNormalizedWordLevel([defaults integerForKey:@"wd.reader.userLevel"]);
    NSInteger size = [defaults integerForKey:@"wd.reader.glossSize"];
    self.glossSize = size >= 0 && size <= 2 ? size : 1;
    self.glossHideMode = WDNormalizedGlossHideMode(defaults);
    NSInteger freq = [defaults integerForKey:@"wd.reader.frequencyPalette"];
    NSInteger vocab = [defaults integerForKey:@"wd.reader.vocabPalette"];
    self.frequencyPalette = (freq >= 0 && freq <= 2) || (freq == 3 && WDSettingsCustomPalette(NO)) ? freq : 0;
    self.vocabPalette = (vocab >= 0 && vocab <= 2) || (vocab == 3 && WDSettingsCustomPalette(YES)) ? vocab : 0;
    self.summaries = [NSMutableDictionary dictionary];
    [self buildToolbar];

    self.body = [[NSTextStorage alloc] init];
    self.glossLayout = [[WDGlossLayoutManager alloc] init];
    self.glossLayout.showsGloss = self.layers[0].selected;
    [self.body addLayoutManager:self.glossLayout];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:CGSizeMake(0, CGFLOAT_MAX)];
    container.widthTracksTextView = YES;
    [self.glossLayout addTextContainer:container];
    UITextView *reader = [[WDChapterView alloc] initWithFrame:CGRectZero textContainer:container];
    reader.translatesAutoresizingMaskIntoConstraints = NO;
    reader.editable = NO;
    reader.delegate = self;
    reader.selectable = NO;
    reader.backgroundColor = [UIColor clearColor];
    reader.accessibilityLabel = @"章节正文";
    reader.accessibilityIdentifier = @"wd.reader";
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(didTapReader:)];
    tap.delegate = self;
    [reader addGestureRecognizer:tap];
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(selectPhrase:)];
    press.delegate = self;
    press.minimumPressDuration = 0.35;
    press.allowableMovement = 12;
    [reader addGestureRecognizer:press];
    [tap requireGestureRecognizerToFail:press];
    self.pictureViews = [NSMutableDictionary dictionary];
    [self.view addSubview:reader];
    self.reader = reader;
    [self applyTapPaging:[defaults boolForKey:@"wd.reader.tapPaging"]];
    self.glossLayout.delegate = self;

    UILabel *status = [[UILabel alloc] initWithFrame:CGRectZero];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.numberOfLines = 0;
    status.textAlignment = NSTextAlignmentCenter;
    status.textColor = [UIColor darkGrayColor];
    status.hidden = YES;
    [self.view addSubview:status];
    self.status = status;

    UIStackView *chaptersBar = [self buildChapterBar];
    [NSLayoutConstraint activateConstraints:@[
        [chaptersBar.bottomAnchor constraintEqualToAnchor:self.bottomLayoutGuide.topAnchor],
        [chaptersBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [chaptersBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [chaptersBar.heightAnchor constraintEqualToConstant:48],
        [reader.topAnchor constraintEqualToAnchor:self.topLayoutGuide.bottomAnchor],
        [reader.bottomAnchor constraintEqualToAnchor:chaptersBar.topAnchor],
        [reader.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [reader.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [status.centerXAnchor constraintEqualToAnchor:reader.centerXAnchor],
        [status.centerYAnchor constraintEqualToAnchor:reader.centerYAnchor],
        [status.leadingAnchor constraintGreaterThanOrEqualToAnchor:reader.leadingAnchor constant:20],
        [status.trailingAnchor constraintLessThanOrEqualToAnchor:reader.trailingAnchor constant:-20]
    ]];

    [self buildLookupCard];
    [self applyAppearance];
    self.chapters = [self.storage chapters];
    NSUInteger openIndex = self.currentChapter;
    NSDictionary<NSString *, id> *progress = self.initialLayout ? nil : [self.storage readingProgress];
    NSNumber *savedID = progress[@"chapter_index"];
    NSNumber *savedOffset = progress[@"char_offset"];
    if ([savedID isKindOfClass:[NSNumber class]] && [savedOffset isKindOfClass:[NSNumber class]] &&
        [self.storage.bookID isEqual:progress[@"book_id"]]) {
        for (NSUInteger i = 0; i < self.chapters.count; ++i) {
            if ([self.chapters[i][@"chapter_index"] isEqual:savedID]) {
                openIndex = i;
                self.openingSourceIndex = savedOffset;
                self.savedChapterID = savedID;
                self.savedOffset = savedOffset.unsignedIntegerValue;
                break;
            }
        }
    }
    // A vocabulary jump or saved chapter (even chapter zero) takes priority.
    if (!self.initialLayout && !self.savedChapterID) {
        while (openIndex < self.chapters.count && ![self.chapters[openIndex][@"char_count"] unsignedIntegerValue]) {
            if ([WDBookMedia placementsInStorage:self.storage chapter:(NSInteger)openIndex].count) break;
            ++openIndex;
        }
    }
    if (!self.storage.canSaveState) self.navigationItem.prompt = @"只读 · 学习记录不可写";
    [self showChapter:openIndex];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(willResignActive:)
                                                 name:UIApplicationWillResignActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(didBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSUInteger)visibleDisplayAnchor {
    if (self.restoredAnchor && fabs(self.reader.contentOffset.y - self.restoredY) < 0.5)
        return self.restoredAnchor.unsignedIntegerValue;
    return [self.chapterLayout firstVisibleDisplayIndexInTextView:self.reader];
}

- (void)rememberAnchor {
    if (!self.pendingRestore && self.body.length && !CGRectIsEmpty(self.reader.bounds)) {
        NSUInteger anchor = [self visibleDisplayAnchor];
        if (anchor != NSNotFound) self.pendingRestore = @(anchor);
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (CGRectIsEmpty(self.reader.bounds) || self.preparing || self.rotating) return;
    if (self.pendingRestore) {
        self.preparing = YES;
        NSUInteger anchor = self.pendingRestore.unsignedIntegerValue;
        self.restoredAnchor = nil;
        if (anchor < self.body.length) {
            [self.reader layoutIfNeeded];
            [self.chapterLayout revealDisplayIndex:anchor inTextView:self.reader];
            CGRect line = [self lineAtAnchor:anchor];
            if (!CGRectIsEmpty(line)) {
                CGFloat y = CGRectGetMinY(line);
                // Retain the top margin on the first line. Near the chapter end,
                // use the same temporary bottom padding as a gloss-size change.
                [self placeGlossAnchorAtY:y > 0 ? y + self.reader.textContainerInset.top : 0];
                self.restoredAnchor = @(anchor);
                self.restoredY = self.reader.contentOffset.y;
            }
        }
        self.pendingRestore = nil;
        self.preparing = NO;
        if (self.startAfterRestore) {
            self.startAfterRestore = NO;
            [self noteReadingActivity];
        }
    }
    [self layoutChapterEnd];
    [self updateLookupLayoutForWidth:CGRectGetWidth(self.view.bounds)];
    [self updateLookupCardHeight];
    [self updateLookupShadowPath];
    [self queueDecoration];
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    self.dragSource = NSMakeRange(0, 0);
    [self rememberAnchor];
    self.rotating = YES;
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    // Intermediate bounds can still reflect the outgoing orientation.
    __weak WDReaderViewController *weakSelf = self;
    if (![coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        (void)context;
        WDReaderViewController *reader = weakSelf;
        [reader updateLookupLayoutForWidth:size.width];
        [reader updateLookupCardHeight];
        [reader updateLookupShadowPath];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        WDReaderViewController *reader = weakSelf;
        reader.rotating = NO;
        [reader.viewIfLoaded setNeedsLayout];
    }]) {
        self.rotating = NO;
        [self.viewIfLoaded setNeedsLayout];
    }
}

- (BOOL)prefersStatusBarHidden {
    return self.immersive;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.theme == 2 ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)showImmersiveReader:(BOOL)hidden {
    if (self.immersive == hidden) return;
    [self rememberAnchor];
    self.preparing = YES;
    self.immersive = hidden;
    [self.navigationController setNavigationBarHidden:hidden animated:NO];
    if (!hidden) {
        WDApplyNavigationBarTheme(self.navigationController.navigationBar, self.theme);
    }
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
    self.preparing = NO;
    [self.view setNeedsLayout];
}

- (UIButton *)chapterButton:(NSString *)title identifier:(NSString *)identifier action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.accessibilityLabel = title;
    button.accessibilityIdentifier = identifier;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIStackView *)buildChapterBar {
    self.previousButton = [self chapterButton:@"上一章" identifier:@"wd.chapter.previous" action:@selector(previousChapter)];
    self.nextButton = [self chapterButton:@"下一章" identifier:@"wd.chapter.next" action:@selector(nextChapter)];
    self.chapterProgress = [[UILabel alloc] initWithFrame:CGRectZero];
    self.chapterProgress.accessibilityIdentifier = @"wd.chapter.progress";
    self.chapterProgress.textAlignment = NSTextAlignmentCenter;
    self.chapterProgress.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.chapterProgress.adjustsFontSizeToFitWidth = YES;
    self.chapterTitle = [[UILabel alloc] initWithFrame:CGRectZero];
    self.chapterTitle.accessibilityIdentifier = @"wd.chapter.title";
    self.chapterTitle.font = [UIFont systemFontOfSize:14];
    self.chapterTitle.textAlignment = NSTextAlignmentCenter;
    self.chapterTitle.lineBreakMode = NSLineBreakByTruncatingTail;
    self.chapterMeter = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.chapterMeter.accessibilityIdentifier = @"wd.chapter.meter";
    self.chapterMeter.accessibilityLabel = @"本章阅读进度";
    UIStackView *info = [[UIStackView alloc] initWithArrangedSubviews:@[self.chapterTitle, self.chapterProgress, self.chapterMeter]];
    info.axis = UILayoutConstraintAxisVertical;
    info.spacing = 3;
    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[self.previousButton, info, self.nextButton]];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.distribution = UIStackViewDistributionFillEqually;
    [self.view addSubview:bar];

    // A sibling, not a text attachment: never changes UTF-16 anchors or competes with word taps.
    self.chapterEndButton = [self chapterButton:@"进入下一章" identifier:@"wd.chapter.end" action:@selector(nextChapter)];
    self.chapterEndButton.hidden = YES;
    [self.view addSubview:self.chapterEndButton];
    return bar;
}

- (void)updateChapterProgress {
    if (self.currentChapter >= self.chapters.count) return;
    CGFloat span = self.reader.contentSize.height - CGRectGetHeight(self.reader.bounds);
    CGFloat offset = MAX(0, self.reader.contentOffset.y);
    CGFloat fraction = !self.body.length ? 0 : (offset + 1 >= span ? 1 : offset / span);
    NSInteger percent = (NSInteger)floor(100 * fraction);
    if (percent == self.chapterPercent) return;
    self.chapterPercent = percent;
    self.chapterMeter.progress = (float)fraction;
    self.chapterProgress.text = [NSString stringWithFormat:@"第 %lu/%lu 章 · %ld%%",
        (unsigned long)self.currentChapter + 1, (unsigned long)self.chapters.count, (long)percent];
    self.chapterProgress.accessibilityLabel = self.chapterProgress.text;
}

- (void)layoutChapterEnd {
    [self updateChapterProgress];
    CGFloat height = self.reader.contentSize.height;
    CGRect bounds = self.reader.bounds;
    BOOL show = self.nextButton.enabled && self.body.length && height > 0 &&
                CGRectGetMaxY(bounds) >= height - 1;
    self.chapterEndButton.hidden = !show;
    if (show) {
        CGRect slot = CGRectMake(CGRectGetMidX(bounds) - 80, height - 52, 160, 44);
        self.chapterEndButton.frame = [self.reader convertRect:slot toView:self.view];
    }
}

- (void)previousChapter {
    if (self.currentChapter > 0 && self.currentChapter < self.chapters.count)
        [self goToChapter:self.currentChapter - 1];
}

- (void)nextChapter {
    if (self.currentChapter + 1 >= self.chapters.count) return;
    // Only an explicit next at the end credits the last (possibly sole) page.
    if (CGRectGetMaxY(self.reader.bounds) >= self.reader.contentSize.height - 1)
        [self creditReadingFrom:[self visibleSourcePage] to:self.chapterLayout.text.length];
    [self goToChapter:self.currentChapter + 1];
}

- (void)buildToolbar {
    self.contentsButton = [[UIBarButtonItem alloc] initWithTitle:@"目录" style:UIBarButtonItemStylePlain
                                                          target:self action:@selector(showContents)];
    self.contentsButton.accessibilityIdentifier = @"wd.reader.contents";
    self.contentsButton.accessibilityLabel = @"打开章节目录与书签";
    self.searchButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSearch
                                                                   target:self action:@selector(searchBook)];
    self.searchButton.accessibilityLabel = @"搜索本书正文";
    self.searchButton.accessibilityIdentifier = @"wd.reader.search";
    self.navigationItem.leftItemsSupplementBackButton = YES;
    self.navigationItem.leftBarButtonItems = @[self.contentsButton, self.searchButton];
    self.appearanceButton = [[UIBarButtonItem alloc] initWithTitle:@"Aa" style:UIBarButtonItemStylePlain
                                                            target:self action:@selector(showAppearance)];
    self.appearanceButton.accessibilityLabel = @"阅读设置，阅读方式、主题、字号、词频门槛与配色";
    self.appearanceButton.accessibilityIdentifier = @"wd.reader.settings";
    NSMutableArray *buttons = [NSMutableArray array];
    NSMutableArray *items = [NSMutableArray arrayWithObject:self.appearanceButton];
    NSArray *names = @[@"译", @"频", @"词"];
    NSArray *labels = @[@"行间译文", @"词频底色", @"生词底色"];
    NSArray *keys = @[@"wd.reader.gloss", @"wd.reader.freq", @"wd.reader.vocab"];
    for (NSUInteger i = 0; i < names.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.frame = CGRectMake(0, 0, 44, 44);
        button.accessibilityIdentifier = keys[i];
        button.accessibilityLabel = labels[i];
        [button setTitle:names[i] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor grayColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor colorWithRed:0.03 green:0.35 blue:0.33 alpha:1] forState:UIControlStateSelected];
        button.selected = [[NSUserDefaults standardUserDefaults] boolForKey:keys[i]];
        [self updateLayerStyle:button];
        [button addTarget:self action:@selector(toggleLayer:) forControlEvents:UIControlEventTouchUpInside];
        [buttons addObject:button];
        [items insertObject:[[UIBarButtonItem alloc] initWithCustomView:button] atIndex:1];
    }
    self.layers = buttons;
    self.navigationItem.rightBarButtonItems = items;
}

- (void)updateLayerStyle:(UIButton *)button {
    BOOL night = self.theme == 2;
    UIColor *normalText = night ? WDSettingsColor(@"#94A3B8") :
        (self.theme == 1 ? WDSettingsColor(@"#64748B") : WDSettingsColor(@"#6B7280"));
    UIColor *selectedText = night ? WDSettingsColor(@"#99F6E4") : WDSettingsColor(@"#085954");
    UIColor *selectedBg = night ? WDSettingsColor(@"#134E4A") :
        [UIColor colorWithRed:0.84 green:0.94 blue:0.91 alpha:1];
    button.titleLabel.font = button.selected ? [UIFont boldSystemFontOfSize:17] : [UIFont systemFontOfSize:17];
    button.accessibilityValue = button.selected ? @"开" : @"关";
    [button setTitleColor:normalText forState:UIControlStateNormal];
    [button setTitleColor:selectedText forState:UIControlStateSelected];
    button.layer.cornerRadius = 6;
    button.clipsToBounds = YES;
    button.backgroundColor = button.selected ? selectedBg : [UIColor clearColor];
}

- (void)toggleLayer:(UIButton *)sender {
    sender.selected = !sender.selected;
    [self updateLayerStyle:sender];
    [[NSUserDefaults standardUserDefaults] setBool:sender.selected forKey:sender.accessibilityIdentifier];
    if (sender == self.layers[0]) self.glossLayout.showsGloss = sender.selected;
    else [self decorateViewport:YES matchingKey:nil];
}

- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller {
    // Preserve tap-outside dismissal even in iPad compact split view.
    return UIModalPresentationNone;
}

- (void)showContents { [self showNavigator:NO]; }
- (void)searchBook { [self showNavigator:YES]; }

- (void)showNavigator:(BOOL)search {
    if (self.presentedViewController || !self.chapters.count || self.preparing || self.rotating) return;
    [self stopReading];
    [self hideLookup];
    NSUInteger display = self.pendingRestore ? self.pendingRestore.unsignedIntegerValue : [self visibleDisplayAnchor];
    NSUInteger offset = display < self.body.length ?
        [self.chapterLayout sourceRangeForDisplayRange:NSMakeRange(display, 0)].location : NSNotFound;
    __weak WDReaderViewController *weakSelf = self;
    WDReaderNavigator *list = [[WDReaderNavigator alloc] initWithStorage:self.storage chapters:self.chapters
        current:self.currentChapter offset:offset search:search choose:^(NSUInteger chapter, NSUInteger at, NSString *query) {
            [weakSelf jumpToChapter:chapter offset:at query:query];
            [weakSelf noteReadingActivity];
        }];
    list.modalPresentationStyle = UIModalPresentationPopover;
    list.popoverPresentationController.barButtonItem = search ? self.searchButton : self.contentsButton;
    list.popoverPresentationController.backgroundColor = [UIColor whiteColor];
    list.popoverPresentationController.delegate = self;
    [self presentViewController:list animated:YES completion:nil];
}

- (void)jumpToChapter:(NSUInteger)index offset:(NSUInteger)offset query:(NSString *)query {
    if (index >= self.chapters.count) return;
    if (offset == NSNotFound) {
        if (index != self.currentChapter) [self goToChapter:index];
        return;
    }
    // Check the actual source again before leaving the current position: a
    // reimport may have replaced the book while the search worker was running.
    NSDictionary *chapter = self.chapters[index];
    NSUInteger length = [chapter[@"char_count"] unsignedIntegerValue];
    WDTextLayout *layout = index == self.currentChapter ? self.chapterLayout :
        [[WDTextLayout alloc] initWithParagraphs:[self.storage paragraphsForChapterID:(NSInteger)index]
                                 expectedLength:length];
    BOOL valid = layout && layout.text.length == length && offset <= length;
    if (valid && offset < length)
        valid = [layout.text rangeOfComposedCharacterSequenceAtIndex:offset].location == offset;
    if (valid && query.length)
        valid = offset < length && [layout.text rangeOfString:query
            options:NSAnchoredSearch | NSCaseInsensitiveSearch | NSLiteralSearch
            range:NSMakeRange(offset, length - offset)].location == offset;
    if (valid && offset == length) {
        // Only trailing illustrations can have a visible anchor at EOF.
        valid = NO;
        for (NSDictionary *row in [WDBookMedia placementsInStorage:self.storage chapter:(NSInteger)index])
            if ([row[@"char_offset"] unsignedIntegerValue] == length) { valid = YES; break; }
    }
    if (!valid) {
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"该位置已失效");
        self.navigationItem.prompt = @"该位置已失效，请重新打开本书。";
        return;
    }
    self.pendingRestore = nil;
    self.openingSourceIndex = @(offset);
    self.openingBookmark = !query.length;
    self.initialLayout = layout;
    [self showChapter:index];
    if (self.body.length) [self persistPosition:offset];
}

- (void)addSetting:(NSString *)title key:(NSString *)key choices:(NSArray<NSString *> *)choices
          selected:(NSInteger)selected action:(SEL)action to:(UIStackView *)stack {
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.font = [UIFont systemFontOfSize:16];
    label.textColor = self.theme == 2 ? WDSettingsColor(@"#F1F5F9") : WDSettingsColor(@"#0F172A");
    [label.widthAnchor constraintEqualToConstant:78].active = YES;
    UISegmentedControl *segments = [[UISegmentedControl alloc] initWithItems:choices];
    segments.accessibilityLabel = title;
    segments.accessibilityIdentifier = key;
    segments.selectedSegmentIndex = selected;
    [segments addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, segments]];
    [stack addArrangedSubview:row];
}

- (void)showAppearance {
    if (self.presentedViewController) return;
    [self stopReading];
    UIViewController *panel = [[UIViewController alloc] init];
    panel.modalPresentationStyle = UIModalPresentationPopover;
    panel.popoverPresentationController.barButtonItem = self.appearanceButton;
    panel.popoverPresentationController.delegate = self;
    BOOL night = self.theme == 2;
    UIColor *panelBg = night ? WDSettingsColor(@"#1F2937") :
        self.theme == 1 ? WDSettingsColor(@"#F8FAFC") : [UIColor whiteColor];
    UIColor *panelBorder = night ? WDSettingsColor(@"#475569") :
        self.theme == 1 ? WDSettingsColor(@"#CBD5E1") : WDSettingsColor(@"#D6CFC2");
    UIColor *panelTint = night ? WDSettingsColor(@"#67D8E8") :
        self.theme == 1 ? WDSettingsColor(@"#054A43") : WDSettingsColor(@"#064E46");
    panel.popoverPresentationController.backgroundColor = panelBg;
    panel.view.backgroundColor = panelBg;
    panel.view.tintColor = panelTint;
    panel.view.layer.borderColor = panelBorder.CGColor;
    panel.view.layer.borderWidth = 0.5;
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.spacing = 12;
    [panel.view addSubview:stack];
    [self addSetting:@"阅读方式" key:@"wd.reader.tapPaging" choices:@[@"连续滚动", @"点击翻页"]
            selected:self.tapPaging ? 1 : 0 action:@selector(changeReadingMode:) to:stack];
    [self addSetting:@"阅读主题" key:@"wd.reader.theme" choices:@[@"纸色", @"纯白", @"夜间"]
            selected:self.theme action:@selector(changeTheme:) to:stack];
    [self addSetting:@"正文字号" key:@"wd.reader.size"
             choices:@[@"缩小", [NSString stringWithFormat:@"%ld pt", (long)self.pointSize], @"放大"]
            selected:1 action:@selector(changeBodySize:) to:stack];
    [self addSetting:@"词频门槛" key:@"wd.reader.userLevel" choices:@[@"全部显示", @"3k+", @"6k+", @"10k+", @"20k+"]
            selected:(NSInteger)[WDWordLevels() indexOfObject:@(self.userLevel)] action:@selector(changeLevel:) to:stack];
    [self addSetting:@"译文字号" key:@"wd.reader.glossSize" choices:@[@"小", @"中", @"大"]
            selected:self.glossSize action:@selector(changeGlossSize:) to:stack];
    NSArray *frequencyOptions = @[@"经典蓝", @"翠绿", @"日落"];
    NSArray *vocabOptions = @[@"经典彩", @"清新绿", @"研读蓝"];
    if (WDSettingsCustomPalette(NO)) frequencyOptions = [frequencyOptions arrayByAddingObject:@"自定义"];
    if (WDSettingsCustomPalette(YES)) vocabOptions = [vocabOptions arrayByAddingObject:@"自定义"];
    [self addSetting:@"词频配色" key:@"wd.reader.frequencyPalette" choices:frequencyOptions
            selected:self.frequencyPalette action:@selector(changePalette:) to:stack];
    [self addSetting:@"生词配色" key:@"wd.reader.vocabPalette" choices:vocabOptions
            selected:self.vocabPalette action:@selector(changePalette:) to:stack];
    [self addSetting:@"入库词形" key:@"wd.vocab.saveByForm" choices:@[@"按原形", @"当前词形"]
            selected:[[NSUserDefaults standardUserDefaults] boolForKey:@"wd.vocab.saveByForm"] ? 1 : 0
              action:@selector(changeSaveByForm:) to:stack];
    panel.preferredContentSize = CGSizeMake(500, 20 + 56 * stack.arrangedSubviews.count);
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:panel.view.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:panel.view.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:panel.view.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:panel.view.bottomAnchor constant:-16]
    ]];
    [self presentViewController:panel animated:YES completion:nil];
}

- (void)applyTapPaging:(BOOL)enabled {
    self.tapPaging = enabled;
    // Keep UITextView scrolling enabled for taps, TextKit and explicit offsets.
    self.reader.panGestureRecognizer.enabled = !enabled;
    self.reader.scrollsToTop = !enabled;
    self.reader.accessibilityHint = enabled ? @"点词查义，轻点左右空白翻页，轻点中间空白切换全屏。" :
        @"上下滑动阅读，点词查义，轻点空白切换全屏。";
}

- (void)changeReadingMode:(UISegmentedControl *)sender {
    [self.reader setContentOffset:self.reader.contentOffset animated:NO];
    [self applyTapPaging:sender.selectedSegmentIndex == 1];
    [[NSUserDefaults standardUserDefaults] setBool:self.tapPaging forKey:@"wd.reader.tapPaging"];
    [self persistVisiblePosition];
}

- (void)refreshPalettes {
    // Resolve the shared settings once, not once per word on every scroll.
    CGFloat freqAlpha = self.theme == 2 ? 0.25 : self.theme == 1 ? 0.56 : 0.52;
    CGFloat vocabAlpha = self.theme == 2 ? 0.25 : self.theme == 1 ? 0.35 : 0.33;
    NSMutableArray *frequency = [NSMutableArray arrayWithCapacity:5];
    for (NSString *hex in WDSettingsPalette(NO, self.frequencyPalette))
        [frequency addObject:[WDSettingsColor(hex) colorWithAlphaComponent:freqAlpha]];
    self.frequencyColors = frequency;

    NSArray *grades = WDRatings();
    NSArray *palette = WDSettingsPalette(YES, self.vocabPalette);
    NSMutableDictionary *colors = [NSMutableDictionary dictionaryWithCapacity:palette.count];
    for (NSUInteger i = 0; i < palette.count; ++i) {
        // Presets omit w/i. A custom "transparent" entry is also absent, so it
        // cannot displace a visible shorter phrase during overlap resolution.
        UIColor *color = WDSettingsColor(palette[i]);
        if (color) colors[grades[i]] = [color colorWithAlphaComponent:vocabAlpha];
    }
    self.vocabColors = colors;
}

- (void)changePalette:(UISegmentedControl *)sender {
    NSInteger index = sender.selectedSegmentIndex;
    if (index < 0 || index > 3 || (NSUInteger)index >= sender.numberOfSegments) return;
    NSString *key = sender.accessibilityIdentifier;
    if ([key isEqualToString:@"wd.reader.frequencyPalette"]) self.frequencyPalette = index;
    else if ([key isEqualToString:@"wd.reader.vocabPalette"]) self.vocabPalette = index;
    else return;
    [[NSUserDefaults standardUserDefaults] setInteger:index forKey:key];
    [self refreshPalettes];
    self.preparedRange = NSMakeRange(0, 0);
    [self decorateViewport:YES matchingKey:nil];
}

- (void)changeTheme:(UISegmentedControl *)sender {
    self.theme = sender.selectedSegmentIndex;
    [[NSUserDefaults standardUserDefaults] setInteger:self.theme forKey:@"wd.reader.theme"];
    [self applyAppearance];
}

- (void)changeBodySize:(UISegmentedControl *)sender {
    NSInteger next = MIN(32, MAX(15, self.pointSize + sender.selectedSegmentIndex - 1));
    sender.selectedSegmentIndex = 1;
    if (next == self.pointSize) return;
    self.pointSize = next;
    [sender setTitle:[NSString stringWithFormat:@"%ld pt", (long)next] forSegmentAtIndex:1];
    [[NSUserDefaults standardUserDefaults] setInteger:next forKey:@"wd.reader.size"];
    [self applyAppearance];
}

- (void)changeSaveByForm:(UISegmentedControl *)sender {
    BOOL byForm = sender.selectedSegmentIndex == 1;
    [[NSUserDefaults standardUserDefaults] setBool:byForm forKey:@"wd.vocab.saveByForm"];
    if (!self.lookupCard.hidden && self.lookupKey) {
        [self updateRatingLabel:[self currentLookupRating]];
    }
}

- (void)changeLevel:(UISegmentedControl *)sender {
    NSUInteger index = (NSUInteger)sender.selectedSegmentIndex;
    if (index >= WDWordLevels().count) return;
    self.userLevel = WDWordLevels()[index].integerValue;
    [[NSUserDefaults standardUserDefaults] setInteger:self.userLevel forKey:@"wd.reader.userLevel"];
    // Summaries cache raw ranks, not visibility. Never reload the chapter for a filter.
    self.preparedRange = NSMakeRange(0, 0);
    [self decorateViewport:YES matchingKey:nil];
}

// Let TextKit consult the same metrics as the gloss renderer as lines are laid
// out, without writing a paragraph attribute to every word on each size change.
- (CGFloat)layoutManager:(NSLayoutManager *)manager lineSpacingAfterGlyphAtIndex:(NSUInteger)index
        withProposedLineFragmentRect:(CGRect)rect {
    return self.clearance;
}

- (CGFloat)layoutManager:(NSLayoutManager *)manager paragraphSpacingAfterGlyphAtIndex:(NSUInteger)index
        withProposedLineFragmentRect:(CGRect)rect {
    return self.clearance + 6;
}

- (void)updateGlossMetrics {
    CGFloat base = MAX(11, ceil(self.pointSize * 0.55));
    self.glossLayout.glossFont = [UIFont systemFontOfSize:base + 2 * (self.glossSize - 1)];
    self.clearance = ceil(self.glossLayout.glossFont.lineHeight) + 4;
    CGFloat footer = self.nextButton.enabled ? 60 : 0;
    self.reader.textContainerInset = UIEdgeInsetsMake(20, 22, self.clearance + 16 + footer, 22);
}

- (CGRect)lineAtAnchor:(NSUInteger)anchor {
    if (anchor >= self.body.length) return CGRectZero;
    NSRange chars = [self.body.string rangeOfComposedCharacterSequenceAtIndex:anchor];
    NSRange glyphs = [self.glossLayout glyphRangeForCharacterRange:chars actualCharacterRange:NULL];
    if (!glyphs.length || glyphs.location == NSNotFound) return CGRectZero;
    return [self.glossLayout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
}

- (void)placeGlossAnchorAtY:(CGFloat)y {
    // Shrinking at chapter end can put the old first line beyond the new
    // scroll limit. Keep just the missing space until the reader scrolls up.
    y = MAX(0, y);
    CGFloat bottom = self.reader.contentSize.height - CGRectGetHeight(self.reader.bounds);
    CGFloat pad = y > 0 ? MAX(0, y - bottom) : 0;
    self.reader.contentInset = UIEdgeInsetsMake(0, 0, pad, 0);
    [self.reader setContentOffset:CGPointMake(0, y) animated:NO];
}

- (void)changeGlossSize:(UISegmentedControl *)sender {
    NSInteger size = sender.selectedSegmentIndex;
    if (size < 0 || size > 2 || size == self.glossSize) return;
    NSUInteger anchor = self.pendingRestore || !self.body.length ? NSNotFound : [self visibleDisplayAnchor];
    CGRect oldLine = [self lineAtAnchor:anchor];
    CGFloat within = self.reader.contentOffset.y - self.reader.textContainerInset.top - CGRectGetMinY(oldLine);
    self.glossSize = size;
    [[NSUserDefaults standardUserDefaults] setInteger:size forKey:@"wd.reader.glossSize"];
    self.preparing = YES;
    [self updateGlossMetrics];
    // Spacing invalidates cached line geometry. Request layout only at the
    // anchor; leave text, ratings and off-screen dictionary lookups alone.
    if (self.body.length)
        [self.glossLayout invalidateLayoutForCharacterRange:NSMakeRange(0, self.body.length) actualCharacterRange:NULL];
    self.preparedRange = NSMakeRange(0, 0);
    if (!CGRectIsEmpty(oldLine)) {
        CGRect line = [self lineAtAnchor:anchor];
        [self.reader layoutIfNeeded];
        CGFloat top = CGRectGetMinY(line) + self.reader.textContainerInset.top;
        [self placeGlossAnchorAtY:top + MIN(within, CGRectGetHeight(line) - 1)];
        if (self.restoredAnchor) self.restoredY = self.reader.contentOffset.y;
        else if ([self.chapterLayout firstVisibleDisplayIndexInTextView:self.reader] != anchor)
            [self placeGlossAnchorAtY:top + 1];
    }
    self.preparing = NO;
    [self layoutChapterEnd];
    [self decorateViewport:YES matchingKey:nil];
    [self.view setNeedsLayout];
}

- (void)applyAppearance {
    [self refreshPalettes];
    [self rememberAnchor];
    BOOL night = self.theme == 2;
    BOOL pureWhite = self.theme == 1;
    UIColor *ink = night ? [UIColor colorWithWhite:0.90 alpha:1] : [UIColor colorWithWhite:0.15 alpha:1];
    self.view.backgroundColor = night ? [UIColor colorWithWhite:0.10 alpha:1] :
        pureWhite ? [UIColor whiteColor] : [UIColor colorWithRed:0.97 green:0.96 blue:0.92 alpha:1];
    UIColor *wordInk = night ? WDSettingsColor(@"#F1F5F9") : WDSettingsColor(@"#0F172A");
    UIColor *defInk = night ? WDSettingsColor(@"#E5E7EB") :
        pureWhite ? WDSettingsColor(@"#1E293B") : WDSettingsColor(@"#1F2937");
    UIColor *cardBg = night ? WDSettingsColor(@"#1E242B") :
        pureWhite ? WDSettingsColor(@"#F3F5F8") : [UIColor whiteColor];
    UIColor *borderColor = night ? WDSettingsColor(@"#3F4C5A") :
        pureWhite ? WDSettingsColor(@"#CBD5E1") : WDSettingsColor(@"#D6CFC2");
    UIColor *accent = night ? WDSettingsColor(@"#67D8E8") :
        pureWhite ? WDSettingsColor(@"#054A43") : WDSettingsColor(@"#064E46");
    self.status.textColor = ink;
    WDApplyNavigationBarTheme(self.navigationController.navigationBar, self.theme);
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
    for (UIButton *layerButton in self.layers) {
        [self updateLayerStyle:layerButton];
    }
    self.lookupWord.textColor = wordInk;
    self.lookupDefinition.textColor = defInk;
    self.lookupRating.textColor = night ? WDSettingsColor(@"#94A3B8") : WDSettingsColor(@"#475569");
    self.lookupCard.backgroundColor = cardBg;
    self.lookupCard.tintColor = accent;
    self.lookupCard.layer.shadowOpacity = night ? 0.45f : 0.18f;
    self.lookupTopBorder.backgroundColor = borderColor;
    self.lookupTabs.tintColor = accent;
    [self refreshLookupColors];
    [self.lookupTabs selectTabAtIndex:self.lookupTabIndex];
    if (!self.lookupCard.hidden) {
        [self presentDefinitionAtIndex:self.lookupTabIndex preservingOffset:YES offset:self.lookupDefinition.contentOffset];
        [self updateLookupShadowPath];
    }
    self.chapterProgress.textColor = self.chapterTitle.textColor = ink;
    self.chapterMeter.progressTintColor = accent;
    self.chapterMeter.trackTintColor = [ink colorWithAlphaComponent:0.14];
    self.previousButton.tintColor = self.nextButton.tintColor = self.chapterEndButton.tintColor = accent;
    self.chapterEndButton.backgroundColor = [accent colorWithAlphaComponent:0.10];
    self.reader.contentInset = UIEdgeInsetsZero;
    [self updateGlossMetrics];
    UIColor *gloss = WDSettingsColor([[NSUserDefaults standardUserDefaults] stringForKey:@"wd.reader.glossColor"]);
    self.glossLayout.glossColor = gloss ?: (night ? [UIColor colorWithRed:0.59 green:0.82 blue:0.78 alpha:1] :
        [UIColor colorWithRed:0.09 green:0.30 blue:0.25 alpha:1]);
    UIFont *font = [UIFont fontWithName:@"Georgia" size:self.pointSize] ?: [UIFont systemFontOfSize:self.pointSize];
    if (self.body.length) {
        [self.body addAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:ink} range:NSMakeRange(0, self.body.length)];
    }
    self.preparedRange = NSMakeRange(0, 0);
    [self.view setNeedsLayout];
}

- (UIButton *)lookupToolButton:(NSString *)title
                    identifier:(NSString *)identifier
                         label:(NSString *)label
                         width:(CGFloat)width
                        action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    button.layer.cornerRadius = 6;
    button.layer.borderWidth = 0.5;
    button.clipsToBounds = YES;
    button.contentEdgeInsets = UIEdgeInsetsMake(0, 4, 0, 4);
    button.accessibilityIdentifier = identifier;
    button.accessibilityLabel = label;
    [button setTitle:title forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.widthAnchor constraintEqualToConstant:width].active = YES;
    [button.heightAnchor constraintEqualToConstant:32].active = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (void)buildLookupCard {
    UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor whiteColor];
    card.hidden = YES;
    card.accessibilityIdentifier = @"wd.lookup";
    card.layer.masksToBounds = NO;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOffset = CGSizeMake(0, -3);
    card.layer.shadowRadius = 10;
    card.layer.shadowOpacity = 0.18f;

    UIView *topBorder = [[UIView alloc] initWithFrame:CGRectZero];
    topBorder.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:topBorder];

    UILabel *word = [[UILabel alloc] initWithFrame:CGRectZero];
    word.font = [UIFont boldSystemFontOfSize:20];
    word.numberOfLines = 3;
    word.lineBreakMode = NSLineBreakByWordWrapping;
    word.accessibilityIdentifier = @"wd.lookup.word";
    [word setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [word setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *rank = [[UILabel alloc] initWithFrame:CGRectZero];
    rank.font = [UIFont boldSystemFontOfSize:12];
    rank.textAlignment = NSTextAlignmentCenter;
    rank.layer.cornerRadius = 4;
    rank.clipsToBounds = YES;
    rank.accessibilityIdentifier = @"wd.lookup.rank";
    [rank.heightAnchor constraintEqualToConstant:22].active = YES;
    [rank setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [rank setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *sourceBadge = [[UILabel alloc] initWithFrame:CGRectZero];
    sourceBadge.font = [UIFont systemFontOfSize:12];
    sourceBadge.lineBreakMode = NSLineBreakByTruncatingMiddle;
    sourceBadge.layer.cornerRadius = 4;
    sourceBadge.layer.borderWidth = 0.5;
    sourceBadge.clipsToBounds = YES;
    sourceBadge.hidden = YES;
    sourceBadge.accessibilityIdentifier = @"wd.lookup.source";
    [sourceBadge.heightAnchor constraintEqualToConstant:22].active = YES;
    [sourceBadge.widthAnchor constraintLessThanOrEqualToConstant:136].active = YES;
    [sourceBadge setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [sourceBadge setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *titleRow = [[UIStackView alloc] initWithArrangedSubviews:@[word, rank, sourceBadge]];
    titleRow.alignment = UIStackViewAlignmentCenter;
    titleRow.spacing = 6;
    [titleRow setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [titleRow setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    self.speech = [WDOfflineSpeech controlsForWord:@"" sentence:@""];
    self.speech.distribution = UIStackViewDistributionFillProportionally;
    self.speech.spacing = 4;
    [self.speech.heightAnchor constraintEqualToConstant:32].active = YES;
    for (UIView *sub in self.speech.arrangedSubviews) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            btn.titleLabel.font = [UIFont systemFontOfSize:13];
            btn.contentEdgeInsets = UIEdgeInsetsMake(0, 6, 0, 6);
            btn.layer.cornerRadius = 6;
            btn.layer.borderWidth = 0.5;
            btn.clipsToBounds = YES;
            [btn setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
            [btn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        }
    }

    UIButton *fontMinus = [self lookupToolButton:@"A-" identifier:@"wd.lookup.font.decrease"
                                           label:@"减小查词字号" width:34 action:@selector(decreaseLookupFont)];
    UIButton *fontPlus = [self lookupToolButton:@"A+" identifier:@"wd.lookup.font.increase"
                                          label:@"增大查词字号" width:34 action:@selector(increaseLookupFont)];
    UIButton *expandBtn = [self lookupToolButton:@"展开" identifier:@"wd.lookup.expand"
                                           label:@"展开查词卡" width:44 action:@selector(toggleLookupExpanded)];
    UIButton *close = [self lookupToolButton:@"关闭" identifier:@"wd.lookup.close"
                                       label:@"关闭查词卡" width:44 action:@selector(hideLookup)];

    UIStackView *headerControls = [[UIStackView alloc] initWithArrangedSubviews:@[self.speech, fontMinus, fontPlus, expandBtn, close]];
    headerControls.alignment = UIStackViewAlignmentCenter;
    headerControls.spacing = 4;
    [headerControls setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [headerControls setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *headerRow = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow, headerControls]];
    headerRow.alignment = UIStackViewAlignmentCenter;
    headerRow.spacing = 8;
    self.lookupHeaderHeight = [headerRow.heightAnchor constraintEqualToConstant:40];
    self.lookupHeaderHeight.active = YES;

    UIStackView *compactSpeechRow = [[UIStackView alloc] init];
    compactSpeechRow.alignment = UIStackViewAlignmentCenter;
    compactSpeechRow.spacing = 6;
    compactSpeechRow.hidden = YES;
    self.lookupCompactSpeechHeight = [compactSpeechRow.heightAnchor constraintEqualToConstant:32];

    self.lookupTabs = [[WDDictionaryTabs alloc] initWithFrame:CGRectZero];
    self.lookupTabs.hidden = YES;
    self.lookupTabHeight = [self.lookupTabs.heightAnchor constraintEqualToConstant:0];
    self.lookupTabHeight.active = YES;

    UILabel *excerpt = [[UILabel alloc] initWithFrame:CGRectZero];
    excerpt.font = [UIFont systemFontOfSize:14];
    excerpt.numberOfLines = 1;
    excerpt.lineBreakMode = NSLineBreakByTruncatingTail;
    excerpt.userInteractionEnabled = YES;
    excerpt.accessibilityIdentifier = @"wd.lookup.excerpt";
    excerpt.accessibilityTraits = UIAccessibilityTraitStaticText | UIAccessibilityTraitButton;
    excerpt.accessibilityHint = @"轻点展开完整原句";
    UITapGestureRecognizer *excerptTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleExcerptExpanded)];
    [excerpt addGestureRecognizer:excerptTap];
    [excerpt setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisVertical];
    [excerpt setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisVertical];

    UILabel *rating = [[UILabel alloc] initWithFrame:CGRectZero];
    rating.font = [UIFont systemFontOfSize:12];
    rating.numberOfLines = 1;
    rating.lineBreakMode = NSLineBreakByTruncatingTail;
    rating.hidden = YES;
    rating.accessibilityIdentifier = @"wd.rating.current";
    [rating setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [rating setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

    UITextView *definition = [[UITextView alloc] initWithFrame:CGRectZero];
    definition.font = [UIFont systemFontOfSize:(CGFloat)self.lookupFontSize];
    definition.editable = NO;
    definition.dataDetectorTypes = UIDataDetectorTypeNone;
    definition.selectable = NO;
    definition.scrollEnabled = YES;
    definition.backgroundColor = [UIColor clearColor];
    definition.textContainerInset = UIEdgeInsetsMake(2, 0, 4, 0);
    definition.textContainer.lineFragmentPadding = 0;
    definition.accessibilityIdentifier = @"wd.lookup.detail";
    definition.accessibilityLabel = @"词典释义";
    [definition setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisVertical];
    [definition setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisVertical];

    self.extendLeft = [self chapterButton:@"← 前词" identifier:@"wd.lookup.previous" action:@selector(extendLookup:)];
    self.extendRight = [self chapterButton:@"后词 →" identifier:@"wd.lookup.next" action:@selector(extendLookup:)];
    self.extendLeft.accessibilityLabel = @"向前扩选一个词";
    self.extendRight.accessibilityLabel = @"向后扩选一个词";
    for (UIButton *ext in @[self.extendLeft, self.extendRight]) {
        ext.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        ext.titleLabel.adjustsFontSizeToFitWidth = YES;
        ext.titleLabel.minimumScaleFactor = 0.8;
        ext.layer.cornerRadius = 6;
        ext.layer.borderWidth = 0.5;
        ext.clipsToBounds = YES;
    }
    self.lookupExtendLeftWidth = [self.extendLeft.widthAnchor constraintEqualToConstant:72];
    self.lookupExtendRightWidth = [self.extendRight.widthAnchor constraintEqualToConstant:72];
    self.lookupExtendLeftWidth.active = YES;
    self.lookupExtendRightWidth.active = YES;

    UIStackView *expandRow = [[UIStackView alloc] init];
    expandRow.distribution = UIStackViewDistributionFillEqually;
    expandRow.spacing = 6;
    self.lookupExpandRowHeight = [expandRow.heightAnchor constraintEqualToConstant:30];

    UIStackView *ratings = [[UIStackView alloc] initWithFrame:CGRectZero];
    ratings.distribution = UIStackViewDistributionFillEqually;
    ratings.spacing = 6;
    NSArray *grades = WDRatings();
    for (NSUInteger n = 0; n < grades.count; ++n) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.tag = (NSInteger)n;
        button.enabled = self.storage.canSaveState;
        button.titleLabel.font = [UIFont boldSystemFontOfSize:16];
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.titleLabel.minimumScaleFactor = 0.75;
        button.layer.cornerRadius = 6;
        button.layer.borderWidth = 0.5;
        button.clipsToBounds = YES;
        [button setTitle:[@"✓" stringByAppendingString:grades[n]] forState:UIControlStateSelected];
        button.accessibilityLabel = [@"评级 " stringByAppendingString:grades[n]];
        button.accessibilityIdentifier = [@"wd.rating." stringByAppendingString:grades[n]];
        [button setTitle:grades[n] forState:UIControlStateNormal];
        [button addTarget:self action:@selector(rateWord:) forControlEvents:UIControlEventTouchUpInside];
        [ratings addArrangedSubview:button];
    }
    self.lookupRatingsHeight = [ratings.heightAnchor constraintEqualToConstant:38];

    UIStackView *bottomBar = [[UIStackView alloc] initWithArrangedSubviews:@[self.extendLeft, ratings, self.extendRight]];
    bottomBar.axis = UILayoutConstraintAxisHorizontal;
    bottomBar.alignment = UIStackViewAlignmentFill;
    bottomBar.spacing = 6;
    self.lookupBottomHeight = [bottomBar.heightAnchor constraintEqualToConstant:42];
    self.lookupBottomHeight.active = YES;

    UIStackView *contentStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        headerRow, compactSpeechRow, self.lookupTabs, excerpt, rating, definition, bottomBar
    ]];
    contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    contentStack.axis = UILayoutConstraintAxisVertical;
    contentStack.alignment = UIStackViewAlignmentFill;
    contentStack.spacing = 4;
    [card addSubview:contentStack];
    [self.view addSubview:card];

    self.lookupCard = card;
    self.lookupTopBorder = topBorder;
    self.lookupHeaderRow = headerRow;
    self.lookupTitleRow = titleRow;
    self.lookupHeaderControls = headerControls;
    self.lookupCompactSpeechRow = compactSpeechRow;
    self.lookupBottomBar = bottomBar;
    self.lookupExpandRow = expandRow;
    self.lookupWord = word;
    self.lookupRank = rank;
    self.lookupSourceBadge = sourceBadge;
    self.lookupExcerpt = excerpt;
    self.lookupFontMinus = fontMinus;
    self.lookupFontPlus = fontPlus;
    self.lookupExpandButton = expandBtn;
    self.lookupCloseButton = close;
    self.lookupRatings = ratings;
    self.lookupDefinition = definition;
    self.lookupRating = rating;

    self.lookupCardHeight = [card.heightAnchor constraintEqualToConstant:420];
    self.lookupCardHeight.priority = UILayoutPriorityDefaultHigh;
    self.lookupCardHeight.active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [card.bottomAnchor constraintEqualToAnchor:self.reader.bottomAnchor],
        [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:self.topLayoutGuide.bottomAnchor constant:8],
        [topBorder.topAnchor constraintEqualToAnchor:card.topAnchor],
        [topBorder.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [topBorder.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [topBorder.heightAnchor constraintEqualToConstant:1],
        [contentStack.topAnchor constraintEqualToAnchor:topBorder.bottomAnchor constant:6],
        [contentStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [contentStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [contentStack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-8]
    ]];
    [self updateLookupFontButtons];
    [self updateLookupExpandButton];
}

- (void)updateLookupShadowPath {
    if (!self.lookupCard || self.lookupCard.hidden || CGRectIsEmpty(self.lookupCard.bounds)) return;
    self.lookupCard.layer.shadowPath = [UIBezierPath bezierPathWithRect:self.lookupCard.bounds].CGPath;
}

- (void)updateLookupCardHeight {
    CGFloat readerH = CGRectGetHeight(self.reader.bounds);
    if (readerH <= 0) return;
    CGFloat target;
    if (self.lookupExpanded) {
        target = MIN(readerH - 20.0, MAX(560.0, floor(readerH * 0.78)));
    } else {
        CGFloat minDefault = self.lookupCompactMode ? 430.0 : 420.0;
        target = MIN(floor(readerH * 0.85), MAX(minDefault, floor(readerH * 0.48)));
    }
    if (target > readerH - 12.0) target = MAX(240.0, readerH - 12.0);
    if (fabs(self.lookupCardHeight.constant - target) > 0.5) {
        self.lookupCardHeight.constant = target;
    }
}

- (void)updateLookupLayoutForWidth:(CGFloat)width {
    if (!self.lookupCard || width <= 0) return;
    BOOL compact = width < 640.0;
    self.lookupHeaderHeight.constant = self.lookupWordCount > 1 ? (compact ? 66 : 74) : (compact ? 36 : 40);
    if (self.lookupLayoutInitialized && compact == self.lookupCompactMode) return;
    self.lookupLayoutInitialized = YES;
    self.lookupCompactMode = compact;

    [self.lookupHeaderControls removeArrangedSubview:self.speech];
    [self.lookupCompactSpeechRow removeArrangedSubview:self.speech];
    [self.speech removeFromSuperview];

    [self.lookupTitleRow removeArrangedSubview:self.lookupSourceBadge];
    [self.lookupCompactSpeechRow removeArrangedSubview:self.lookupSourceBadge];
    [self.lookupSourceBadge removeFromSuperview];

    for (UIView *v in [self.lookupBottomBar.arrangedSubviews copy]) {
        [self.lookupBottomBar removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (UIView *v in [self.lookupExpandRow.arrangedSubviews copy]) {
        [self.lookupExpandRow removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    if (compact) {
        self.lookupWord.font = [UIFont boldSystemFontOfSize:18];
        [self.lookupCompactSpeechRow addArrangedSubview:self.speech];
        [self.lookupCompactSpeechRow addArrangedSubview:self.lookupSourceBadge];
        self.lookupCompactSpeechHeight.active = YES;
        self.lookupCompactSpeechRow.hidden = NO;

        [self.lookupExpandRow addArrangedSubview:self.extendLeft];
        [self.lookupExpandRow addArrangedSubview:self.extendRight];
        self.lookupBottomBar.axis = UILayoutConstraintAxisVertical;
        self.lookupBottomBar.spacing = 4;
        self.lookupBottomHeight.active = NO;
        self.lookupExtendLeftWidth.active = NO;
        self.lookupExtendRightWidth.active = NO;
        self.lookupExpandRowHeight.active = YES;
        self.lookupRatingsHeight.active = YES;
        self.lookupRatings.spacing = 4;
        [self.lookupBottomBar addArrangedSubview:self.lookupExpandRow];
        [self.lookupBottomBar addArrangedSubview:self.lookupRatings];
    } else {
        self.lookupWord.font = [UIFont boldSystemFontOfSize:20];
        [self.lookupTitleRow addArrangedSubview:self.lookupSourceBadge];
        [self.lookupHeaderControls insertArrangedSubview:self.speech atIndex:0];
        self.lookupCompactSpeechHeight.active = NO;
        self.lookupCompactSpeechRow.hidden = YES;

        self.lookupExpandRowHeight.active = NO;
        self.lookupRatingsHeight.active = NO;
        self.lookupBottomBar.axis = UILayoutConstraintAxisHorizontal;
        self.lookupBottomBar.spacing = 6;
        self.lookupRatings.spacing = 6;
        [self.lookupBottomBar addArrangedSubview:self.extendLeft];
        [self.lookupBottomBar addArrangedSubview:self.lookupRatings];
        [self.lookupBottomBar addArrangedSubview:self.extendRight];
        self.lookupExtendLeftWidth.active = YES;
        self.lookupExtendRightWidth.active = YES;
        self.lookupBottomHeight.active = YES;
    }
}

- (void)updateLookupFontButtons {
    self.lookupFontMinus.enabled = self.lookupFontSize > 14;
    self.lookupFontPlus.enabled = self.lookupFontSize < 26;
    NSString *value = [NSString stringWithFormat:@"当前 %ld pt", (long)self.lookupFontSize];
    self.lookupFontMinus.accessibilityValue = value;
    self.lookupFontPlus.accessibilityValue = value;
}

- (void)decreaseLookupFont { [self adjustLookupFontSize:-1]; }
- (void)increaseLookupFont { [self adjustLookupFontSize:1]; }

- (void)adjustLookupFontSize:(NSInteger)delta {
    NSInteger next = MIN(26, MAX(14, self.lookupFontSize + delta));
    if (next == self.lookupFontSize) return;
    self.lookupFontSize = next;
    [[NSUserDefaults standardUserDefaults] setInteger:next forKey:@"wd.lookup.fontSize"];
    [self updateLookupFontButtons];
    if (!self.lookupCard.hidden) {
        [self presentDefinitionAtIndex:self.lookupTabIndex preservingOffset:YES offset:self.lookupDefinition.contentOffset];
    }
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
        [NSString stringWithFormat:@"查词字号 %ld pt", (long)next]);
}

- (void)updateLookupExpandButton {
    NSString *title = self.lookupExpanded ? @"收起" : @"展开";
    [self.lookupExpandButton setTitle:title forState:UIControlStateNormal];
    self.lookupExpandButton.accessibilityLabel = self.lookupExpanded ? @"收起查词卡" : @"展开查词卡";
    self.lookupExpandButton.accessibilityValue = self.lookupExpanded ? @"大屏高度" : @"默认高度";
}

- (void)toggleLookupExpanded {
    self.lookupExpanded = !self.lookupExpanded;
    [self updateLookupExpandButton];
    [self updateLookupCardHeight];
    [self.view setNeedsLayout];
    __weak WDReaderViewController *weakSelf = self;
    [UIView animateWithDuration:0.22 animations:^{
        [weakSelf.view layoutIfNeeded];
        [weakSelf updateLookupShadowPath];
    } completion:^(BOOL finished) {
        (void)finished;
        [weakSelf updateLookupShadowPath];
    }];
}

- (void)toggleExcerptExpanded {
    self.lookupExcerptExpanded = !self.lookupExcerptExpanded;
    self.lookupExcerpt.numberOfLines = self.lookupExcerptExpanded ? 3 : 1;
    self.lookupExcerpt.accessibilityHint = self.lookupExcerptExpanded ? @"轻点收起原句" : @"轻点展开完整原句";
    [self.lookupCard layoutIfNeeded];
    [self updateLookupShadowPath];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    for (UIView *view = touch.view; view && view != self.reader; view = view.superview)
        if ([view isKindOfClass:[WDReaderPicture class]]) return NO;
    return YES;
}

- (void)previewPicture:(WDReaderPicture *)button {
    UIImage *image = button.currentImage;
    if (!image || self.presentedViewController || self.rotating) return;
    [self stopReading];
    [self hideLookup];
    WDImagePreviewViewController *preview = [[WDImagePreviewViewController alloc]
        initWithImage:image assetID:button.assetID storage:self.storage];
    __weak WDReaderViewController *weakSelf = self;
    preview.onDismiss = ^{ [weakSelf noteReadingActivity]; };
    [self presentViewController:preview animated:YES completion:nil];
}

- (void)removePicture:(NSNumber *)key {
    WDReaderPicture *button = self.pictureViews[key];
    [button.request cancel];
    [button removeFromSuperview];
    [self.pictureViews removeObjectForKey:key];
}

- (void)layoutPictures {
    NSMutableArray *unused = [self.pictureViews.allKeys mutableCopy];
    [self.chapterLayout enumeratePicturesInTextView:self.reader
        usingBlock:^(NSUInteger index, NSString *asset, CGRect frame) {
        NSNumber *key = @(index);
        [unused removeObject:key];
        NSUInteger pixels = MIN(2048, ceil(MAX(frame.size.width, frame.size.height) * [UIScreen mainScreen].scale));
        WDReaderPicture *button = self.pictureViews[key];
        if (button && button.pixels != pixels) {
            [self removePicture:key];
            button = nil;
        }
        if (!button) {
            button = [[WDReaderPicture alloc] initWithFrame:frame];
            button.pixels = pixels;
            button.assetID = asset;
            button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
            button.contentVerticalAlignment = UIControlContentVerticalAlignmentFill;
            button.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.10];
            button.accessibilityLabel = @"正在载入正文插图";
            button.accessibilityIdentifier = [NSString stringWithFormat:@"wd.reader.image.%@", key];
            [button setTitle:@"插图载入中…" forState:UIControlStateNormal];
            [button addTarget:self action:@selector(previewPicture:) forControlEvents:UIControlEventTouchUpInside];
            self.pictureViews[key] = button;
            [self.reader addSubview:button];
            // No button reuse across chapters or size changes. A delayed callback
            // must match the actual visible button, not just a repeated asset ID.
            __weak WDReaderPicture *weakButton = button;
            __weak WDReaderViewController *weakSelf = self;
            button.request = [WDBookMedia loadAsset:asset storage:self.storage maxPixelSize:pixels
                completion:^(UIImage *image) {
                    WDReaderPicture *target = weakButton;
                    if (!target || weakSelf.pictureViews[key] != target) return;
                    target.request = nil;
                    target.accessibilityLabel = image ? @"正文插图，轻点放大" : @"无法载入插图";
                    [target setTitle:image ? nil : @"无法载入插图" forState:UIControlStateNormal];
                    [target setImage:image forState:UIControlStateNormal];
                    target.imageView.contentMode = UIViewContentModeScaleAspectFit;
                }];
        }
        [button setTitleColor:self.chapterTitle.textColor forState:UIControlStateNormal];
        button.frame = frame;
    }];
    for (NSNumber *key in unused) [self removePicture:key];
}

- (void)showChapter:(NSUInteger)index {
    [self stopReading];
    self.startAfterRestore = NO;
    NSTimeInterval started = [WDBenchLogger now];
    [self hideLookup];
    self.currentChapter = index;
    self.searchButton.enabled = self.contentsButton.enabled = self.chapters.count > 0;
    self.previousButton.enabled = index > 0 && index < self.chapters.count;
    self.nextButton.enabled = index + 1 < self.chapters.count;
    self.restoredAnchor = nil;
    self.chapterTitle.text = index < self.chapters.count ? self.chapters[index][@"title"] : @"";
    self.chapterTitle.accessibilityLabel = self.chapterTitle.text;
    self.chapterPercent = -1;
    self.chapterProgress.text = self.chapterProgress.accessibilityLabel = @"";
    self.chapterMeter.progress = 0;
    self.chapterEndButton.hidden = YES;
    self.preparedRange = NSMakeRange(0, 0);
    self.status.hidden = YES;
    for (NSNumber *key in self.pictureViews.allKeys) [self removePicture:key];
    self.chapterLayout = nil;
    self.phraseHighlights = nil;
    [self.body replaceCharactersInRange:NSMakeRange(0, self.body.length) withString:@""];
    self.reader.contentInset = UIEdgeInsetsZero;
    self.reader.contentOffset = CGPointZero;
    [self updateChapterProgress];

    if (index >= self.chapters.count) {
        self.title = @"WordDrizzle";
        self.status.text = self.chapters.count ? @"本书没有可阅读的正文。" : @"没有可以打开的章节。";
        self.status.hidden = NO;
        return;
    }

    NSDictionary<NSString *, id> *chapter = self.chapters[index];
    self.title = chapter[@"title"];
    NSNumber *chapterID = chapter[@"chapter_index"];
    NSNumber *charCount = chapter[@"char_count"];
    BOOL wordJump = self.initialLayout != nil && !self.openingBookmark;
    self.openingBookmark = NO;
    self.chapterLayout = self.initialLayout;
    self.initialLayout = nil;
    if (!self.chapterLayout) {
        NSArray *paragraphs = [self.storage paragraphsForChapterID:chapterID.integerValue];
        self.chapterLayout = [[WDTextLayout alloc] initWithParagraphs:paragraphs
                                                     expectedLength:charCount.unsignedIntegerValue];
    }
    NSArray *placements = self.chapterLayout ? [WDBookMedia placementsInStorage:self.storage chapter:chapterID.integerValue] : nil;
    NSAttributedString *display = [self.chapterLayout displayTextWithPlacements:placements];
    // Pending/restored anchors are display indices only for the life of this
    // chapter. Selection, word context and persistence remain source UTF-16.
    NSUInteger opening = [self.chapterLayout displayIndexForSourceIndex:self.openingSourceIndex.unsignedIntegerValue
                                                      includingPictures:!wordJump];
    self.openingSourceIndex = nil;
    if (!display.length) {
        self.status.text = self.chapterLayout ? @"本章没有正文。" : @"无法读取本章，可以切换到其他章节。";
        self.status.hidden = NO;
        return;
    }
    self.startAfterRestore = YES;
    self.pendingRestore = @(opening < display.length ? opening : 0);
    [self.body setAttributedString:display];
    [self applyAppearance];
    [WDBenchLogger logEvent:@"chapter" startedAt:started];
}

- (void)goToChapter:(NSUInteger)index {
    self.pendingRestore = nil;
    [self showChapter:index];
    if (self.body.length) [self persistPosition:0];
}

- (void)persistPosition:(NSUInteger)offset {
    if (!self.storage.canSaveState || self.currentChapter >= self.chapters.count ||
        offset > self.chapterLayout.text.length) return;
    NSNumber *chapterID = self.chapters[self.currentChapter][@"chapter_index"];
    if ([chapterID isEqual:self.savedChapterID] && offset == self.savedOffset) return;
    if ([self.storage saveReadingProgressForChapterID:chapterID.integerValue charOffset:offset]) {
        self.savedChapterID = chapterID;
        self.savedOffset = offset;
        self.navigationItem.prompt = nil;
    } else {
        self.navigationItem.prompt = @"本次阅读位置未保存";
    }
}

- (void)persistVisiblePosition {
    if (self.pendingRestore || self.rotating || self.preparing || !self.chapterLayout) return;
    NSUInteger display = [self visibleDisplayAnchor];
    if (display != NSNotFound)
        [self persistPosition:[self.chapterLayout sourceRangeForDisplayRange:NSMakeRange(display, 0)].location];
}

// Only foreground time in a loaded, uncovered reader counts. Uptime measures
// intervals; wall time is only the local-day anchor for storage. Keep fractions
// across chapter changes and limit an unattended page to two minutes.
- (void)flushReading {
    if (!self.readingStart) return;
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    NSTimeInterval elapsed = self.readingFraction + MAX(0, MIN(now, self.readingDeadline) - self.readingUptime);
    NSUInteger seconds = (NSUInteger)floor(elapsed);
    if ((seconds || self.pendingCharacters) &&
        ![self.storage recordReadingAtDate:self.readingStart durationSeconds:seconds characterCount:self.pendingCharacters])
        self.navigationItem.prompt = @"本次阅读统计未保存";
    self.pendingCharacters = 0;
    self.readingFraction = elapsed - seconds;
    self.readingUptime = now;
    self.readingStart = [NSDate date];
}

- (void)stopReading {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkpointReading) object:nil];
    [self flushReading];
    self.readingStart = nil;
    self.dragSource = NSMakeRange(0, 0);
}

- (void)checkpointReading {
    if (!self.readingStart) return;
    if (!self.readerVisible || self.presentedViewController ||
        [UIApplication sharedApplication].applicationState != UIApplicationStateActive ||
        [NSProcessInfo processInfo].systemUptime >= self.readingDeadline) {
        [self stopReading];
        return;
    }
    [self flushReading];
    [self performSelector:@selector(checkpointReading) withObject:nil afterDelay:60];
}

- (void)noteReadingActivity {
    if (!self.readerVisible || !self.storage.canSaveState || self.presentedViewController ||
        [UIApplication sharedApplication].applicationState != UIApplicationStateActive ||
        self.pendingRestore || !self.body.length || !self.chapterLayout) return;
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    if (self.readingStart && now >= self.readingDeadline) [self stopReading];
    if (!self.readingStart) {
        self.readingStart = [NSDate date];
        self.readingUptime = now;
        [self performSelector:@selector(checkpointReading) withObject:nil afterDelay:60];
    }
    self.readingDeadline = now + 120;
}

// Start only on a real page turn or drag. Cap a long fling at the source
// text that was actually on screen, excluding all attachment placeholders.
- (NSRange)visibleSourcePage {
    if (!self.readingStart || self.preparing || self.rotating || self.pendingRestore ||
        !self.body.length || CGRectIsEmpty(self.reader.bounds)) return NSMakeRange(0, 0);
    UIEdgeInsets inset = self.reader.textContainerInset;
    CGRect box = CGRectOffset(self.reader.bounds, -inset.left, -inset.top);
    NSRange glyphs = [self.glossLayout glyphRangeForBoundingRect:box inTextContainer:self.reader.textContainer];
    if (!glyphs.length || glyphs.location == NSNotFound) return NSMakeRange(0, 0);
    NSRange page = [self.chapterLayout sourceRangeForDisplayRange:
        [self.glossLayout characterRangeForGlyphRange:glyphs actualGlyphRange:NULL]];
    // A restored source position may be part-way into the first visible line.
    NSUInteger anchor = [self visibleDisplayAnchor];
    if (anchor >= self.body.length) return NSMakeRange(0, 0);
    NSUInteger start = [self.chapterLayout sourceRangeForDisplayRange:NSMakeRange(anchor, 0)].location;
    start = MAX(start, page.location);
    return start < NSMaxRange(page) ? NSMakeRange(start, NSMaxRange(page) - start) : NSMakeRange(0, 0);
}

- (void)creditReadingFrom:(NSRange)page to:(NSUInteger)end {
    if (!self.readingStart || !page.length || end == NSNotFound || end <= page.location ||
        self.preparing || self.rotating || self.pendingRestore || NSMaxRange(page) > self.chapterLayout.text.length) return;
    NSRange advanced = NSMakeRange(page.location, MIN(page.length, end - page.location));
    NSNumber *key = @(self.currentChapter);
    NSMutableIndexSet *seen = self.readSpans[key];
    if (!seen) self.readSpans[key] = seen = [NSMutableIndexSet indexSet];
    self.pendingCharacters += advanced.length - [seen countOfIndexesInRange:advanced];
    [seen addIndexesInRange:advanced];
}

- (void)finishReadingTurn:(NSRange)page {
    if (!page.length || !self.readingStart || self.rotating || self.pendingRestore || self.preparing) return;
    NSUInteger anchor = [self visibleDisplayAnchor];
    if (anchor < self.body.length)
        [self creditReadingFrom:page to:[self.chapterLayout sourceRangeForDisplayRange:NSMakeRange(anchor, 0)].location];
}

- (void)popoverPresentationControllerDidDismissPopover:(UIPopoverPresentationController *)controller {
    [self noteReadingActivity];
}

- (void)didBecomeActive:(NSNotification *)notification {
    [self noteReadingActivity];
}

- (void)willResignActive:(NSNotification *)notification {
    (void)notification;
    [self stopReading];
    [self persistVisiblePosition];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    WDApplyNavigationBarTheme(self.navigationController.navigationBar, self.theme);
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
    NSInteger lookupSize = [[NSUserDefaults standardUserDefaults] integerForKey:@"wd.lookup.fontSize"];
    if (lookupSize < 14 || lookupSize > 26) lookupSize = 17;
    if (lookupSize != self.lookupFontSize) {
        self.lookupFontSize = lookupSize;
        [self updateLookupFontButtons];
        if (!self.lookupCard.hidden) {
            [self presentDefinitionAtIndex:self.lookupTabIndex preservingOffset:YES offset:self.lookupDefinition.contentOffset];
        }
    }
    self.glossHideMode = WDNormalizedGlossHideMode([NSUserDefaults standardUserDefaults]);
    // A rating can change outside this reader (e.g. a vocabulary review).
    [self.storage invalidatePhraseIndex];
    self.phraseHighlights = nil;
    self.preparedRange = NSMakeRange(0, 0);
    [self.summaries removeAllObjects];
    [self queueDecoration];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.readerVisible = YES;
    [self noteReadingActivity];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self finishSelection];
    self.readerVisible = NO;
    [self stopReading];
    [WDOfflineSpeech stop];
    // Returning to the shelf may interrupt scrolling before its final callback.
    [self persistVisiblePosition];
    [self showImmersiveReader:NO];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (scrollView != self.reader) return;
    [self noteReadingActivity];
    self.dragSource = [self visibleSourcePage];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (scrollView == self.reader && !decelerate) [self finishReadingDrag];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView == self.reader) [self finishReadingDrag];
}

- (void)finishReadingDrag {
    [self decorateViewport:NO matchingKey:nil];
    [self finishReadingTurn:self.dragSource];
    self.dragSource = NSMakeRange(0, 0);
    [self persistVisiblePosition];
}

// Decorate two viewports at a time, off the draw path. Each cache entry has
// only one short gloss, a rank and a rating; large definitions are tap-only.
- (void)queueDecoration {
    // finishReadingDrag and finishSelection refresh the final viewport.
    // Never interrupt UIKit's pan or inertia with SQLite and TextKit edits.
    if (self.reader.dragging || self.reader.decelerating || self.dragLink) return;
    if (self.refreshQueued || !self.body.length || self.preparing) return;
    self.refreshQueued = YES;
    __weak WDReaderViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        WDReaderViewController *reader = weakSelf;
        reader.refreshQueued = NO;
        if (reader.reader.dragging || reader.reader.decelerating || reader.dragLink) return;
        [reader decorateViewport:NO matchingKey:nil];
    });
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView == self.reader) {
        if (!self.preparing && !self.pendingRestore && fabs(scrollView.contentOffset.y - self.restoredY) >= 0.5)
            self.restoredAnchor = nil;
        if (!self.preparing && scrollView.contentInset.bottom > 0 && scrollView.contentOffset.y <=
                MAX(0, scrollView.contentSize.height - CGRectGetHeight(scrollView.bounds)))
            scrollView.contentInset = UIEdgeInsetsZero;
        [self layoutChapterEnd];
        [self queueDecoration];
    }
}

- (NSDictionary *)summary:(NSString *)key {
    NSDictionary *item = [self.summaries objectForKey:key];
    if (item) return item;
    // Skip the English dictionary on non-Latin runs, but keep saved vocabulary colors.
    BOOL asciiWord = WDHasASCIILetter(key);
    NSDictionary *entry = asciiWord ? [self.storage summaryForWord:key] : nil;
    id rank = entry[@"freq_rank"];
    item = @{@"forms":[WDStorage headwordCandidatesForWord:key], @"lemma":entry[@"lemma"] ?: @"", @"rating":[self.storage ratingForWord:key] ?: @"",
             @"gloss":WDShortGloss(entry[@"brief_zh"] ?: @""),
             @"freq_rank":[rank isKindOfClass:[NSNumber class]] ? rank : @0,
             @"unranked_rare": @(asciiWord && [WDStorage hasFrequencyTable])};
    if (self.summaries.count >= 1500) [self.summaries removeObjectForKey:self.summaries.keyEnumerator.nextObject];
    [self.summaries setObject:item forKey:key];
    return item;
}

- (void)decorateWord:(NSString *)key range:(NSRange)range {
    range = [self.chapterLayout displayRangeForSourceRange:range];
    NSDictionary *item = [self summary:key];
    NSString *rating = item[@"rating"];
    NSString *gloss = item[@"gloss"];
    NSInteger rank = [item[@"freq_rank"] integerValue];
    BOOL unrankedRare = [item[@"unranked_rare"] boolValue];
    NSInteger grade = rating.integerValue;
    BOOL rated = grade >= 1 && grade <= 5;
    BOOL hidden = [rating isEqualToString:@"w"] || [rating isEqualToString:@"i"] ||
                  (!rated && rank > 0 && rank <= self.userLevel);
    BOOL hideGloss = hidden ||
                     (self.glossHideMode == 1 && grade == 5) ||
                     (self.glossHideMode == 2 && grade >= 3 && grade <= 5);
    if (!hideGloss && gloss.length) [self.body addAttribute:WDGlossAttributeName value:gloss range:range];
    else [self.body removeAttribute:WDGlossAttributeName range:range];

    // Custom w/i backgrounds are opt-in only. Neither rank nor translation
    // becomes visible for those words, even if the vocabulary layer is off.
    UIColor *color = rating.length && self.layers[2].selected ? self.vocabColors[rating] : nil;
    if (!rated && !hidden && self.layers[1].selected && (rank > 0 || unrankedRare)) {
        // A saved rating owns its layer even when the user turns that layer off.
        NSUInteger band = (rank > 0 && rank <= 3000) ? 0 :
                          (rank > 0 && rank <= 6000) ? 1 :
                          (rank > 0 && rank <= 10000) ? 2 :
                          (rank > 0 && rank <= 20000) ? 3 : 4;
        color = self.frequencyColors[band];
    }
    if (color) [self.body addAttribute:NSBackgroundColorAttributeName value:color range:range];
    else [self.body removeAttribute:NSBackgroundColorAttributeName range:range];
}

// Match only the buffered viewport. Store the winning spans, not all n-grams
// or a snapshot of the user's vocabulary. Longer matches win; ties go left.
- (NSDictionary<NSValue *, NSString *> *)phraseMatches:(NSArray<NSString *> *)keys
                                                ranges:(NSArray<NSValue *> *)ranges {
    NSDictionary *index = [self.storage phraseIndex];
    if (!index.count) return @{};
    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    NSMutableArray *hits = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) {
        for (NSDictionary *entry in index[keys[i]]) {
            NSArray *tokens = entry[@"tokens"];
            if (tokens.count > keys.count - i || !self.vocabColors[entry[@"rating"]]) continue;
            NSUInteger n = 1;
            while (n < tokens.count && [tokens[n] isEqual:keys[i+n]]) n++;
            if (n != tokens.count) continue;
            NSRange span = NSUnionRange(ranges[i].rangeValue, ranges[i+n-1].rangeValue);
            if (span.length <= WDPhraseMargin)
                [hits addObject:@[@(n), [NSValue valueWithRange:span], entry[@"rating"]]];
        }
    }
    [hits sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[0] compare:a[0]];
    }];
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (NSArray *hit in hits) {
        NSRange span = [hit[1] rangeValue];
        if ([used intersectsIndexesInRange:span]) continue;
        [used addIndexesInRange:span];
        matches[hit[1]] = hit[2];
    }
    return matches;
}

- (void)decorateViewport:(BOOL)force matchingKey:(NSString *)key {
    if (!self.body.length || self.pendingRestore || self.preparing || CGRectIsEmpty(self.reader.bounds)) return;
    self.preparing = YES;
    [self layoutPictures];
    UIEdgeInsets inset = self.reader.textContainerInset;
    CGRect box = CGRectOffset(self.reader.bounds, -inset.left, -inset.top);
    NSTextContainer *container = self.reader.textContainer;
    NSRange glyphs = [self.glossLayout glyphRangeForBoundingRect:box inTextContainer:container];
    if (!glyphs.length || glyphs.location == NSNotFound) {
        self.preparing = NO;
        return;
    }
    NSRange visible = [self.chapterLayout sourceRangeForDisplayRange:
        [self.glossLayout characterRangeForGlyphRange:glyphs actualGlyphRange:NULL]];
    BOOL prepared = visible.length && NSIntersectionRange(visible, self.preparedRange).length == visible.length;
    if ((!force && prepared) || !visible.length) {
        self.preparing = NO;
        return;
    }
    if (!prepared) {
        self.phraseHighlights = nil;
        CGRect expanded = CGRectInset(box, 0, -CGRectGetHeight(box) / 2);
        NSRange more = [self.glossLayout glyphRangeForBoundingRect:expanded inTextContainer:container];
        self.preparedRange = more.length && more.location != NSNotFound ?
            [self.chapterLayout sourceRangeForDisplayRange:
                [self.glossLayout characterRangeForGlyphRange:more actualGlyphRange:NULL]] : visible;
        key = nil; // A fresh viewport needs all layers, even if a rating just changed.
    }
    CGPoint offset = self.reader.contentOffset;
    NSString *text = self.chapterLayout.text;
    if (self.preparedRange.location >= text.length || self.preparedRange.length > text.length - self.preparedRange.location) {
        self.preparing = NO;
        return;
    }
    // A word split by a soft wrap can straddle the prefetch window. Search
    // only a bounded margin for whitespace, never an entire long paragraph.
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    // Include phrase context beyond both edges, even for soft line wraps.
    BOOL collect = self.layers[2].selected && !self.phraseHighlights && [self.storage phraseIndex].count > 0;
    NSUInteger margin = collect ? WDPhraseMargin : 0;
    NSUInteger start = self.preparedRange.location - MIN(margin, self.preparedRange.location);
    NSUInteger end = MIN(text.length, NSMaxRange(self.preparedRange) + margin);
    NSUInteger limit = MIN(128, start);
    while (limit && ![space characterIsMember:[text characterAtIndex:start - 1]]) { start--; limit--; }
    limit = MIN(128, text.length - end);
    while (limit && ![space characterIsMember:[text characterAtIndex:end]]) { end++; limit--; }
    NSRange words = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end - start)];
    NSMutableSet *dirtyForms = key ? [NSMutableSet setWithObjects:key, self.lookupKey, nil] : nil;
    NSMutableArray *keys = collect ? [NSMutableArray array] : nil;
    NSMutableArray *ranges = collect ? [NSMutableArray array] : nil;
    [self.body beginEditing];
    // Also clear spaces previously covered by a rated phrase.
    if (!key) [self.body removeAttribute:NSBackgroundColorAttributeName range:[self.chapterLayout displayRangeForSourceRange:self.preparedRange]];
    [text enumerateSubstringsInRange:words
        options:NSStringEnumerationByWords | NSStringEnumerationSubstringNotRequired
        usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
            @autoreleasepool {
                if ((range.location == start && start && ![space characterIsMember:[text characterAtIndex:start - 1]]) ||
                    (NSMaxRange(range) == end && end < text.length && ![space characterIsMember:[text characterAtIndex:end]])) return;
                NSString *word = [self.chapterLayout wordKeyForRange:range];
                if (!word) return;
                if (collect) {
                    [keys addObject:word];
                    [ranges addObject:[NSValue valueWithRange:range]];
                }
                // Margin tokens are for phrase matching only, never dictionary lookups.
                if (!NSIntersectionRange(range, self.preparedRange).length) return;
                // Unaffected forms still have a cached summary. Missing ones
                // include every invalidated inflection and any evicted entry.
                if (key && !self.summaries[word]) [dirtyForms addObject:word];
                if (!key || [dirtyForms containsObject:word]) {
                    [self decorateWord:word range:range];
                }
            }
        }];
    if (collect) self.phraseHighlights = [self phraseMatches:keys ranges:ranges];
    if (self.layers[2].selected) {
        for (NSValue *span in self.phraseHighlights) {
            if (!NSIntersectionRange(span.rangeValue, self.preparedRange).length) continue;
            UIColor *color = self.vocabColors[self.phraseHighlights[span]];
            if (color) [self.body addAttribute:NSBackgroundColorAttributeName value:color range:[self.chapterLayout displayRangeForSourceRange:span.rangeValue]];
        }
    }
    [self.body endEditing];
    // Decoration never changes typography. Preserve even a partially visible
    // first line instead of snapping to a page or rebuilding the text view.
    if (!CGPointEqualToPoint(offset, self.reader.contentOffset)) [self.reader setContentOffset:offset animated:NO];
    if (!key) [self.glossLayout invalidateDisplayForCharacterRange:[self.chapterLayout displayRangeForSourceRange:self.preparedRange]];
    self.preparing = NO;
}

- (void)refreshLookupColors {
    BOOL night = self.theme == 2;
    BOOL pureWhite = self.theme == 1;
    UIColor *accent = self.lookupCard.tintColor;
    UIColor *soft = [accent colorWithAlphaComponent:night ? 0.18 : 0.11];
    UIColor *btnBg = night ? WDSettingsColor(@"#2A333D") :
        pureWhite ? WDSettingsColor(@"#E8EDF3") : WDSettingsColor(@"#EFEBE2");
    UIColor *btnBorder = night ? WDSettingsColor(@"#475569") :
        pureWhite ? WDSettingsColor(@"#CBD5E1") : WDSettingsColor(@"#D6CFC2");
    UIColor *metaInk = night ? WDSettingsColor(@"#94A3B8") : WDSettingsColor(@"#475569");
    UIColor *subtleBg = night ? WDSettingsColor(@"#26303B") :
        pureWhite ? WDSettingsColor(@"#FFFFFF") : WDSettingsColor(@"#F5F1E8");

    self.lookupRank.textColor = accent;
    self.lookupRank.backgroundColor = soft;
    self.lookupSourceBadge.textColor = metaInk;
    self.lookupSourceBadge.backgroundColor = subtleBg;
    self.lookupSourceBadge.layer.borderColor = btnBorder.CGColor;
    self.lookupExcerpt.textColor = night ? WDSettingsColor(@"#CBD5E1") : WDSettingsColor(@"#334155");

    for (UIButton *tool in @[self.lookupFontMinus, self.lookupFontPlus, self.lookupExpandButton, self.lookupCloseButton]) {
        tool.backgroundColor = subtleBg;
        tool.layer.borderColor = btnBorder.CGColor;
        [tool setTitleColor:accent forState:UIControlStateNormal];
        [tool setTitleColor:[metaInk colorWithAlphaComponent:0.5] forState:UIControlStateDisabled];
    }
    for (UIView *sub in self.speech.arrangedSubviews) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            btn.backgroundColor = subtleBg;
            btn.layer.borderColor = btnBorder.CGColor;
            [btn setTitleColor:accent forState:UIControlStateNormal];
            [btn setTitleColor:[metaInk colorWithAlphaComponent:0.5] forState:UIControlStateDisabled];
        }
    }
    for (UIButton *ext in @[self.extendLeft, self.extendRight]) {
        ext.backgroundColor = subtleBg;
        ext.layer.borderColor = btnBorder.CGColor;
        [ext setTitleColor:accent forState:UIControlStateNormal];
        [ext setTitleColor:[metaInk colorWithAlphaComponent:0.45] forState:UIControlStateDisabled];
    }
    for (UIButton *button in self.lookupRatings.arrangedSubviews) {
        button.backgroundColor = button.selected ? accent : btnBg;
        button.layer.borderColor = (button.selected ? accent : btnBorder).CGColor;
        [button setTitleColor:accent forState:UIControlStateNormal];
        [button setTitleColor:self.lookupCard.backgroundColor forState:UIControlStateSelected];
        [button setTitleColor:self.lookupCard.backgroundColor forState:UIControlStateSelected | UIControlStateHighlighted];
        [button setTitleColor:self.lookupCard.backgroundColor forState:UIControlStateSelected | UIControlStateDisabled];
    }
}

- (NSString *)activeLookupLemma {
    if (self.lookupWordCount != 1 || self.lookupTabIndex >= self.lookupEntries.count) return nil;
    NSString *raw = self.lookupEntries[self.lookupTabIndex][@"lemma"];
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *lemma = [WDStorage headwordCandidatesForWord:raw].firstObject;
    if (!lemma.length || [lemma rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound)
        return nil;
    return lemma;
}

- (NSString *)ratingKeyForLookup {
    NSString *key = self.lookupKey;
    if (!key.length || self.lookupWordCount > 1 ||
        [key rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return key;
    }
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"wd.vocab.saveByForm"]) return key;
    NSString *lemma = [self activeLookupLemma];
    if (lemma.length) return lemma;
    NSDictionary *summary = [self.storage summaryForWord:key];
    return [summary[@"lemma"] length] ? summary[@"lemma"] : key;
}

- (nullable NSString *)currentLookupRating {
    NSString *key = self.lookupKey;
    if (!key.length) return nil;
    NSString *rating = [self.storage ratingForWord:key];
    if (!rating && self.lookupWordCount == 1) {
        NSString *lemma = [self activeLookupLemma];
        if (lemma.length && ![lemma isEqualToString:key]) rating = [self.storage ratingForWord:lemma];
    }
    return rating;
}

- (void)updateRatingLabel:(nullable NSString *)rating {
    NSArray<NSString *> *grades = WDRatings();
    for (UIButton *button in self.lookupRatings.arrangedSubviews) {
        button.selected = [grades[button.tag] isEqualToString:rating];
        button.accessibilityTraits = UIAccessibilityTraitButton |
            (button.selected ? UIAccessibilityTraitSelected : 0) |
            (button.enabled ? 0 : UIAccessibilityTraitNotEnabled);
    }
    [self refreshLookupColors];
    NSString *saveKey = [self ratingKeyForLookup];
    BOOL mapped = self.lookupWordCount == 1 && saveKey.length && ![saveKey isEqualToString:self.lookupKey];
    if (!self.storage.canSaveState) {
        self.lookupRating.text = @"只读 · 不会写入学习记录";
        self.lookupRating.hidden = NO;
    } else if (rating.length) {
        self.lookupRating.text = mapped ?
            [NSString stringWithFormat:@"当前熟悉度：%@（原形 %@）", rating, saveKey] :
            [@"当前熟悉度：" stringByAppendingString:rating];
        self.lookupRating.hidden = !mapped;
    } else {
        self.lookupRating.text = mapped ?
            [NSString stringWithFormat:@"选择评级（存入原形 %@）", saveKey] :
            @"选择评级（1–5 / w / i）";
        self.lookupRating.hidden = !mapped;
    }
}

// Keep the full sentence for the v1 record. Only the card is abbreviated;
// chapter offsets identify the tapped occurrence even in "go, go, go".
- (void)showLookupContext:(NSRange)range {
    NSString *text = self.chapterLayout.text;
    NSRange para = [text paragraphRangeForRange:range];
    __block NSRange sentence = para;
    [text enumerateSubstringsInRange:para options:NSStringEnumerationBySentences | NSStringEnumerationSubstringNotRequired
        usingBlock:^(NSString *substring, NSRange span, NSRange enclosing, BOOL *stop) {
            (void)substring;
            (void)enclosing;
            if (range.location >= span.location && NSMaxRange(range) <= NSMaxRange(span)) {
                sentence = span;
                *stop = YES;
            }
        }];
    self.lookupSentence = sentence;
    [self.speech setWord:[text substringWithRange:range] sentence:[text substringWithRange:sentence]];
    NSUInteger start = range.location - MIN((NSUInteger)48, range.location - sentence.location);
    NSUInteger end = MIN(NSMaxRange(sentence), NSMaxRange(range) + 48);
    NSRange clip = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end - start)];
    NSString *prefix = clip.location > sentence.location ? @"…" : @"";
    NSString *suffix = NSMaxRange(clip) < NSMaxRange(sentence) ? @"…" : @"";
    NSString *excerpt = [NSString stringWithFormat:@"%@%@%@", prefix, [text substringWithRange:clip], suffix];
    NSRange hit = NSMakeRange(prefix.length + range.location - clip.location, range.length);
    NSMutableAttributedString *line = [[NSMutableAttributedString alloc] initWithString:excerpt
        attributes:@{NSFontAttributeName:[UIFont systemFontOfSize:14]}];
    [line addAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:14],
        NSBackgroundColorAttributeName:[UIColor colorWithRed:1 green:0.72 blue:0.12 alpha:0.38],
        NSUnderlineStyleAttributeName:@(NSUnderlineStyleSingle)} range:hit];
    self.lookupExcerpt.attributedText = line;
    self.lookupExcerpt.accessibilityLabel = [@"原句：" stringByAppendingString:excerpt];
}

- (void)rateWord:(UIButton *)sender {
    NSTimeInterval started = [WDBenchLogger now];
    NSString *key = [self ratingKeyForLookup];
    NSRange range = self.highlightedWord;
    if (!key || !self.storage.canSaveState || self.currentChapter >= self.chapters.count ||
        range.location >= self.chapterLayout.text.length || sender.tag < 0 || (NSUInteger)sender.tag >= WDRatings().count) return;

    NSString *context = [[self.chapterLayout.text substringWithRange:self.lookupSentence]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *rating = WDRatings()[sender.tag];
    NSNumber *chapterID = self.chapters[self.currentChapter][@"chapter_index"];
    if (![self.storage saveRating:rating forWord:key contextSentence:context
                        chapterID:chapterID.integerValue charOffset:range.location]) {
        self.lookupRating.text = @"熟悉度未保存，原评级不变。";
        self.lookupRating.hidden = NO;
        return;
    }
    if (self.lookupWordCount > 1) {
        self.phraseHighlights = nil;
        [self decorateViewport:YES matchingKey:nil];
    } else {
        for (NSString *form in self.summaries.allKeys) {
            if ([form isEqual:self.lookupKey] || [self.summaries[form][@"lemma"] isEqual:key] ||
                [self.summaries[form][@"forms"] containsObject:key])
                [self.summaries removeObjectForKey:form];
        }
        [self decorateViewport:YES matchingKey:key];
    }
    [self updateRatingLabel:rating];
    [WDBenchLogger logEvent:@"rating" startedAt:started];
}

- (void)clearWordHighlight {
    NSRange range = [self.chapterLayout displayRangeForSourceRange:self.highlightedWord];
    NSUInteger count = self.reader.textStorage.length;
    if (range.location != NSNotFound && range.location < count && range.length <= count - range.location) {
        [self.body removeAttribute:NSUnderlineStyleAttributeName range:range];
    }
    self.highlightedWord = NSMakeRange(NSNotFound, 0);
}

- (void)hideLookup {
    if (!self.lookupCard.hidden) [WDOfflineSpeech stop];
    [self clearWordHighlight];
    self.lookupKey = nil;
    self.lookupWordCount = 0;
    self.lookupCard.hidden = YES;
    self.lookupExpanded = NO;
    self.lookupExcerptExpanded = NO;
    self.lookupExcerpt.numberOfLines = 1;
    self.lookupExcerpt.accessibilityHint = @"轻点展开完整原句";
    [self updateLookupExpandButton];
    self.lookupEntries = nil;
    self.lookupTabHeight.constant = 0;
    self.lookupTabs.hidden = YES;
    self.lookupSourceBadge.hidden = YES;
    [self.lookupTabs displayEntries:@[] target:self action:@selector(switchDictionary:)];
    self.lookupDefinition.text = @"";
    self.lookupDefinition.accessibilityValue = nil;
    self.lookupExcerpt.attributedText = nil;
    self.lookupExcerpt.accessibilityLabel = nil;
    self.lookupRating.hidden = YES;
    self.lookupSentence = NSMakeRange(0, 0);
}

- (void)turnPageForward:(BOOL)forward {
    CGFloat y = [self.chapterLayout pageOffsetInTextView:self.reader forward:forward];
    if (fabs(y - self.reader.contentOffset.y) < 0.5) return;
    NSRange page = [self visibleSourcePage];
    self.restoredAnchor = nil;
    [self.reader setContentOffset:CGPointMake(0, y) animated:NO];
    [self layoutChapterEnd];
    [self decorateViewport:NO matchingKey:nil];
    [self finishReadingTurn:page];
    [self persistVisiblePosition];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b {
    return NO;
}

- (void)finishSelection {
    if (!self.dragLayer) return;
    [self.dragLink invalidate];
    self.dragLink = nil;
    [self.dragLayer removeFromSuperlayer];
    self.dragLayer = nil;
    self.dragLayout = nil;
    self.reader.scrollEnabled = YES;
    [self queueDecoration];
    [self applyTapPaging:self.tapPaging];
}

- (void)updateSelection {
    if (self.rotating || self.pendingRestore || !self.dragLayout || self.dragLayout != self.chapterLayout) { [self finishSelection]; return; }
    CGPoint point = [self.view convertPoint:self.dragPoint toView:self.reader];
    NSUInteger index = [self.chapterLayout characterIndexClosestToPoint:point inTextView:self.reader];
    if (index == NSNotFound) return;
    NSRange word = [self.chapterLayout wordRangeAtUTF16Index:index];
    if (!word.length && index) word = [self.chapterLayout wordRangeAtUTF16Index:index-1];
    if (!word.length) word = [self.chapterLayout wordRangeAtUTF16Index:index+1];
    if (!word.length) return;
    NSRange span = NSUnionRange(self.dragAnchor, word);
    if (span.length > WDPhraseMargin || NSEqualRanges(span, self.dragRange)) return;
    self.dragRange = span;
    NSRange display = [self.chapterLayout displayRangeForSourceRange:span];
    NSRange glyphs = [self.glossLayout glyphRangeForCharacterRange:display actualCharacterRange:NULL];
    UIEdgeInsets inset = self.reader.textContainerInset;
    UIBezierPath *path = [UIBezierPath bezierPath];
    [self.glossLayout enumerateEnclosingRectsForGlyphRange:glyphs withinSelectedGlyphRange:NSMakeRange(NSNotFound,0)
        inTextContainer:self.reader.textContainer usingBlock:^(CGRect rect, BOOL *stop) {
            [path appendPath:[UIBezierPath bezierPathWithRect:CGRectOffset(rect,inset.left,inset.top)]];
        }];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.dragLayer.path = path.CGPath;
    [CATransaction commit];
}

- (void)scrollSelection:(CADisplayLink *)link {
    CGRect bounds = self.reader.bounds;
    CGFloat y = [self.view convertPoint:self.dragPoint toView:self.reader].y - CGRectGetMinY(bounds);
    CGFloat speed = y < 44 ? y - 44 : MAX(0, y + 44 - CGRectGetHeight(bounds));
    if (!speed || self.dragRange.length >= WDPhraseMargin) return;
    if ((speed < 0 && self.dragRange.location == 0) ||
        (speed > 0 && NSMaxRange(self.dragRange) == self.chapterLayout.text.length)) return;
    CGPoint offset = self.reader.contentOffset;
    CGFloat limit = MAX(0, self.reader.contentSize.height - CGRectGetHeight(bounds));
    offset.y = MIN(limit, MAX(0, offset.y + MAX(-44, MIN(44, speed)) * 4 * link.duration));
    if (offset.y == self.reader.contentOffset.y) return;
    [self.reader setContentOffset:offset animated:NO];
    [self updateSelection];
    if (self.dragLayer) {
        NSUInteger index = [self.chapterLayout characterIndexClosestToPoint:
            [self.view convertPoint:self.dragPoint toView:self.reader] inTextView:self.reader];
        if (index != NSNotFound && NSUnionRange(self.dragAnchor, NSMakeRange(index, 1)).length > WDPhraseMargin)
            [self.reader setContentOffset:bounds.origin animated:NO];
    }
}

- (void)selectPhrase:(UILongPressGestureRecognizer *)press {
    if (press.state == UIGestureRecognizerStateBegan) {
        if (self.rotating || self.preparing || self.pendingRestore || !self.chapterLayout) return;
        NSRange word = [self.chapterLayout wordRangeAtPoint:[press locationInView:self.reader] inTextView:self.reader];
        if (!word.length || word.length > WDPhraseMargin) return;
        [self hideLookup];
        [self noteReadingActivity];
        self.dragLayout = self.chapterLayout;
        self.dragAnchor = word;
        self.dragRange = NSMakeRange(0,0);
        self.reader.scrollEnabled = NO;
        self.dragLayer = [CAShapeLayer layer];
        self.dragLayer.fillColor = [UIColor colorWithRed:0.15 green:0.58 blue:1 alpha:0.38].CGColor;
        [self.reader.layer addSublayer:self.dragLayer];
        self.dragLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(scrollSelection:)];
        [self.dragLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    if (!self.dragLayer) return;
    if (press.state == UIGestureRecognizerStateCancelled || press.state == UIGestureRecognizerStateFailed) {
        [self finishSelection];
        return;
    }
    self.dragPoint = [press locationInView:self.view];
    [self updateSelection];
    if (press.state != UIGestureRecognizerStateEnded || !self.dragLayer) return;
    NSRange span = self.dragRange;
    [self finishSelection];
    NSString *key = [self.chapterLayout normalizedPhraseKeyForRange:span];
    if (!key) return;
    NSString *raw = [self.chapterLayout.text substringWithRange:span];
    [UIPasteboard generalPasteboard].string = raw;
    __block NSUInteger count = 0;
    [raw enumerateSubstringsInRange:NSMakeRange(0,raw.length) options:NSStringEnumerationByWords
        usingBlock:^(NSString *token, NSRange range, NSRange enclosing, BOOL *stop) { count++; }];
    [self showLookup:key range:span count:count startedAt:[WDBenchLogger now]];
    self.lookupRating.text = [@"已复制 · " stringByAppendingString:self.lookupRating.text ?: @""];
    self.lookupRating.hidden = NO;
    if (self.storage.canSaveState) [self.storage recordLookupForWord:[self ratingKeyForLookup]];
}

- (void)didTapReader:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded || self.rotating || self.preparing || self.pendingRestore) return;
    if (!self.body.length) {
        [self showImmersiveReader:NO];
        return;
    }
    [self noteReadingActivity];
    NSTimeInterval started = [WDBenchLogger now];
    CGPoint point = [gesture locationInView:self.reader];
    NSRange range = [self.chapterLayout wordRangeAtPoint:point inTextView:self.reader];
    NSString *key = [self.chapterLayout wordKeyForRange:range];
    if (!key) {
        // A real word always wins, even inside the 15% edge zones.
        BOOL hadLookup = !self.lookupCard.hidden;
        if (hadLookup) {
            [self hideLookup];
            return;
        }
        CGRect bounds = self.reader.bounds;
        CGFloat x = point.x - CGRectGetMinX(bounds);
        CGFloat width = CGRectGetWidth(bounds);
        if (self.tapPaging && width > 0 && (x <= width * 0.15 || x >= width * 0.85))
            [self turnPageForward:x >= width * 0.85];
        else
            [self showImmersiveReader:!self.immersive];
        return;
    }

    [self showLookup:key range:range count:1 startedAt:started];
    // Count just this explicit word tap, never cache fills, phrase expansion,
    // dictionary tab switches, appearance changes, playback or ratings.
    if (self.storage.canSaveState && WDHasASCIILetter(key) && ![self.storage recordLookupForWord:[self ratingKeyForLookup]]) {
        self.lookupRating.text = @"本次查词次数未保存";
        self.lookupRating.hidden = NO;
    }
}

- (void)extendLookup:(UIButton *)button {
    if (!self.lookupKey || self.rotating || self.preparing ||
        self.pendingRestore || self.lookupCard.hidden) return;
    NSTimeInterval started = [WDBenchLogger now];
    BOOL before = button == self.extendLeft;
    NSRange next = WDNeighbor(self.chapterLayout.text, self.lookupSentence, self.highlightedWord, before);
    NSString *word = [self.chapterLayout wordKeyForRange:next];
    if (!word) return;
    NSString *phrase = [self.chapterLayout normalizedPhraseKeyForRange:NSUnionRange(next, self.highlightedWord)];
    if (!phrase) return;
    [self showLookup:phrase range:NSUnionRange(next, self.highlightedWord)
        count:self.lookupWordCount + 1 startedAt:started];
}

- (void)showLookup:(NSString *)key range:(NSRange)range count:(NSUInteger)count startedAt:(NSTimeInterval)started {
    [self clearWordHighlight];
    [self.body addAttribute:NSUnderlineStyleAttributeName value:@(NSUnderlineStyleSingle) range:[self.chapterLayout displayRangeForSourceRange:range]];
    self.definitionCache = [NSMutableDictionary dictionary];
    self.lookupWordCount = count;
    self.highlightedWord = range;
    self.lookupKey = key;

    NSArray<NSDictionary<NSString *, id> *> *definitions = WDHasASCIILetter(key) ?
        [self.storage definitionsForWord:key] : nil;
    // Check every hit, not only the highest priority dictionary: a phrase
    // never falls back to the lemma or one of its constituent words.
    NSMutableArray *matches = [NSMutableArray array];
    for (NSDictionary *entry in definitions)
        if (count == 1 || [entry[@"headword"] isEqualToString:key]) [matches addObject:entry];
    self.lookupEntries = matches;
    BOOL multiDict = matches.count > 1;
    self.lookupTabHeight.constant = multiDict ? 34 : 0;
    [self.lookupTabs displayEntries:matches target:self action:@selector(switchDictionary:)];
    self.lookupTabs.hidden = !multiDict;
    if (matches.count == 1) {
        NSString *dictTitle = matches[0][@"dictionaryTitle"] ?: @"本书词典";
        self.lookupSourceBadge.text = [NSString stringWithFormat:@" %@ ", dictTitle];
        self.lookupSourceBadge.accessibilityLabel = [@"查词来源，" stringByAppendingString:dictTitle];
        self.lookupSourceBadge.hidden = NO;
    } else {
        self.lookupSourceBadge.text = @"";
        self.lookupSourceBadge.accessibilityLabel = nil;
        self.lookupSourceBadge.hidden = YES;
    }
    [self presentDefinitionAtIndex:0];
    [self showLookupContext:range];
    self.extendLeft.enabled = range.length < WDPhraseMargin &&
        WDNeighbor(self.chapterLayout.text, self.lookupSentence, range, YES).length > 0;
    self.extendRight.enabled = range.length < WDPhraseMargin &&
        WDNeighbor(self.chapterLayout.text, self.lookupSentence, range, NO).length > 0;
    [self updateRatingLabel:[self currentLookupRating]];
    [self updateLookupLayoutForWidth:CGRectGetWidth(self.view.bounds)];
    [self updateLookupCardHeight];
    self.lookupCard.hidden = NO;
    [self.lookupCard layoutIfNeeded];
    [self updateLookupShadowPath];
    [WDBenchLogger logEvent:@"lookup" startedAt:started];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.lookupWord);
}

- (void)switchDictionary:(UIButton *)sender {
    if (self.lookupCard.hidden || sender.tag < 0 || (NSUInteger)sender.tag >= self.lookupEntries.count ||
        self.lookupTabIndex == (NSUInteger)sender.tag) return;
    [self presentDefinitionAtIndex:(NSUInteger)sender.tag];
    [self updateRatingLabel:[self currentLookupRating]];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.lookupDefinition);
}

// Switching source only changes the definition, lemma and frequency. The
// selected word, original UTF-16 range, sentence and rating always stay put.
- (void)presentDefinitionAtIndex:(NSUInteger)index {
    [self presentDefinitionAtIndex:index preservingOffset:NO offset:CGPointZero];
}

- (void)presentDefinitionAtIndex:(NSUInteger)index preservingOffset:(BOOL)preserve offset:(CGPoint)offset {
    self.lookupTabIndex = index;
    [self.lookupTabs selectTabAtIndex:index];
    NSDictionary *entry = index < self.lookupEntries.count ? self.lookupEntries[index] : nil;
    NSString *key = self.lookupKey;
    NSString *word = self.lookupWordCount > 1 ? key :
        [self.chapterLayout.text substringWithRange:self.highlightedWord];
    NSString *lemma = [entry[@"lemma"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL showLemma = lemma.length && [lemma caseInsensitiveCompare:key] != NSOrderedSame;
    self.lookupWord.text = showLemma ? [NSString stringWithFormat:@"%@ → %@", word, lemma] : word;
    self.lookupWord.accessibilityLabel = showLemma ? [NSString stringWithFormat:@"%@，原形 %@", word, lemma] : word;
    BOOL useTable = self.lookupWordCount == 1 && key.length && [WDStorage hasFrequencyTable];
    NSNumber *rank = useTable ? [WDStorage frequencyRankForWord:key] : entry[@"freq_rank"];
    BOOL ranked = [rank isKindOfClass:[NSNumber class]] && rank.integerValue > 0;
    BOOL unrankedRare = useTable && !ranked && WDHasASCIILetter(key);
    self.lookupRank.hidden = !(ranked || unrankedRare);
    self.lookupRank.text = ranked ? [NSString stringWithFormat:@" 词频 #%@ ", rank] : (unrankedRare ? @" 词频 未收录 " : @"");
    self.lookupRank.accessibilityLabel = ranked ? [NSString stringWithFormat:@"词频排名 %@", rank] : (unrankedRare ? @"词频未收录，极低频词" : nil);
    NSString *text = self.lookupWordCount > 1 && !entry ?
        @"词典未收录此短语。可参考上方原句，直接标记。" : WDDefinition(entry);
    CGFloat defFontSize = (CGFloat)self.lookupFontSize;
    UIColor *ink = self.lookupDefinition.textColor ?: self.lookupWord.textColor;
    UIColor *accent = self.lookupCard.tintColor;
    self.lookupDefinition.font = [UIFont systemFontOfSize:defFontSize];
    NSArray *cacheKey = @[@(index), @(defFontSize), ink, accent];
    NSAttributedString *formatted = self.definitionCache[cacheKey];
    if (!formatted) {
        formatted = WDStyledDefinitionWithFontSize(text, [entry[@"detail_text"] length] > 0, defFontSize, ink, accent);
        if (formatted) self.definitionCache[cacheKey] = formatted;
    }
    NSString *brief = entry[@"brief_zh"];
    self.lookupDefinition.attributedText = formatted ?: WDStyledDefinitionWithFontSize(
        brief.length ? brief : @"暂无可显示的释义，可直接标记。", NO, defFontSize, ink, accent);
    self.lookupDefinition.accessibilityValue = self.lookupDefinition.text;
    if (preserve) {
        [self.lookupDefinition layoutIfNeeded];
        CGFloat maxOffset = MAX(0, self.lookupDefinition.contentSize.height - CGRectGetHeight(self.lookupDefinition.bounds));
        [self.lookupDefinition setContentOffset:CGPointMake(0, MIN(MAX(0, offset.y), maxOffset)) animated:NO];
    } else {
        [self.lookupDefinition setContentOffset:CGPointZero animated:NO];
    }
}

@end
