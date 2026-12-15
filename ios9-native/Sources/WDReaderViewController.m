#import "WDReaderViewController.h"
#import "WDStorage.h"
#import "WDTextLayout.h"
#import "WDBenchLogger.h"

static UIColor *WDRatingColor(NSString *rating) {
    NSInteger grade = rating.integerValue;
    switch (grade) {
        case 1: return [UIColor colorWithRed:0.60 green:0.16 blue:0.12 alpha:1];
        case 2: return [UIColor colorWithRed:0.56 green:0.29 blue:0.14 alpha:1];
        case 3: return [UIColor colorWithRed:0.24 green:0.26 blue:0.60 alpha:1];
        case 4: return [UIColor colorWithRed:0.06 green:0.34 blue:0.38 alpha:1];
        case 5: return [UIColor colorWithRed:0.12 green:0.35 blue:0.22 alpha:1];
        default: return nil;
    }
}

@interface WDReaderViewController () <UITextViewDelegate>
@property (nonatomic, strong) WDStorage *storage;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *chapters;
@property (nonatomic) NSUInteger currentChapter;
@property (nonatomic, strong, nullable) WDTextLayout *chapterLayout;
@property (nonatomic, strong) UITextView *reader;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UIView *lookupCard;
@property (nonatomic, strong) UILabel *lookupWord;
@property (nonatomic, strong) UILabel *lookupDefinition;
@property (nonatomic, strong) UILabel *lookupRating;
@property (nonatomic, strong) NSLayoutConstraint *lookupTop;
@property (nonatomic, strong) NSLayoutConstraint *lookupBottom;
@property (nonatomic, copy, nullable) NSString *lookupKey;
@property (nonatomic, strong, nullable) NSNumber *pendingRestore;
@property (nonatomic, strong, nullable) NSNumber *savedChapterID;
@property (nonatomic) NSUInteger savedOffset;
@property (nonatomic, strong) UIBarButtonItem *previousButton;
@property (nonatomic, strong) UIBarButtonItem *nextButton;
@property (nonatomic) NSRange highlightedWord;
@end

@implementation WDReaderViewController

- (instancetype)initWithStorage:(WDStorage *)storage {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _storage = storage;
    _highlightedWord = NSMakeRange(NSNotFound, 0);
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.97 green:0.96 blue:0.92 alpha:1];
    self.automaticallyAdjustsScrollViewInsets = NO;
    self.previousButton = [[UIBarButtonItem alloc] initWithTitle:@"上一章"
                                                          style:UIBarButtonItemStylePlain
                                                         target:self action:@selector(previousChapter)];
    self.nextButton = [[UIBarButtonItem alloc] initWithTitle:@"下一章"
                                                      style:UIBarButtonItemStylePlain
                                                     target:self action:@selector(nextChapter)];
    self.navigationItem.leftBarButtonItem = self.previousButton;
    self.navigationItem.rightBarButtonItem = self.nextButton;

    UITextView *reader = [[UITextView alloc] initWithFrame:CGRectZero];
    reader.translatesAutoresizingMaskIntoConstraints = NO;
    reader.editable = NO;
    reader.delegate = self;
    reader.selectable = NO;
    reader.backgroundColor = [UIColor clearColor];
    reader.textColor = [UIColor colorWithRed:0.15 green:0.19 blue:0.17 alpha:1];
    reader.font = [UIFont fontWithName:@"Georgia" size:19] ?: [UIFont systemFontOfSize:19];
    reader.textContainerInset = UIEdgeInsetsMake(22, 22, 24, 22);
    reader.accessibilityLabel = @"章节正文";
    reader.accessibilityIdentifier = @"wd.reader";
    [reader addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(didTapReader:)]];
    [self.view addSubview:reader];
    self.reader = reader;

    UILabel *status = [[UILabel alloc] initWithFrame:CGRectZero];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.numberOfLines = 0;
    status.textAlignment = NSTextAlignmentCenter;
    status.textColor = [UIColor darkGrayColor];
    status.hidden = YES;
    [self.view addSubview:status];
    self.status = status;

    [NSLayoutConstraint activateConstraints:@[
        [reader.topAnchor constraintEqualToAnchor:self.topLayoutGuide.bottomAnchor],
        [reader.bottomAnchor constraintEqualToAnchor:self.bottomLayoutGuide.topAnchor],
        [reader.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [reader.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [status.centerXAnchor constraintEqualToAnchor:reader.centerXAnchor],
        [status.centerYAnchor constraintEqualToAnchor:reader.centerYAnchor],
        [status.leadingAnchor constraintGreaterThanOrEqualToAnchor:reader.leadingAnchor constant:20],
        [status.trailingAnchor constraintLessThanOrEqualToAnchor:reader.trailingAnchor constant:-20]
    ]];

    [self buildLookupCard];
    self.chapters = [self.storage chapters];
    NSUInteger openIndex = 0;
    NSDictionary<NSString *, id> *progress = [self.storage readingProgress];
    NSNumber *savedID = progress[@"chapter_index"];
    NSNumber *savedOffset = progress[@"char_offset"];
    if ([savedID isKindOfClass:[NSNumber class]] && [savedOffset isKindOfClass:[NSNumber class]] &&
        [self.storage.bookID isEqual:progress[@"book_id"]]) {
        for (NSUInteger i = 0; i < self.chapters.count; ++i) {
            if ([self.chapters[i][@"chapter_index"] isEqual:savedID]) {
                openIndex = i;
                self.pendingRestore = savedOffset;
                self.savedChapterID = savedID;
                self.savedOffset = savedOffset.unsignedIntegerValue;
                break;
            }
        }
    }
    if (!self.storage.canSaveState) self.navigationItem.prompt = @"只读 · 学习记录不可写";
    [self showChapter:openIndex];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(willResignActive:)
                                                 name:UIApplicationWillResignActiveNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.pendingRestore || CGRectIsEmpty(self.reader.bounds)) return;
    NSUInteger anchor = self.pendingRestore.unsignedIntegerValue;
    self.pendingRestore = nil;
    [self.chapterLayout revealUTF16Index:anchor inTextView:self.reader];
}

- (void)buildLookupCard {
    UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor colorWithRed:0.99 green:0.99 blue:0.96 alpha:1];
    card.hidden = YES;
    card.accessibilityIdentifier = @"wd.lookup";

    UILabel *word = [[UILabel alloc] initWithFrame:CGRectZero];
    word.translatesAutoresizingMaskIntoConstraints = NO;
    word.font = [UIFont boldSystemFontOfSize:21];
    word.textColor = [UIColor colorWithRed:0.10 green:0.28 blue:0.24 alpha:1];
    word.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:word];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    [close addTarget:self action:@selector(hideLookup) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:close];

    UILabel *definition = [[UILabel alloc] initWithFrame:CGRectZero];
    definition.translatesAutoresizingMaskIntoConstraints = NO;
    definition.font = [UIFont systemFontOfSize:17];
    definition.numberOfLines = 4;
    definition.textColor = [UIColor darkGrayColor];
    [card addSubview:definition];

    UILabel *rating = [[UILabel alloc] initWithFrame:CGRectZero];
    rating.translatesAutoresizingMaskIntoConstraints = NO;
    rating.font = [UIFont systemFontOfSize:13];
    rating.textColor = [UIColor darkGrayColor];
    rating.accessibilityIdentifier = @"wd.rating.current";
    [card addSubview:rating];

    UIStackView *ratings = [[UIStackView alloc] initWithFrame:CGRectZero];
    ratings.translatesAutoresizingMaskIntoConstraints = NO;
    ratings.distribution = UIStackViewDistributionFillEqually;
    ratings.spacing = 8;
    for (NSInteger n = 1; n <= 5; ++n) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = n;
        button.enabled = self.storage.canSaveState;
        button.accessibilityLabel = [NSString stringWithFormat:@"熟悉度 %ld", (long)n];
        button.accessibilityIdentifier = [NSString stringWithFormat:@"wd.rating.%ld", (long)n];
        [button setTitle:[NSString stringWithFormat:@"%ld", (long)n] forState:UIControlStateNormal];
        [button addTarget:self action:@selector(rateWord:) forControlEvents:UIControlEventTouchUpInside];
        [ratings addArrangedSubview:button];
    }
    [card addSubview:ratings];
    [self.view addSubview:card];
    self.lookupCard = card;
    self.lookupWord = word;
    self.lookupDefinition = definition;
    self.lookupRating = rating;
    self.lookupTop = [card.topAnchor constraintEqualToAnchor:self.topLayoutGuide.bottomAnchor];
    self.lookupBottom = [card.bottomAnchor constraintEqualToAnchor:self.bottomLayoutGuide.topAnchor];
    self.lookupBottom.active = YES;

    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomLayoutGuide.topAnchor constant:0],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:self.topLayoutGuide.bottomAnchor],
        [word.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
        [word.trailingAnchor constraintLessThanOrEqualToAnchor:close.leadingAnchor constant:-8],
        [word.centerYAnchor constraintEqualToAnchor:close.centerYAnchor],
        [close.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-10],
        [close.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [close.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        [close.heightAnchor constraintEqualToConstant:44],
        [definition.topAnchor constraintEqualToAnchor:close.bottomAnchor constant:4],
        [definition.leadingAnchor constraintEqualToAnchor:word.leadingAnchor],
        [definition.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],
        [rating.topAnchor constraintEqualToAnchor:definition.bottomAnchor constant:7],
        [rating.leadingAnchor constraintEqualToAnchor:word.leadingAnchor],
        [rating.trailingAnchor constraintEqualToAnchor:definition.trailingAnchor],
        [ratings.topAnchor constraintEqualToAnchor:rating.bottomAnchor constant:2],
        [ratings.leadingAnchor constraintEqualToAnchor:word.leadingAnchor],
        [ratings.trailingAnchor constraintEqualToAnchor:definition.trailingAnchor],
        [ratings.heightAnchor constraintEqualToConstant:44],
        [ratings.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-8]
    ]];
}

- (void)showChapter:(NSUInteger)index {
    NSTimeInterval started = [WDBenchLogger now];
    [self hideLookup];
    self.currentChapter = index;
    self.previousButton.enabled = index > 0 && index < self.chapters.count;
    self.nextButton.enabled = index + 1 < self.chapters.count;
    self.status.hidden = YES;
    self.chapterLayout = nil;
    self.reader.text = @"";
    self.reader.contentOffset = CGPointZero;

    if (index >= self.chapters.count) {
        self.title = @"WordDrizzle";
        self.status.text = @"没有可以打开的示例章节。";
        self.status.hidden = NO;
        return;
    }

    NSDictionary<NSString *, id> *chapter = self.chapters[index];
    self.title = [NSString stringWithFormat:@"%lu/%lu · %@", (unsigned long)(index + 1),
                  (unsigned long)self.chapters.count, chapter[@"title"]];
    NSNumber *chapterID = chapter[@"chapter_index"];
    NSNumber *charCount = chapter[@"char_count"];
    NSArray<NSDictionary<NSString *, id> *> *paragraphs = [self.storage paragraphsForChapterID:chapterID.integerValue];
    self.chapterLayout = [[WDTextLayout alloc] initWithParagraphs:paragraphs
                                                 expectedLength:charCount.unsignedIntegerValue];
    if (self.chapterLayout.text.length == 0) {
        self.status.text = self.chapterLayout ? @"本章没有正文。" : @"无法读取本章，可以切换到其他章节。";
        self.status.hidden = NO;
        return;
    }
    self.reader.text = self.chapterLayout.text;
    [self colorChapterRatings];
    [WDBenchLogger logEvent:@"chapter" startedAt:started];
}

- (void)goToChapter:(NSUInteger)index {
    self.pendingRestore = nil;
    [self showChapter:index];
    if (self.chapterLayout.text.length) [self persistPosition:0];
}

- (void)previousChapter {
    if (self.currentChapter > 0) [self goToChapter:self.currentChapter - 1];
}

- (void)nextChapter {
    if (self.currentChapter + 1 < self.chapters.count) [self goToChapter:self.currentChapter + 1];
}

- (void)persistPosition:(NSUInteger)offset {
    if (!self.storage.canSaveState || self.currentChapter >= self.chapters.count ||
        offset >= self.chapterLayout.text.length) return;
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
    if (self.pendingRestore || !self.chapterLayout) return;
    NSUInteger offset = [self.chapterLayout firstVisibleUTF16IndexInTextView:self.reader];
    if (offset != NSNotFound) [self persistPosition:offset];
}

- (void)willResignActive:(NSNotification *)notification {
    (void)notification;
    [self persistVisiblePosition];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Returning to the shelf may interrupt scrolling before its final callback.
    if (self.isMovingFromParentViewController) [self persistVisiblePosition];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (scrollView == self.reader && !decelerate) [self persistVisiblePosition];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView == self.reader) [self persistVisiblePosition];
}

- (void)applyRating:(NSString *)rating toRange:(NSRange)range {
    UIColor *color = WDRatingColor(rating);
    if (color) {
        [self.reader.layoutManager addTemporaryAttribute:NSForegroundColorAttributeName
                                                  value:color forCharacterRange:range];
    }
}

- (void)colorChapterRatings {
    NSMutableDictionary<NSString *, id> *cache = [NSMutableDictionary dictionary];
    [self.chapterLayout enumerateWordsUsingBlock:^(NSString *key, NSRange range) {
        id item = cache[key];
        if (!item) {
            item = [self.storage ratingForWord:key] ?: [NSNull null];
            cache[key] = item;
        }
        if (item != [NSNull null]) [self applyRating:item toRange:range];
    }];
}

- (void)updateRatingLabel:(nullable NSString *)rating {
    self.lookupRating.text = !self.storage.canSaveState ? @"只读 · 不会写入学习记录"
        : rating.length ? [@"当前熟悉度：" stringByAppendingString:rating] : @"选择熟悉度（1–5）";
}

- (void)rateWord:(UIButton *)sender {
    NSString *key = self.lookupKey;
    NSRange range = self.highlightedWord;
    if (!key || !self.storage.canSaveState || self.currentChapter >= self.chapters.count ||
        range.location >= self.chapterLayout.text.length || sender.tag < 1 || sender.tag > 5) return;

    NSString *text = self.chapterLayout.text;
    NSRange para = [text paragraphRangeForRange:range];
    __block NSString *context = nil;
    [text enumerateSubstringsInRange:para options:NSStringEnumerationBySentences
                         usingBlock:^(NSString *sentence, NSRange sentenceRange, NSRange enclosing, BOOL *stop) {
        (void)enclosing;
        if (NSLocationInRange(range.location, sentenceRange)) {
            context = sentence;
            *stop = YES;
        }
    }];
    NSString *rating = [NSString stringWithFormat:@"%ld", (long)sender.tag];
    NSNumber *chapterID = self.chapters[self.currentChapter][@"chapter_index"];
    if (![self.storage saveRating:rating forWord:key contextSentence:context
                        chapterID:chapterID.integerValue charOffset:range.location]) {
        self.lookupRating.text = @"熟悉度未保存，原评级不变。";
        return;
    }
    [self.chapterLayout enumerateWordsUsingBlock:^(NSString *word, NSRange wordRange) {
        if ([word isEqualToString:key]) [self applyRating:rating toRange:wordRange];
    }];
    [self updateRatingLabel:rating];
}

- (void)clearWordHighlight {
    NSRange range = self.highlightedWord;
    NSUInteger count = self.reader.textStorage.length;
    if (range.location != NSNotFound && range.location < count && range.length <= count - range.location) {
        [self.reader.layoutManager removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:range];
    }
    self.highlightedWord = NSMakeRange(NSNotFound, 0);
}

- (void)hideLookup {
    [self clearWordHighlight];
    self.lookupKey = nil;
    self.lookupCard.hidden = YES;
}

- (void)didTapReader:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded || !self.chapterLayout) return;
    NSTimeInterval started = [WDBenchLogger now];
    CGPoint point = [gesture locationInView:self.reader];
    NSRange range = [self.chapterLayout wordRangeAtPoint:point inTextView:self.reader];
    NSString *key = [self.chapterLayout wordKeyForRange:range];
    if (!key) {
        [self hideLookup];
        return;
    }

    [self clearWordHighlight];
    UIColor *tint = [UIColor colorWithRed:0.96 green:0.87 blue:0.63 alpha:1];
    [self.reader.layoutManager addTemporaryAttribute:NSBackgroundColorAttributeName
                                              value:tint forCharacterRange:range];
    self.highlightedWord = range;
    self.lookupKey = key;

    NSArray<NSDictionary<NSString *, id> *> *definitions = [self.storage definitionsForWord:key];
    NSString *brief = definitions.firstObject[@"brief_zh"];
    self.lookupWord.text = [self.chapterLayout.text substringWithRange:range];
    self.lookupDefinition.text = brief.length ? brief : @"示例词表未收录这个词。";
    [self updateRatingLabel:[self.storage ratingForWord:key]];
    // Put the card at the opposite edge so it does not cover the picked word.
    BOOL preferTop = point.y - CGRectGetMinY(self.reader.bounds) > CGRectGetHeight(self.reader.bounds) / 2;
    self.lookupTop.active = NO;
    self.lookupBottom.active = !preferTop;
    self.lookupTop.active = preferTop;
    self.lookupCard.hidden = NO;
    [WDBenchLogger logEvent:@"lookup" startedAt:started];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.lookupWord);
}

@end
