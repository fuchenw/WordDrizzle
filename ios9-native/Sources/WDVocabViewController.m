#import "AppDelegate.h"
#import "WDVocabViewController.h"
#import "WDReaderViewController.h"
#import "WDDictionaryUI.h"
#import "WDStorage.h"
#import "WDOfflineSpeech.h"
#import "WDTextLayout.h"
#import "WDLearningStore.h"

static UIColor *WDVocabColor(unsigned rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

static NSArray<NSString *> *WDReviewFilters(void) {
    return @[@"全部", @"1", @"2", @"3", @"4", @"5", @"w", @"i"];
}

typedef NS_ENUM(NSInteger, WDVocabSortMode) {
    WDVocabSortDue = 0,
    WDVocabSortAlphabetical = 1,
    WDVocabSortLookup = 2
};

static NSString *WDSRSBadgeText(NSDictionary *row, NSTimeInterval now) {
    NSTimeInterval overdue = [WDStorage srsOverdueSecondsForVocabRow:row now:now];
    if (overdue < 0) return nil;
    if (overdue < 3600.0) return @"待复习";
    if (overdue < 86400.0) return [NSString stringWithFormat:@"已逾期 %ld 小时", (long)(overdue / 3600.0)];
    return [NSString stringWithFormat:@"已逾期 %ld 天", (long)(overdue / 86400.0)];
}

static NSString *WDReviewText(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

// Project shared MDX entries onto inert text only. Book-local JSON remains literal.
static NSString *WDReviewDefinition(NSDictionary *entry) {
    NSString *detail = entry[@"detail_text"];
    if (detail.length) {
        detail = WDStyledDefinition(detail, YES, [UIColor blackColor], [UIColor blackColor]).string;
        if (detail.length) return detail;
    }
    NSString *brief = entry[@"brief_zh"];
    NSString *json = entry[@"detail_json"];
    if (json.length) {
        id value = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
            options:NSJSONReadingAllowFragments error:NULL];
        if ([value isKindOfClass:[NSString class]]) detail = value;
        else if (([value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSDictionary class]]) && [value count]) {
            NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted error:NULL];
            if (data) detail = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        }
    }
    if (detail.length) return brief.length ? [NSString stringWithFormat:@"%@\n\n%@", brief, detail] : detail;
    return brief.length ? brief : @"词典未收录，可结合原句复习。";
}

// Explicit, optional sentence-first session. The existing list/quiz remains
// unchanged; this screen never calls the ordinary rating writer or lookup event.
@interface WDSentenceReviewController : UIViewController
- (instancetype)initWithRows:(NSArray<NSDictionary *> *)rows theme:(NSInteger)theme;
@end

@interface WDSentenceReviewController ()
@property(nonatomic,copy) NSArray<NSDictionary *> *rows;
@property(nonatomic) NSInteger theme;
@property(nonatomic) NSUInteger index;
@property(nonatomic) NSUInteger submitted;
@property(nonatomic) NSUInteger skipped;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) BOOL busy;
@property(nonatomic) BOOL promptReady;
@property(nonatomic) BOOL revealed;
@property(nonatomic) BOOL lockedBack;
@property(nonatomic) BOOL previousPopEnabled;
@property(nonatomic,copy) NSDictionary *card;
@property(nonatomic,strong) NSOperationQueue *worker;
@property(nonatomic,strong) UILabel *progress;
@property(nonatomic,strong) UILabel *sentence;
@property(nonatomic,strong) UILabel *source;
@property(nonatomic,strong) UILabel *target;
@property(nonatomic,strong) UILabel *definition;
@property(nonatomic,strong) UILabel *status;
@property(nonatomic,strong) UIButton *revealButton;
@property(nonatomic,strong) UIButton *skipButton;
@property(nonatomic,strong) UISegmentedControl *ratings;
@property(nonatomic,strong) WDOfflineSpeech *speech;
@property(nonatomic,strong) UIColor *accent;
@end

@implementation WDSentenceReviewController

- (instancetype)initWithRows:(NSArray<NSDictionary *> *)rows theme:(NSInteger)theme {
    self=[super initWithNibName:nil bundle:nil];if(!self)return nil;
    // Session uses a fixed snapshot of the current filter, deduplicated by
    // canonical learning ID (legacy aliases must not make duplicate cards).
    NSMutableArray *items=[NSMutableArray array];NSMutableSet *seen=[NSMutableSet set];
    for(NSDictionary *row in rows) {
        NSString *word=WDReviewText(row[@"word_key"]);NSDictionary *term=WDLearningTerm(word);
        NSString *key=term[@"id"];if(!key||[seen containsObject:key])continue;
        [seen addObject:key];[items addObject:row];
    }
    self.rows=items;self.theme=theme;return self;
}
- (UILabel *)labelWithSize:(CGFloat)size color:(UIColor *)color {
    UILabel *label=[UILabel new];label.numberOfLines=0;label.font=[UIFont systemFontOfSize:size];label.textColor=color;
    label.lineBreakMode=NSLineBreakByWordWrapping;return label;
}
- (UIButton *)buttonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];button.titleLabel.font=[UIFont boldSystemFontOfSize:18];
    button.tintColor=self.accent;[button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;return button;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"原句复习";self.automaticallyAdjustsScrollViewInsets=NO;
    self.view.accessibilityIdentifier=@"wd.review.sentence";
    BOOL night=self.theme==2;
    self.view.backgroundColor=night?WDVocabColor(0x111827):WDVocabColor(0xF7F7F7);
    UIColor *ink=night?WDVocabColor(0xF1F5F9):WDVocabColor(0x17241F);
    UIColor *secondary=night?WDVocabColor(0x94A3B8):[UIColor darkGrayColor];
    self.accent=night?WDVocabColor(0x93C5FD):WDVocabColor(0x165C4B);
    self.worker=[NSOperationQueue new];self.worker.maxConcurrentOperationCount=1;
    self.worker.qualityOfService=NSQualityOfServiceUserInitiated;
    self.progress=[self labelWithSize:15 color:secondary];self.progress.accessibilityIdentifier=@"wd.review.progress";
    self.sentence=[self labelWithSize:25 color:ink];self.sentence.font=[UIFont fontWithName:@"Georgia" size:25]?:[UIFont systemFontOfSize:25];
    self.sentence.accessibilityIdentifier=@"wd.review.prompt";
    self.source=[self labelWithSize:15 color:secondary];self.source.accessibilityIdentifier=@"wd.review.source";
    self.target=[self labelWithSize:20 color:self.accent];self.target.font=[UIFont boldSystemFontOfSize:20];self.target.accessibilityIdentifier=@"wd.review.target";
    self.definition=[self labelWithSize:19 color:ink];self.definition.accessibilityIdentifier=@"wd.review.definition";
    self.status=[self labelWithSize:15 color:secondary];self.status.accessibilityIdentifier=@"wd.review.status";
    self.revealButton=[self buttonWithTitle:@"揭晓释义" action:@selector(reveal)];
    self.revealButton.accessibilityIdentifier=@"wd.review.reveal";
    self.skipButton=[self buttonWithTitle:@"跳过 · 下一题" action:@selector(skip)];
    self.skipButton.accessibilityIdentifier=@"wd.review.skip";
    self.ratings=[[UISegmentedControl alloc] initWithItems:[WDReviewFilters() subarrayWithRange:NSMakeRange(1,7)]];
    self.ratings.tintColor=self.accent;self.ratings.selectedSegmentIndex=UISegmentedControlNoSegment;
    self.ratings.accessibilityIdentifier=@"wd.review.rate";self.ratings.accessibilityLabel=@"提交本次复习评级";
    [self.ratings addTarget:self action:@selector(submit:) forControlEvents:UIControlEventValueChanged];
    NSLayoutConstraint *rateHeight=[self.ratings.heightAnchor constraintEqualToConstant:44];rateHeight.priority=999;rateHeight.active=YES;
    self.speech=[WDOfflineSpeech controlsForWord:@"" sentence:@""];self.speech.tintColor=self.accent;
    UIStackView *actions=[[UIStackView alloc] initWithArrangedSubviews:@[self.revealButton,self.skipButton]];
    actions.distribution=UIStackViewDistributionFillEqually;actions.spacing=16;
    UIStackView *body=[[UIStackView alloc] initWithArrangedSubviews:@[self.progress,self.sentence,self.source,self.target,self.speech,actions,self.definition,self.ratings,self.status]];
    body.axis=UILayoutConstraintAxisVertical;body.spacing=16;body.translatesAutoresizingMaskIntoConstraints=NO;
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;scroll.alwaysBounceVertical=YES;
    [self.view addSubview:scroll];[scroll addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.topLayoutGuide.bottomAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.bottomLayoutGuide.topAnchor],
        [body.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:20],
        [body.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-20],
        [body.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:20],
        [body.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-20],
        [body.widthAnchor constraintEqualToAnchor:scroll.widthAnchor constant:-40]
    ]];
    [self loadPrompt];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];[WDOfflineSpeech stop];
}
- (void)dealloc {[_worker cancelAllOperations];}
- (NSDictionary *)currentRow {return self.index<self.rows.count?self.rows[self.index]:nil;}
- (NSDictionary *)selectSentence:(NSArray *)cards word:(NSString *)word {
    NSDictionary *fallback=nil;
    for(NSDictionary *card in cards) {
        NSString *text=WDReviewText(card[@"text"]);if(!text.length)continue;
        if(!fallback)fallback=card;
        if([text rangeOfString:word options:NSCaseInsensitiveSearch|NSLiteralSearch].location!=NSNotFound)return card;
    }
    // A lemmatized target may appear as an inflection; still show the actual stored sentence.
    return fallback;
}
- (void)updateControls {
    BOOL hasCard=[self currentRow]!=nil;
    self.revealButton.hidden=self.revealed||!hasCard;
    self.revealButton.enabled=!self.busy&&self.promptReady;
    self.skipButton.enabled=!self.busy&&hasCard;self.skipButton.hidden=!hasCard;
    self.ratings.hidden=!self.revealed||!hasCard;self.ratings.enabled=self.revealed&&!self.busy&&hasCard;
    self.ratings.accessibilityElementsHidden=self.ratings.hidden;
    self.definition.hidden=!self.revealed;self.definition.isAccessibilityElement=self.revealed;
}
- (void)renderPromptForWord:(NSString *)word card:(NSDictionary *)card {
    self.card=card;
    NSString *text=WDReviewText(card[@"text"]),*title=WDReviewText(card[@"source_title"]);
    self.sentence.attributedText=nil;self.sentence.text=text.length?text:word;
    self.source.hidden=!text.length;self.source.text=text.length?(title.length?[@"来源：" stringByAppendingString:title]:@"来源：未记录"):nil;
    self.target.hidden=!text.length;self.target.text=text.length?[@"目标词：" stringByAppendingString:word]:nil;
    if(text.length) {
        NSRange match=[text rangeOfString:word options:NSCaseInsensitiveSearch|NSLiteralSearch];
        if(match.location!=NSNotFound) {
            NSMutableAttributedString *highlight=[[NSMutableAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName:self.sentence.font,NSForegroundColorAttributeName:self.sentence.textColor}];
            [highlight addAttributes:@{NSForegroundColorAttributeName:self.accent,NSUnderlineStyleAttributeName:@(NSUnderlineStyleSingle)} range:match];
            self.sentence.attributedText=highlight;
        }
    }
    self.sentence.accessibilityLabel=text.length?text:[@"单词：" stringByAppendingString:word];
    [self.speech setWord:word sentence:text];[self.speech identifyVocabularyRow:(NSInteger)self.index];self.speech.hidden=NO;
}
- (void)loadPrompt {
    ++self.generation;[WDOfflineSpeech stop];self.card=nil;self.revealed=NO;self.promptReady=NO;
    self.definition.text=nil;self.ratings.selectedSegmentIndex=UISegmentedControlNoSegment;
    NSDictionary *row=[self currentRow];
    if(!row) {
        self.busy=NO;self.progress.text=[NSString stringWithFormat:@"已复习 %lu · 跳过 %lu",(unsigned long)self.submitted,(unsigned long)self.skipped];
        self.sentence.attributedText=nil;self.sentence.text=self.rows.count?@"本轮复习结束":@"当前筛选没有词条";
        self.sentence.accessibilityLabel=self.sentence.text;self.source.hidden=YES;self.target.hidden=YES;self.speech.hidden=YES;
        self.status.text=@"返回生词本即可查看最新到期状态。";[self updateControls];return;
    }
    self.busy=YES;
    self.progress.text=[NSString stringWithFormat:@"%lu / %lu · 已提交 %lu · 跳过 %lu",(unsigned long)self.index+1,(unsigned long)self.rows.count,(unsigned long)self.submitted,(unsigned long)self.skipped];
    self.sentence.attributedText=nil;self.sentence.text=@"正在读取原句…";self.sentence.accessibilityLabel=self.sentence.text;
    self.source.hidden=YES;self.target.hidden=YES;self.speech.hidden=YES;self.status.text=@"先回忆词义，再揭晓。";[self updateControls];
    NSString *word=WDReviewText(row[@"word_key"]);NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    [self.worker addOperationWithBlock:^{
        NSError *error=nil;NSArray *cards=[WDStorage learningSentencesForWord:word error:&error];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSentenceReviewController *screen=weakSelf;if(!screen||screen.generation!=generation)return;
            screen.busy=NO;
            if(!cards){screen.sentence.text=@"原句读取失败";screen.sentence.accessibilityLabel=screen.sentence.text;screen.status.text=error.localizedDescription?:@"可跳过本题，不会写入评级。";}
            else{[screen renderPromptForWord:word card:[screen selectSentence:cards word:word]];screen.promptReady=YES;}
            [screen updateControls];
        }];
    }];
}
- (void)reveal {
    if(self.busy||self.revealed||!self.promptReady||![self currentRow])return;
    self.busy=YES;[self updateControls];
    NSDictionary *row=[self currentRow];NSString *word=WDReviewText(row[@"word_key"]),*sentenceID=WDReviewText(self.card[@"id"]);
    NSString *book=WDReviewText(row[@"book_id"]);NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    [self.worker addOperationWithBlock:^{
        // Recheck the actual live sentence before revealing; tombstones or
        // changed corpus cannot bring a deleted prompt back from an old cache.
        NSError *error=nil;NSArray *cards=[WDStorage learningSentencesForWord:word error:&error];
        BOOL exists=!sentenceID.length;
        for(NSDictionary *card in cards)if([card[@"id"] isEqual:sentenceID]){exists=YES;break;}
        if(!cards||!exists) {
            [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                WDSentenceReviewController *screen=weakSelf;if(!screen||screen.generation!=generation)return;
                screen.busy=NO;screen.promptReady=cards!=nil;
                if(cards){[screen renderPromptForWord:word card:[screen selectSentence:cards word:word]];screen.status.text=@"原句已变更，请重新查看后揭晓。";}
                else screen.status.text=error.localizedDescription?:@"原句读取失败，可跳过。";
                [screen updateControls];
            }];return;
        }
        // Resolve dictionary by verified local book identity only, never source title.
        NSURL *url=book.length?[WDStorage existingBookURLForBookID:book]:nil;
        WDStorage *storage=url?[[WDStorage alloc] initWithBookURL:url error:NULL]:nil;
        if(!storage||![storage.bookID isEqual:book])storage=[[WDStorage alloc] initWithBookURL:nil error:NULL];
        NSString *definition=WDReviewDefinition([storage definitionsForWord:word].firstObject);
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSentenceReviewController *screen=weakSelf;if(!screen||screen.generation!=generation)return;
            screen.busy=NO;screen.revealed=YES;screen.definition.text=definition;screen.ratings.selectedSegmentIndex=UISegmentedControlNoSegment;
            screen.status.text=@"选择评级以提交本次复习，或直接跳过（不写入）。";[screen updateControls];
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification,screen.definition);
        }];
    }];
}
- (void)skip {
    if(self.busy||![self currentRow])return;
    ++self.skipped;++self.index;[self loadPrompt];
}
- (void)setSubmissionLocked:(BOOL)locked {
    if(locked&&!self.lockedBack) {
        self.lockedBack=YES;self.previousPopEnabled=self.navigationController.interactivePopGestureRecognizer.enabled;
        self.navigationItem.hidesBackButton=YES;self.navigationController.interactivePopGestureRecognizer.enabled=NO;
    } else if(!locked&&self.lockedBack) {
        self.lockedBack=NO;self.navigationItem.hidesBackButton=NO;
        self.navigationController.interactivePopGestureRecognizer.enabled=self.previousPopEnabled;
    }
}
- (void)submit:(UISegmentedControl *)sender {
    NSInteger index=sender.selectedSegmentIndex;sender.selectedSegmentIndex=UISegmentedControlNoSegment;
    if(self.busy||!self.revealed||![self currentRow]||index<0||index>=7)return;
    // Lock before enqueuing so double taps and reused controls submit at most
    // once. Same rating is allowed: an explicit review advances its history.
    self.busy=YES;[self setSubmissionLocked:YES];[self updateControls];self.status.text=@"正在保存本次复习…";
    NSString *word=WDReviewText([self currentRow][@"word_key"]),*rating=WDReviewFilters()[(NSUInteger)index+1];
    NSUInteger generation=self.generation;
    __weak typeof(self) weakSelf=self;
    [self.worker addOperationWithBlock:^{
        NSError *error=nil;BOOL saved=[WDStorage updateLearningReviewRating:rating forWord:word error:&error];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSentenceReviewController *screen=weakSelf;if(!screen||screen.generation!=generation)return;
            [screen setSubmissionLocked:NO];screen.busy=NO;
            if(!saved){screen.status.text=error.localizedDescription?:@"复习未保存，可重试或跳过。";[screen updateControls];return;}
            ++screen.submitted;++screen.index;[screen loadPrompt];
        }];
    }];
}
@end

// The local location is never inferred from source_title. The book metadata
// hash, chapter index, exact UTF-16 anchor and collected text must all agree.
static WDStorage *WDCorpusBook(NSDictionary *location, NSDictionary *card, NSString *word, NSURL *url) {
    NSString *bookID = WDReviewText(location[@"book_id"]);
    NSNumber *chapter = location[@"chapter_index"], *offset = location[@"char_offset"];
    if (bookID.length != 64 || ![chapter isKindOfClass:[NSNumber class]] ||
        ![offset isKindOfClass:[NSNumber class]] || chapter.longLongValue < 0 || offset.longLongValue < 0) return nil;
    WDStorage *book = [[WDStorage alloc] initWithBookURL:url error:NULL];
    if (![book.bookID isEqualToString:bookID]) return nil;
    NSArray *chapters = [book chapters];
    NSUInteger index = chapter.unsignedIntegerValue, anchor = offset.unsignedIntegerValue;
    if (index >= chapters.count) return nil;
    NSDictionary *info = chapters[index];
    NSUInteger length = [info[@"char_count"] unsignedIntegerValue];
    if (![info[@"chapter_index"] isEqual:@(index)] || anchor >= length) return nil;
    WDTextLayout *layout = [[WDTextLayout alloc] initWithParagraphs:[book paragraphsForChapterID:(NSInteger)index] expectedLength:length];
    NSString *text = layout.text;
    if (!text || anchor >= text.length || [text rangeOfComposedCharacterSequenceAtIndex:anchor].location != anchor) return nil;
    NSRange first = [layout wordRangeAtUTF16Index:anchor];
    if (first.location != anchor || !first.length) return nil;

    NSDictionary *term = WDLearningTerm(word);
    NSString *expected = term[@"text"];
    if (!expected.length) return nil;
    NSRange hit = first;
    if ([term[@"kind"] isEqual:@"phrase"]) {
        // Match the actual source span, using the reader's own phrase
        // normalization. Do not search the chapter for another occurrence.
        NSRange para = [text paragraphRangeForRange:first];
        NSUInteger end = MIN(NSMaxRange(para), anchor + MIN(MIN((NSUInteger)4096, expected.length * 4 + 32), text.length - anchor));
        BOOL found = NO;
        for (NSUInteger pos = NSMaxRange(first); pos <= end; ++pos) {
            if (pos < text.length && [text rangeOfComposedCharacterSequenceAtIndex:pos].location != pos) continue;
            NSString *key = [layout normalizedPhraseKeyForRange:NSMakeRange(anchor,pos-anchor)];
            if (![WDLearningTerm(key)[@"text"] isEqual:expected]) continue;
            if (pos < text.length) {
                NSRange following = [layout wordRangeAtUTF16Index:pos];
                if (following.location != NSNotFound && following.location < pos && NSMaxRange(following) > pos) continue;
            }
            hit = NSMakeRange(anchor,pos-anchor);
            found = YES;
            break;
        }
        if (!found) return nil;
    } else {
        NSString *surface = [layout wordKeyForRange:first];
        NSString *lemma = [book summaryForWord:surface][@"lemma"];
        if (![WDLearningTerm(surface)[@"text"] isEqual:expected] &&
            ![WDLearningTerm(lemma)[@"text"] isEqual:expected]) return nil;
    }
    // Replicate the collection path in WDReaderViewController; trim only that
    // source range and compare NFC, never search by title or by sentence text.
    NSRange para = [text paragraphRangeForRange:hit];
    __block NSRange sentence = para;
    [text enumerateSubstringsInRange:para options:NSStringEnumerationBySentences | NSStringEnumerationSubstringNotRequired
        usingBlock:^(NSString *substring, NSRange span, NSRange enclosing, BOOL *stop) {
            if (hit.location >= span.location && NSMaxRange(hit) <= NSMaxRange(span)) {
                sentence = span; *stop = YES;
            }
        }];
    NSString *actual = [[text substringWithRange:sentence] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![[actual precomposedStringWithCanonicalMapping] isEqualToString:WDReviewText(card[@"text"])]) return nil;
    return book;
}

@interface WDCorpusCell : UITableViewCell
@property (nonatomic, strong) UILabel *source;
@property (nonatomic, strong) UILabel *text;
@property (nonatomic, strong) WDOfflineSpeech *speech;
@property (nonatomic, strong) UIButton *favorite;
@property (nonatomic, strong) UIButton *remove;
@property (nonatomic, strong) UIButton *jump;
@property (copy) NSString *sentenceID;
@end
@implementation WDCorpusCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)ident {
    if (!(self = [super initWithStyle:style reuseIdentifier:ident])) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _source = [UILabel new]; _source.numberOfLines = 0; _source.font = [UIFont boldSystemFontOfSize:15];
    _text = [UILabel new]; _text.numberOfLines = 0;
    _text.font = [UIFont fontWithName:@"Georgia" size:20] ?: [UIFont systemFontOfSize:20];
    _speech = [WDOfflineSpeech controlsForWord:@"" sentence:@""];
    _favorite = [UIButton buttonWithType:UIButtonTypeSystem];
    _remove = [UIButton buttonWithType:UIButtonTypeSystem];
    _jump = [UIButton buttonWithType:UIButtonTypeSystem];
    [_remove setTitle:@"删除原句" forState:UIControlStateNormal];
    [_jump setTitle:@"返回原文" forState:UIControlStateNormal];
    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[_favorite,_remove,_jump]];
    actions.distribution = UIStackViewDistributionFillEqually;
    for (UIButton *button in @[_favorite,_remove,_jump]) {
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        NSLayoutConstraint *height = [button.heightAnchor constraintEqualToConstant:44];
        height.priority = 999; height.active = YES;
    }
    UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[_source,_text,_speech,actions]];
    lines.axis = UILayoutConstraintAxisVertical; lines.spacing = 8; lines.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:lines];
    [NSLayoutConstraint activateConstraints:@[
        [lines.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],
        [lines.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12],
        [lines.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [lines.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16]]];
    return self;
}
@end

@interface WDCorpusViewController : UITableViewController
- (instancetype)initWithWord:(NSString *)word theme:(NSInteger)theme;
@property (copy) NSString *word;
@property NSInteger theme;
@property (copy) NSArray *cards;
@property (nonatomic, strong) NSOperationQueue *worker;
@property (nonatomic, strong) NSMutableDictionary *verified;
@property (nonatomic, strong) NSMutableSet *pending;
@property (copy) NSDictionary *catalog;
@property NSUInteger generation;
@property BOOL busy;
@end

@implementation WDCorpusViewController
- (instancetype)initWithWord:(NSString *)word theme:(NSInteger)theme {
    if (!(self = [super initWithStyle:UITableViewStylePlain])) return nil;
    _word = [word copy]; _theme = theme;
    _worker = [NSOperationQueue new]; _worker.maxConcurrentOperationCount = 1;
    _verified = [NSMutableDictionary dictionary]; _pending = [NSMutableSet set]; _cards = @[];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [@"个人语料 · " stringByAppendingString:self.word];
    [self.tableView registerClass:[WDCorpusCell class] forCellReuseIdentifier:@"corpus"];
    self.tableView.rowHeight = UITableViewAutomaticDimension; self.tableView.estimatedRowHeight = 150;
    self.tableView.tableFooterView = [UIView new];
    if (self.theme == 2) { self.tableView.backgroundColor = WDVocabColor(0x111827); self.tableView.separatorColor = WDVocabColor(0x334155); }
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; if (!self.busy) [self loadCards]; }
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [WDOfflineSpeech stop]; }
- (void)dealloc { [_worker cancelAllOperations]; }
- (void)notice:(NSString *)message {
    if (self.presentedViewController || self.navigationController.topViewController != self) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"个人语料" message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)emptyLabel:(NSString *)message {
    UILabel *label = [UILabel new]; label.text = message; label.numberOfLines = 0; label.textAlignment = NSTextAlignmentCenter;
    label.textColor = self.theme == 2 ? WDVocabColor(0x94A3B8) : [UIColor darkGrayColor];
    self.tableView.backgroundView = message ? label : nil;
}
- (void)loadCards {
    self.busy = YES; ++self.generation; [self.worker cancelAllOperations];
    [self.verified removeAllObjects]; [self.pending removeAllObjects]; [self.tableView reloadData];
    NSUInteger generation = self.generation;
    NSString *word = self.word;
    __weak WDCorpusViewController *weakSelf = self;
    [self.worker addOperationWithBlock:^{
        NSArray *cards = [WDStorage learningSentencesForWord:word error:NULL];
        NSMutableDictionary *books = [NSMutableDictionary dictionary];
        for (NSDictionary *book in [WDStorage bookCatalogWithError:NULL]) if (book[@"bookID"]) books[book[@"bookID"]] = book;
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDCorpusViewController *self = weakSelf;
            if (!self || self.generation != generation) return;
            self.busy = NO;
            self.cards = cards ?: @[]; self.catalog = books;
            [self emptyLabel:cards ? (cards.count ? nil : @"暂无原句。阅读时评级即可收录，不要求保留原书。") : @"无法读取原句，请返回后重试。"];
            [self.tableView reloadData];
        }];
    }];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.cards.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    WDCorpusCell *cell = [tableView dequeueReusableCellWithIdentifier:@"corpus" forIndexPath:path];
    NSDictionary *card = self.cards[path.row];
    NSString *identifier = card[@"id"];
    cell.sentenceID = identifier; cell.accessibilityIdentifier = [@"wd.corpus.card." stringByAppendingString:identifier];
    NSString *title = WDReviewText(card[@"source_title"]);
    cell.source.text = title.length ? [@"来源：" stringByAppendingString:title] : @"来源：未记录";
    cell.text.text = WDReviewText(card[@"text"]);
    [cell.speech setWord:self.word sentence:cell.text.text];
    [cell.speech identifyVocabularyRow:path.row];
    BOOL night = self.theme == 2;
    UIColor *accent = night ? WDVocabColor(0x93C5FD) : WDVocabColor(0x14534A);
    cell.backgroundColor = night ? WDVocabColor(0x1F2937) : [UIColor whiteColor];
    cell.source.textColor = accent; cell.text.textColor = night ? WDVocabColor(0xF1F5F9) : [UIColor blackColor];
    cell.speech.tintColor = accent;
    [cell.favorite setTitle:[card[@"favorite"] boolValue] ? @"★ 已收藏" : @"☆ 收藏" forState:UIControlStateNormal];
    cell.favorite.tintColor = accent; cell.remove.tintColor = night ? WDVocabColor(0xFCA5A5) : WDVocabColor(0xA12626);
    cell.jump.tintColor = accent;
    for (UIButton *button in @[cell.favorite,cell.remove,cell.jump]) {
        [button removeTarget:self action:NULL forControlEvents:UIControlEventTouchUpInside];
        button.enabled = !self.busy;
    }
    cell.favorite.accessibilityIdentifier = [@"wd.corpus.favorite." stringByAppendingString:identifier];
    cell.remove.accessibilityIdentifier = [@"wd.corpus.delete." stringByAppendingString:identifier];
    cell.jump.accessibilityIdentifier = [@"wd.corpus.jump." stringByAppendingString:identifier];
    [cell.favorite addTarget:self action:@selector(favorite:) forControlEvents:UIControlEventTouchUpInside];
    [cell.remove addTarget:self action:@selector(remove:) forControlEvents:UIControlEventTouchUpInside];
    [cell.jump addTarget:self action:@selector(jump:) forControlEvents:UIControlEventTouchUpInside];
    // Unverified, missing or stale anchors expose no navigation button.
    cell.jump.hidden = self.busy || ![self.verified[identifier] isKindOfClass:[NSDictionary class]];
    if (!self.busy && !self.verified[identifier] && ![self.pending containsObject:identifier]) [self verifyCard:card];
    return cell;
}
- (NSDictionary *)cardForControl:(UIControl *)sender {
    UIView *view = sender;
    while (view && ![view isKindOfClass:[WDCorpusCell class]]) view = view.superview;
    WDCorpusCell *cell = (WDCorpusCell *)view;
    NSIndexPath *path = cell ? [self.tableView indexPathForCell:cell] : nil;
    if (!path || path.row >= self.cards.count) return nil;
    NSDictionary *card = self.cards[path.row];
    return [card[@"id"] isEqual:cell.sentenceID] ? card : nil;
}
- (void)verifyCard:(NSDictionary *)card {
    NSString *identifier = card[@"id"], *word = self.word;
    [self.pending addObject:identifier];
    NSUInteger generation = self.generation; NSDictionary *catalog = self.catalog;
    __weak WDCorpusViewController *weakSelf = self;
    [self.worker addOperationWithBlock:^{
        NSDictionary *verified = nil;
        for (NSDictionary *location in card[@"local_locations"]) {
            NSDictionary *book = catalog[location[@"book_id"]];
            if (!book) continue;
            NSURL *url = book[@"bookURL"];
            @autoreleasepool {
                if (WDCorpusBook(location,card,word,url)) {
                    verified = @{@"location":location,@"url":url ?: NSNull.null}; break;
                }
            }
        }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDCorpusViewController *self = weakSelf;
            if (!self || self.generation != generation) return;
            [self.pending removeObject:identifier];
            self.verified[identifier] = verified ?: NSNull.null;
            for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
                WDCorpusCell *cell = (WDCorpusCell *)[self.tableView cellForRowAtIndexPath:path];
                if ([cell.sentenceID isEqual:identifier]) {
                    cell.jump.hidden = self.busy || verified == nil;
                    // Revealing a stacked control changes the automatic height.
                    [self.tableView beginUpdates]; [self.tableView endUpdates];
                    break;
                }
            }
        }];
    }];
}
- (void)editCard:(NSDictionary *)card deleting:(BOOL)deleting {
    if (self.busy || !card) return;
    self.busy = YES; [WDOfflineSpeech stop]; [self.tableView reloadData];
    NSString *identifier = card[@"id"];
    BOOL favorite = ![card[@"favorite"] boolValue];
    __weak WDCorpusViewController *weakSelf = self;
    [self.worker addOperationWithBlock:^{
        BOOL saved = deleting ? [WDStorage deleteLearningSentenceID:identifier error:NULL] :
            [WDStorage setLearningSentenceID:identifier favorite:favorite error:NULL];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDCorpusViewController *self = weakSelf;
            if (!self) return;
            [self loadCards]; if (!saved) [self notice:deleting ? @"未能删除，请重试。" : @"收藏未保存，请重试。"];
        }];
    }];
}
- (void)favorite:(UIButton *)sender { [self editCard:[self cardForControl:sender] deleting:NO]; }
- (void)remove:(UIButton *)sender {
    NSDictionary *card = [self cardForControl:sender];
    if (self.busy || !card || self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除此原句？" message:@"此操作同步后也会删除这条例句；不影响词条和评级。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak WDCorpusViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){ [weakSelf editCard:card deleting:YES]; }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)jump:(UIButton *)sender {
    NSDictionary *card = [self cardForControl:sender];
    if (self.busy || !card || self.navigationController.topViewController != self) return;
    NSDictionary *check = self.verified[card[@"id"]];
    if (![check isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *location = check[@"location"];
    NSURL *url = check[@"url"] == NSNull.null ? nil : check[@"url"];
    // Re-open and validate at the explicit tap, in case the old file was
    // replaced/deleted while the card was visible. No cached book is reused.
    WDStorage *book = WDCorpusBook(location,card,self.word,url);
    WDReaderViewController *reader = book ? [[WDReaderViewController alloc] initWithStorage:book bookID:location[@"book_id"]
        chapterIndex:[location[@"chapter_index"] unsignedIntegerValue] charOffset:[location[@"char_offset"] unsignedIntegerValue]] : nil;
    if (!reader) {
        self.verified[card[@"id"]] = NSNull.null;
        [self.tableView reloadData]; [self notice:@"本机原书或位置已变更，仍可收藏、朗读和复习。"]; return;
    }
    [self.navigationController pushViewController:reader animated:YES];
}
@end

@interface WDReviewCell : UITableViewCell
@property (nonatomic, strong) UILabel *word;
@property (nonatomic, strong) UILabel *book;
@property (nonatomic, strong) UILabel *meaning;
@property (nonatomic, strong) UILabel *sentence;
@property (nonatomic, strong) WDOfflineSpeech *speech;
@property (nonatomic, strong) UIButton *grade;
@property (nonatomic, strong) UIStackView *answer;
@property (nonatomic, strong) UITextView *definition;
@property (nonatomic, strong) UISegmentedControl *ratings;
@property (nonatomic, strong) UIButton *jump;
@end

@implementation WDReviewCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    _word = [[UILabel alloc] init];
    _word.font = [UIFont boldSystemFontOfSize:21];
    _word.numberOfLines = 0;
    _word.textColor = [UIColor colorWithRed:0.09 green:0.27 blue:0.23 alpha:1];
    _book = [[UILabel alloc] init];
    _book.font = [UIFont systemFontOfSize:14];
    _book.textColor = [UIColor darkGrayColor];
    _meaning = [[UILabel alloc] init];
    _meaning.font = [UIFont systemFontOfSize:16];
    _meaning.textColor = [UIColor darkGrayColor];
    _meaning.numberOfLines = 2;
    _sentence = [[UILabel alloc] init];
    _sentence.font = [UIFont fontWithName:@"Georgia" size:18] ?: [UIFont systemFontOfSize:18];
    _sentence.numberOfLines = 0;
    _speech = [WDOfflineSpeech controlsForWord:@"" sentence:@""];
    _speech.tintColor = _word.textColor;
    _grade = [UIButton buttonWithType:UIButtonTypeSystem];
    _grade.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    _grade.tintColor = _word.textColor;
    _grade.backgroundColor = [UIColor colorWithRed:0.88 green:0.95 blue:0.92 alpha:1];
    UIStackView *heading = [[UIStackView alloc] initWithArrangedSubviews:@[_word, _grade]];
    heading.alignment = UIStackViewAlignmentCenter;
    heading.spacing = 12;
    // A detailed article may be much taller than one screen. Keep grading
    // controls reachable and let TextKit scroll the complete definition.
    _definition = [[UITextView alloc] init];
    _definition.font = [UIFont systemFontOfSize:17];
    _definition.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];
    _definition.editable = NO;
    _definition.accessibilityLabel = @"完整词典释义";
    _ratings = [[UISegmentedControl alloc] initWithItems:[WDReviewFilters() subarrayWithRange:NSMakeRange(1, 7)]];
    _ratings.tintColor = _word.textColor;
    _jump = [UIButton buttonWithType:UIButtonTypeSystem];
    [_jump setTitle:@"查看个人语料" forState:UIControlStateNormal];
    _answer = [[UIStackView alloc] initWithArrangedSubviews:@[_definition, _ratings, _jump]];
    _answer.axis = UILayoutConstraintAxisVertical;
    _answer.spacing = 0;
    UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[heading, _book, _meaning, _sentence, _speech, _answer]];
    lines.axis = UILayoutConstraintAxisVertical;
    lines.spacing = 6;
    lines.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *body = self.contentView;
    [body addSubview:lines];
    // UIStackView adds a required zero-size constraint to a hidden view.
    for (NSLayoutConstraint *size in @[
        [_grade.widthAnchor constraintEqualToConstant:78],
        [_grade.heightAnchor constraintEqualToConstant:44],
        [_definition.heightAnchor constraintEqualToConstant:156],
        [_ratings.heightAnchor constraintEqualToConstant:44],
        [_jump.heightAnchor constraintEqualToConstant:44]
    ]) {
        size.priority = 999;
        size.active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[
        [lines.leadingAnchor constraintEqualToAnchor:body.leadingAnchor constant:16],
        [lines.topAnchor constraintEqualToAnchor:body.topAnchor constant:14],
        [lines.bottomAnchor constraintEqualToAnchor:body.bottomAnchor constant:-14],
        [lines.trailingAnchor constraintEqualToAnchor:body.trailingAnchor constant:-16]
    ]];
    return self;
}

- (void)applyTheme:(NSInteger)theme {
    BOOL night = (theme == 2);
    UIColor *bg = night ? WDVocabColor(0x1F2937) : [UIColor whiteColor];
    UIColor *accent = night ? WDVocabColor(0x93C5FD) : [UIColor colorWithRed:0.09 green:0.27 blue:0.23 alpha:1];
    self.backgroundColor = bg;
    self.contentView.backgroundColor = bg;
    self.word.textColor = accent;
    self.book.textColor = night ? WDVocabColor(0x94A3B8) : [UIColor darkGrayColor];
    self.meaning.textColor = night ? WDVocabColor(0xCBD5E1) : [UIColor darkGrayColor];
    self.sentence.textColor = night ? WDVocabColor(0xF1F5F9) : [UIColor blackColor];
    self.speech.tintColor = accent;
    self.grade.tintColor = night ? WDVocabColor(0x99F6E4) : accent;
    self.grade.backgroundColor = night ? WDVocabColor(0x134E4A) : [UIColor colorWithRed:0.88 green:0.95 blue:0.92 alpha:1];
    self.definition.backgroundColor = night ? WDVocabColor(0x0F172A) : [UIColor colorWithWhite:0.96 alpha:1];
    self.definition.textColor = night ? WDVocabColor(0xE5E7EB) : [UIColor blackColor];
    self.definition.tintColor = night ? accent : nil;
    self.ratings.tintColor = accent;
    self.jump.tintColor = night ? accent : nil;
    if (night) {
        if (!self.selectedBackgroundView || self.selectedBackgroundView.tag != 2002) {
            UIView *selectedBg = [[UIView alloc] init];
            selectedBg.tag = 2002;
            selectedBg.backgroundColor = WDVocabColor(0x334155);
            self.selectedBackgroundView = selectedBg;
        }
    } else if (self.selectedBackgroundView && self.selectedBackgroundView.tag == 2002) {
        self.selectedBackgroundView = nil;
    }
}
@end

static NSString *WDVocabBriefCacheKey(NSString *bookID, NSString *wordKey) {
    NSString *book = [bookID isKindOfClass:[NSString class]] ? bookID : @"";
    NSString *word = [wordKey isKindOfClass:[NSString class]] ? wordKey : @"";
    return [NSString stringWithFormat:@"%lu:%@:%@", (unsigned long)book.length, book, word];
}

// Background-only brief lookup helper. Keeps all SQLite handles strictly inside
// the caller's worker thread and releases them before returning.
static NSDictionary<NSString *, NSString *> *WDVocabPrefetchBriefs(NSArray<NSDictionary *> *items,
                                                                   NSDictionary<NSString *, NSDictionary *> *catalog,
                                                                   BOOL (^cancelled)(void)) {
    if (!items.count) return @{};
    NSMutableDictionary<NSString *, NSString *> *results = [NSMutableDictionary dictionaryWithCapacity:items.count];
    NSMutableDictionary<NSString *, WDStorage *> *localDicts = [NSMutableDictionary dictionaryWithCapacity:3];
    NSMutableSet<NSString *> *unavailableBooks = [NSMutableSet set];
    for (NSDictionary *item in items) {
        if (cancelled && cancelled()) break;
        NSString *cacheKey = item[@"cacheKey"];
        NSString *wordKey = item[@"word_key"];
        NSString *bookID = item[@"book_id"];
        if (!cacheKey.length || !wordKey.length) continue;
        NSString *dictKey = (catalog[bookID] && ![unavailableBooks containsObject:bookID]) ? bookID : @"sample";
        WDStorage *source = localDicts[dictKey];
        if (!source) {
            if (localDicts.count >= 3) [localDicts removeAllObjects];
            source = [[WDStorage alloc] initWithBookURL:catalog[dictKey][@"bookURL"] error:NULL];
            if (![dictKey isEqualToString:@"sample"] && ![source.bookID isEqualToString:dictKey]) {
                [unavailableBooks addObject:dictKey];
                dictKey = @"sample";
                source = localDicts[@"sample"];
                if (!source) {
                    if (localDicts.count >= 3) [localDicts removeAllObjects];
                    source = [[WDStorage alloc] initWithBookURL:nil error:NULL];
                    if (source) localDicts[@"sample"] = source;
                }
            } else if (source) {
                localDicts[dictKey] = source;
            }
        }
        NSString *brief = [source summaryForWord:wordKey][@"brief_zh"];
        results[cacheKey] = brief.length ? brief : @"";
    }
    return [results copy];
}

static NSArray<NSDictionary *> *WDVocabBriefItemsFromRows(NSArray<NSDictionary *> *rows, NSUInteger limit) {
    NSUInteger count = MIN(rows.count, limit);
    if (!count) return @[];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; ++i) {
        NSDictionary *row = rows[i];
        NSString *wordKey = WDReviewText(row[@"word_key"]);
        if (!wordKey.length) continue;
        NSString *bookID = WDReviewText(row[@"book_id"]);
        [items addObject:@{
            @"cacheKey": WDVocabBriefCacheKey(bookID, wordKey),
            @"word_key": wordKey,
            @"book_id": bookID
        }];
    }
    return [items copy];
}

@interface WDStorage (WDCorpusTermIndex)
+ (nullable NSArray *)learningCorpusTermsWithError:(NSError **)error;
+ (nullable NSArray<NSString *> *)learningCorpusMatchingTermIDsForQuery:(NSString *)query error:(NSError **)error;
@end

static NSArray *WDCorpusTermIndex(void) {
    if ([WDStorage respondsToSelector:@selector(learningCorpusTermsWithError:)])
        return [WDStorage learningCorpusTermsWithError:NULL];
    NSDictionary *snapshot = [WDStorage learningSnapshotWithError:NULL];
    if (!snapshot) return nil;
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    for (NSDictionary *sentence in snapshot[@"sentences"]) {
        NSString *term = sentence[@"term_id"];
        counts[term] = @([counts[term] unsignedIntegerValue] + 1);
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *term in snapshot[@"terms"]) {
        NSMutableDictionary *row = [term mutableCopy];
        row[@"sentence_count"] = counts[term[@"id"]] ?: @0;
        [rows addObject:row];
    }
    return rows;
}

static NSSet *WDCorpusSearch(NSString *query) {
    if (!query.length) return [NSSet set];
    if ([WDStorage respondsToSelector:@selector(learningCorpusMatchingTermIDsForQuery:error:)])
        return [NSSet setWithArray:[WDStorage learningCorpusMatchingTermIDsForQuery:query error:NULL] ?: @[]];
    NSDictionary *snapshot = [WDStorage learningSnapshotWithError:NULL];
    NSMutableSet *matches = [NSMutableSet set];
    for (NSDictionary *sentence in snapshot[@"sentences"]) {
        if ([WDReviewText(sentence[@"text"]) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [WDReviewText(sentence[@"source_title"]) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)
            [matches addObject:sentence[@"term_id"]];
    }
    return matches;
}
static NSArray *WDCorpusVocabularyRows(NSArray *legacy) {
    if (!legacy) return nil;
    NSArray *index = WDCorpusTermIndex();
    NSMutableDictionary *terms = [NSMutableDictionary dictionary];
    for (NSDictionary *term in index) terms[term[@"id"]] = term;
    NSMutableSet *present = [NSMutableSet set];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *entry in legacy) {
        NSMutableDictionary *row = [entry mutableCopy];
        // The v2 context is a migration source, not an active V3 card. Showing
        // it would resurrect a deleted sentence in the vocabulary preview.
        [row removeObjectForKey:@"context_sentence"];
        [row removeObjectForKey:@"book_title"];
        NSString *identifier = WDLearningTerm(row[@"word_key"])[@"id"];
        if (identifier) { [present addObject:identifier]; row[@"corpus_term_id"] = identifier; }
        row[@"sentence_count"] = (identifier ? terms[identifier][@"sentence_count"] : nil) ?: @0;
        [rows addObject:row];
    }
    for (NSDictionary *term in index) {
        // Learning-only terms can exist before a rating. Do not invent a grade
        // (or write anything back to storage); still make their cards reachable.
        if ([present containsObject:term[@"id"]] || ![term[@"sentence_count"] unsignedIntegerValue]) continue;
        [rows addObject:@{@"word_key":term[@"text"],@"rating":@"",@"lookup_count":@0,@"sentence_count":term[@"sentence_count"],@"corpus_term_id":term[@"id"]}];
    }
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [WDReviewText(a[@"word_key"]) compare:WDReviewText(b[@"word_key"]) options:NSCaseInsensitiveSearch];
    }];
    return rows;
}

@interface WDVocabViewController () <UISearchBarDelegate>
@property (nonatomic, strong) UISearchBar *search;
@property (nonatomic, strong) UISwitch *quiz;
@property (nonatomic, strong) UISwitch *showBrief;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, strong) UILabel *quizLabel;
@property (nonatomic, strong) UILabel *briefLabel;
@property (nonatomic) NSInteger theme;
@property (nonatomic) BOOL night;
@property (nonatomic) NSUInteger expandGeneration;
@property (nonatomic, strong) NSCache<NSString *, NSString *> *answers;
@property (nonatomic, copy) NSString *expandedKey;
@property (nonatomic, copy) NSString *definition;
@property (nonatomic, strong) NSOperationQueue *searchQueue;
@property (nonatomic, strong) NSOperationQueue *briefQueue;
@property (nonatomic) NSUInteger revision;
@property (nonatomic) NSUInteger briefGeneration;
@property (nonatomic, strong) NSOperationQueue *queue;
@property (nonatomic, strong) UISegmentedControl *filter;
@property (nonatomic, strong) UISegmentedControl *sortOrder;
@property (nonatomic, copy) NSArray<NSDictionary *> *allRows;
@property (nonatomic, copy) NSArray<NSDictionary *> *visibleRows;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *catalog;
@property (nonatomic, strong) NSCache<NSString *, WDStorage *> *dictionaries;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *briefCache;
@property (nonatomic, strong) NSMutableSet<NSString *> *pendingBriefKeys;
@property (nonatomic, strong) NSMutableDictionary *corpusPreviews;
@property (nonatomic, strong) NSMutableSet *pendingCorpusKeys;
@property (nonatomic, copy) NSString *note;
@property (nonatomic) BOOL busy;
@property (nonatomic) CGFloat lastHeaderWidth;
@property (nonatomic) NSUInteger dueCount;
@property (nonatomic) NSTimeInterval srsNow;
@end

@implementation WDVocabViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"生词本";
    self.tableView.accessibilityIdentifier = @"wd.vocab";
    self.tableView.accessibilityLabel = @"生词本";
    self.sortOrder = [[UISegmentedControl alloc] initWithItems:@[@"待复习", @"按词序", @"顽固词"]];
    self.sortOrder.apportionsSegmentWidthsByContent = YES;
    self.sortOrder.selectedSegmentIndex = WDVocabSortAlphabetical;
    self.sortOrder.accessibilityLabel = @"生词排序";
    self.sortOrder.accessibilityIdentifier = @"wd.vocab.sort";
    [self.sortOrder addTarget:self action:@selector(applyFilter) forControlEvents:UIControlEventValueChanged];
    [self.sortOrder sizeToFit];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:self.sortOrder];
    self.tableView.estimatedRowHeight = 174;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    [self.tableView registerClass:[WDReviewCell class] forCellReuseIdentifier:@"review"];
    self.filter = [[UISegmentedControl alloc] initWithItems:WDReviewFilters()];
    self.filter.selectedSegmentIndex = 0;
    self.filter.accessibilityLabel = @"按评级筛选";
    self.filter.accessibilityIdentifier = @"wd.vocab.filter";
    [self.filter addTarget:self action:@selector(applyFilter) forControlEvents:UIControlEventValueChanged];
    self.searchQueue = [[NSOperationQueue alloc] init];
    self.searchQueue.maxConcurrentOperationCount = 1;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.search = [[UISearchBar alloc] init];
    self.search.delegate = self;
    self.search.searchBarStyle = UISearchBarStyleMinimal;
    self.search.placeholder = @"搜索单词、短语或原句";
    self.search.accessibilityLabel = self.search.placeholder;
    self.search.accessibilityIdentifier = @"wd.vocab.search";
    self.search.autocorrectionType = UITextAutocorrectionTypeNo;
    self.search.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.quiz = [[UISwitch alloc] init];
    self.quiz.accessibilityIdentifier = @"wd.vocab.quiz";
    self.quiz.accessibilityLabel = @"自测模式";
    [self.quiz addTarget:self action:@selector(changeMode) forControlEvents:UIControlEventValueChanged];
    self.showBrief = [[UISwitch alloc] init];
    self.showBrief.accessibilityIdentifier = @"wd.vocab.showBrief";
    self.showBrief.accessibilityLabel = @"自测时显示简释";
    self.showBrief.enabled = NO;
    [self.showBrief addTarget:self action:@selector(changeMode) forControlEvents:UIControlEventValueChanged];
    UILabel *test = [[UILabel alloc] init], *brief = [[UILabel alloc] init];
    test.text = @"自测模式";
    brief.text = @"显示简释";
    for (UILabel *label in @[test, brief]) {
        label.font = [UIFont systemFontOfSize:15];
        [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    self.quizLabel = test;
    self.briefLabel = brief;
    UIStackView *controls = [[UIStackView alloc] initWithArrangedSubviews:@[self.search, test, self.quiz, brief, self.showBrief]];
    controls.alignment = UIStackViewAlignmentCenter;
    controls.spacing = 10;
    self.hint = [[UILabel alloc] init];
    self.hint.font = [UIFont systemFontOfSize:14];
    self.hint.textColor = [UIColor darkGrayColor];
    self.hint.numberOfLines = 0;
    self.hint.lineBreakMode = NSLineBreakByWordWrapping;
    self.hint.text = @"点词条查看个人语料，点右侧调整评级。各组数量为全库统计。";
    UIButton *sentenceReview=[UIButton buttonWithType:UIButtonTypeSystem];
    [sentenceReview setTitle:@"原句复习（当前筛选）" forState:UIControlStateNormal];
    sentenceReview.accessibilityIdentifier=@"wd.vocab.sentenceReview";
    [sentenceReview addTarget:self action:@selector(openSentenceReview) forControlEvents:UIControlEventTouchUpInside];
    [sentenceReview.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;
    UIStackView *tools = [[UIStackView alloc] initWithArrangedSubviews:@[controls, self.filter, sentenceReview, self.hint]];
    tools.axis = UILayoutConstraintAxisVertical;
    tools.spacing = 8;
    tools.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 136)];
    [header addSubview:tools];
    NSLayoutConstraint *controlsHeight = [controls.heightAnchor constraintEqualToConstant:44];
    controlsHeight.priority = 999;
    NSLayoutConstraint *filterHeight = [self.filter.heightAnchor constraintEqualToConstant:44];
    filterHeight.priority = 999;
    NSLayoutConstraint *toolsBottom = [tools.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-8];
    toolsBottom.priority = 999;
    [NSLayoutConstraint activateConstraints:@[
        [tools.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [tools.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [tools.topAnchor constraintEqualToAnchor:header.topAnchor constant:4],
        toolsBottom,
        controlsHeight,
        filterHeight
    ]];
    self.tableView.tableHeaderView = header;
    [self updateHeaderLayoutForWidth:CGRectGetWidth(self.tableView.bounds) force:YES];
    [self applyTheme];
    self.queue = [[NSOperationQueue alloc] init];
    self.queue.maxConcurrentOperationCount = 1;
    self.queue.qualityOfService = NSQualityOfServiceUserInitiated;
    self.briefQueue = [[NSOperationQueue alloc] init];
    self.briefQueue.maxConcurrentOperationCount = 1;
    self.briefQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    self.dictionaries = [[NSCache alloc] init];
    self.dictionaries.countLimit = 3;
    self.answers = [NSCache new];
    self.answers.countLimit = 32;
    self.briefCache = [NSMutableDictionary dictionary];
    self.pendingBriefKeys = [NSMutableSet set];
    self.corpusPreviews = [NSMutableDictionary dictionary];
    self.pendingCorpusKeys = [NSMutableSet set];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(dictionaryCatalogChanged:)
        name:WDDictionaryCatalogChangedNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_searchQueue cancelAllOperations];
    [_briefQueue cancelAllOperations];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self invalidateBriefCache];
}

- (void)invalidateBriefCache {
    [self conceal];
    [self.answers removeAllObjects];
    ++self.briefGeneration;
    [self.briefQueue cancelAllOperations];
    [self.briefCache removeAllObjects];
    [self.pendingBriefKeys removeAllObjects];
    [self.corpusPreviews removeAllObjects];
    [self.pendingCorpusKeys removeAllObjects];
    [self.dictionaries removeAllObjects];
}

- (void)dictionaryCatalogChanged:(NSNotification *)notification {
    __weak WDVocabViewController *weakSelf = self;
    void (^apply)(void) = ^{
        WDVocabViewController *review = weakSelf;
        if (!review) return;
        [review invalidateBriefCache];
        if (review.view.window) [review.tableView reloadData];
    };
    if ([NSThread isMainThread]) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateHeaderLayoutForWidth:CGRectGetWidth(self.tableView.bounds) force:NO];
}

- (void)updateHeaderLayoutForWidth:(CGFloat)width force:(BOOL)force {
    UIView *header = self.tableView.tableHeaderView;
    if (!header || width <= 0) return;
    if (!force && fabs(width - self.lastHeaderWidth) < 0.5) return;
    self.lastHeaderWidth = width;
    self.hint.preferredMaxLayoutWidth = MAX(0, width - 32);
    CGRect frame = header.frame;
    frame.size.width = width;
    header.frame = frame;
    [header setNeedsLayout];
    [header layoutIfNeeded];
    CGSize target = CGSizeMake(width, UILayoutFittingCompressedSize.height);
    CGFloat height = ceil([header systemLayoutSizeFittingSize:target
                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height);
    if (height < 112) height = 112;
    if (fabs(CGRectGetHeight(header.frame) - height) > 0.5 || fabs(CGRectGetWidth(header.frame) - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, height);
        self.tableView.tableHeaderView = header;
    }
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.night ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)applyTheme {
    NSInteger theme = WDCurrentReaderTheme();
    BOOL night = (theme == 2);
    self.theme = theme;
    self.night = night;
    UIColor *pageBg = night ? WDVocabColor(0x111827) : [UIColor whiteColor];
    UIColor *accent = night ? WDVocabColor(0x93C5FD) : nil;
    self.view.backgroundColor = pageBg;
    self.tableView.backgroundColor = pageBg;
    self.tableView.separatorColor = night ? WDVocabColor(0x334155) : nil;
    self.tableView.tableHeaderView.backgroundColor = pageBg;
    self.search.barStyle = night ? UIBarStyleBlack : UIBarStyleDefault;
    self.search.keyboardAppearance = night ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    self.search.tintColor = accent;
    self.quizLabel.textColor = night ? WDVocabColor(0xF1F5F9) : [UIColor blackColor];
    self.briefLabel.textColor = night ? WDVocabColor(0xF1F5F9) : [UIColor blackColor];
    self.hint.textColor = night ? WDVocabColor(0xCBD5E1) : [UIColor darkGrayColor];
    self.filter.tintColor = accent;
    self.sortOrder.tintColor = accent;
    if (night) {
        self.quiz.onTintColor = WDVocabColor(0x2563EB);
        self.showBrief.onTintColor = WDVocabColor(0x2563EB);
    }
    WDApplyNavigationBarTheme(self.navigationController.navigationBar, theme);
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if (![view isKindOfClass:[UITableViewHeaderFooterView class]]) return;
    UITableViewHeaderFooterView *footer = (UITableViewHeaderFooterView *)view;
    footer.contentView.backgroundColor = self.night ? WDVocabColor(0x111827) : WDVocabColor(0xF7F7F7);
    footer.textLabel.textColor = self.night ? WDVocabColor(0x94A3B8) : [UIColor darkGrayColor];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
    [self conceal];
    [self invalidateBriefCache];
    [self loadRowsUpdatingWord:nil rating:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [WDOfflineSpeech stop];
}

- (void)showNotice:(NSString *)message {
    if (self.presentedViewController || self.navigationController.topViewController != self) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"生词本" message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)loadRowsUpdatingWord:(NSString *)key rating:(NSString *)rating {
    if (self.busy) return;
    self.busy = YES;
    self.filter.enabled = NO;
    self.sortOrder.enabled = NO;
    self.navigationItem.prompt = key ? @"正在保存评级…" : @"正在读取生词本…";
    NSArray *current = self.allRows;
    NSUInteger briefGeneration = self.briefGeneration;
    __weak WDVocabViewController *weakSelf = self;
    [self.queue addOperationWithBlock:^{
        // Update by primary key only: rerating must not replace the original
        // sentence/anchor, even when the source book is currently unavailable.
        BOOL saved = !key || [WDStorage updateRating:rating forWord:key error:NULL];
        NSTimeInterval nowSec = [[NSDate date] timeIntervalSince1970];
        NSArray *rows = current;
        NSMutableDictionary *catalog = [NSMutableDictionary dictionary];
        NSDictionary<NSString *, NSString *> *prefetchedBriefs = nil;
        if (!key) {
            rows = WDCorpusVocabularyRows([WDStorage vocabularyWithError:NULL]);
            for (NSDictionary *book in [WDStorage bookCatalogWithError:NULL]) catalog[book[@"bookID"]] = book;
            NSArray<NSDictionary *> *initialItems = WDVocabBriefItemsFromRows(rows, 60);
            prefetchedBriefs = WDVocabPrefetchBriefs(initialItems, catalog, nil);
        } else if (saved) {
            // A single grade change does not need another full SQLite snapshot.
            long long nowMS = nowSec > 0 ? (long long)(nowSec * 1000.0) : 0;
            NSMutableArray *next = [current mutableCopy];
            for (NSUInteger i = 0; i < next.count; i++) {
                if (![next[i][@"word_key"] isEqual:key]) continue;
                NSMutableDictionary *updated = [next[i] mutableCopy];
                NSNumber *oldUpdated = [updated[@"updated_at"] isKindOfClass:[NSNumber class]] ? updated[@"updated_at"] : nil;
                long long prevMS = oldUpdated ? oldUpdated.longLongValue : 0;
                long long nextMS = MAX(nowMS, prevMS + 1);
                updated[@"rating"] = rating;
                updated[@"updated_at"] = @(nextMS);
                next[i] = [updated copy];
                break;
            }
            rows = [next copy];
        }
        NSDictionary *books = [catalog copy];
        NSCountedSet *counts = [[NSCountedSet alloc] init];
        NSUInteger dueCount = 0;
        for (NSDictionary *row in rows) {
            [counts addObject:row[@"rating"]];
            if ([WDStorage isVocabRowDueForReview:row now:nowSec]) ++dueCount;
        }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review) return;
            if (!key) {
                review.catalog = books;
                if (prefetchedBriefs.count && review.briefGeneration == briefGeneration) {
                    [review.briefCache addEntriesFromDictionary:prefetchedBriefs];
                }
            }
            review.navigationItem.prompt = nil;
            review.busy = NO;
            review.filter.enabled = YES;
            review.sortOrder.enabled = YES;
            review.allRows = rows ?: @[];
            review.dueCount = dueCount;
            review.srsNow = nowSec;
            review.title = rows ? [NSString stringWithFormat:@"生词本 · 待复习 %lu", (unsigned long)dueCount] : @"生词本";
            review.note = rows ? nil : @"未能读取学习记录，请返回书架后重试。";
            NSArray *filters = WDReviewFilters();
            for (NSUInteger i = 0; i < filters.count; i++) {
                NSUInteger count = i ? [counts countForObject:filters[i]] : rows.count;
                NSString *title = [NSString stringWithFormat:@"%@ · %lu", filters[i], (unsigned long)count];
                [review.filter setTitle:title forSegmentAtIndex:i];
            }
            [review applyFilter];
            if (!saved) [review showNotice:@"评级未保存，请检查学习库后重试。"];
        }];
    }];
}

- (void)conceal {
    self.expandGeneration++;
    self.expandedKey = nil;
    self.definition = nil;
}

- (void)changeMode {
    [self.search resignFirstResponder];
    if (!self.quiz.on) self.showBrief.on = NO;
    self.showBrief.enabled = self.quiz.on;
    self.hint.text = self.quiz.on ? @"点词条揭晓或收起答案，可直接改评。各组数量为全库统计。"
                                  : @"点词条查看个人语料，点右侧调整评级。各组数量为全库统计。";
    [self updateHeaderLayoutForWidth:CGRectGetWidth(self.tableView.bounds) force:YES];
    [self conceal];
    [self.tableView reloadData];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    [self applyFilter];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

- (void)applyFilter {
    if (self.expandedKey) {
        [self conceal];
        [self.tableView reloadData];
    }
    // Search immutable rows off the UI thread. An older query must never
    // supersede a newer query, a changed filter or a committed rating.
    NSUInteger revision = ++self.revision;
    [self.searchQueue cancelAllOperations];
    NSString *query = [self.search.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSInteger choice = self.filter.selectedSegmentIndex;
    NSString *rating = choice > 0 ? WDReviewFilters()[choice] : nil;
    NSArray *rows = self.allRows;
    WDVocabSortMode sortMode = (WDVocabSortMode)self.sortOrder.selectedSegmentIndex;
    NSTimeInterval nowSec = [[NSDate date] timeIntervalSince1970];
    self.srsNow = nowSec;
    if (!query.length && !rating && sortMode == WDVocabSortAlphabetical) {
        self.visibleRows = rows;
        [self.tableView reloadData];
        return;
    }
    __weak WDVocabViewController *weakSelf = self;
    [self.searchQueue addOperationWithBlock:^{
        NSSet<NSString *> *queryCandidates = (query.length && [query rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound) ?
            [NSSet setWithArray:[WDStorage headwordCandidatesForWord:query]] : nil;
        NSSet *corpusMatches = WDCorpusSearch(query);
        NSUInteger dueCount = 0;
        NSMutableArray *group = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *dueEntries = (sortMode == WDVocabSortDue) ? [NSMutableArray array] : nil;
        for (NSDictionary *row in rows) {
            NSTimeInterval overdue = [WDStorage srsOverdueSecondsForVocabRow:row now:nowSec];
            if (overdue >= 0.0) ++dueCount;
            if (rating && ![row[@"rating"] isEqual:rating]) continue;
            NSString *wordKey = row[@"word_key"];
            if (query.length && [wordKey rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound &&
                ![queryCandidates containsObject:wordKey] &&
                ![corpusMatches containsObject:row[@"corpus_term_id"] ?: @""])
                continue;
            if (sortMode == WDVocabSortDue) {
                if (overdue < 0.0) continue;
                [dueEntries addObject:@{@"row": row, @"overdue": @(overdue)}];
            } else {
                [group addObject:row];
            }
        }
        // Input rows are ordered by word key. Preserve that order for ties,
        // including records migrated from v1 with a zero lookup count.
        if (sortMode == WDVocabSortDue) {
            [dueEntries sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                double oa = [a[@"overdue"] doubleValue];
                double ob = [b[@"overdue"] doubleValue];
                if (oa > ob) return NSOrderedAscending;
                if (oa < ob) return NSOrderedDescending;
                NSNumber *la = [a[@"row"][@"lookup_count"] isKindOfClass:[NSNumber class]] ? a[@"row"][@"lookup_count"] : @0;
                NSNumber *lb = [b[@"row"][@"lookup_count"] isKindOfClass:[NSNumber class]] ? b[@"row"][@"lookup_count"] : @0;
                return [lb compare:la];
            }];
            for (NSDictionary *entry in dueEntries) [group addObject:entry[@"row"]];
        } else if (sortMode == WDVocabSortLookup) {
            [group sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                return [b[@"lookup_count"] compare:a[@"lookup_count"]];
            }];
        }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review || revision != review.revision) return;
            [review conceal];
            review.dueCount = dueCount;
            review.srsNow = nowSec;
            if (!review.note.length && rows) {
                review.title = [NSString stringWithFormat:@"生词本 · 待复习 %lu", (unsigned long)dueCount];
            }
            review.visibleRows = group;
            [review.tableView reloadData];
        }];
    }];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.visibleRows.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.note.length) return self.note;
    if (!self.allRows.count) return self.busy ? nil : @"阅读时点词并标记评级，即可在此复习。";
    if (!self.visibleRows.count) {
        if (self.sortOrder.selectedSegmentIndex == WDVocabSortDue) {
            NSString *query = [self.search.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!query.length && self.filter.selectedSegmentIndex <= 0) {
                return @"当前没有到期的待复习词条，可切换「按词序」或「顽固词」浏览全部。";
            }
            return @"没有匹配的待复习词条，请调整搜索、评级筛选或切换排序模式。";
        }
        return @"没有匹配的词条，请调整搜索或评级筛选。";
    }
    if (self.sortOrder.selectedSegmentIndex == WDVocabSortDue) {
        return [NSString stringWithFormat:@"待复习 %lu 个词条（按逾期时长与查词次数排序）。",
                (unsigned long)self.visibleRows.count];
    }
    return [NSString stringWithFormat:@"当前显示 %lu 个词条。",
            (unsigned long)self.visibleRows.count];
}

- (void)enqueueBriefPrefetchStartingAtRow:(NSUInteger)startRow {
    if (startRow >= self.visibleRows.count) return;
    NSUInteger endRow = MIN(self.visibleRows.count, startRow + 32u);
    NSMutableArray<NSDictionary *> *batch = [NSMutableArray array];
    NSMutableArray<NSString *> *batchKeys = [NSMutableArray array];
    for (NSUInteger i = startRow; i < endRow; ++i) {
        NSDictionary *row = self.visibleRows[i];
        NSString *wordKey = WDReviewText(row[@"word_key"]);
        if (!wordKey.length) continue;
        NSString *bookID = WDReviewText(row[@"book_id"]);
        NSString *cacheKey = WDVocabBriefCacheKey(bookID, wordKey);
        if (self.briefCache[cacheKey] || [self.pendingBriefKeys containsObject:cacheKey]) continue;
        [self.pendingBriefKeys addObject:cacheKey];
        [batchKeys addObject:cacheKey];
        [batch addObject:@{@"cacheKey": cacheKey, @"word_key": wordKey, @"book_id": bookID}];
    }
    if (!batch.count) return;
    NSDictionary *catalog = [self.catalog copy];
    NSUInteger generation = self.briefGeneration;
    __weak WDVocabViewController *weakSelf = self;
    NSBlockOperation *op = [[NSBlockOperation alloc] init];
    __weak NSOperation *weakOp = op;
    [op addExecutionBlock:^{
        NSDictionary<NSString *, NSString *> *results = WDVocabPrefetchBriefs(batch, catalog, ^BOOL{
            return !weakOp || weakOp.isCancelled;
        });
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review || generation != review.briefGeneration) return;
            for (NSString *cacheKey in batchKeys) [review.pendingBriefKeys removeObject:cacheKey];
            if (!results.count) return;
            if (review.briefCache.count > 4000) [review.briefCache removeAllObjects];
            [review.briefCache addEntriesFromDictionary:results];
            for (NSIndexPath *visiblePath in review.tableView.indexPathsForVisibleRows) {
                if ((NSUInteger)visiblePath.row >= review.visibleRows.count) continue;
                NSDictionary *row = review.visibleRows[visiblePath.row];
                NSString *cacheKey = WDVocabBriefCacheKey(WDReviewText(row[@"book_id"]), WDReviewText(row[@"word_key"]));
                NSString *brief = results[cacheKey];
                if (!brief) continue;
                WDReviewCell *cell = (WDReviewCell *)[review.tableView cellForRowAtIndexPath:visiblePath];
                if (!cell || cell.meaning.hidden) continue;
                cell.meaning.text = brief.length ? brief : @"暂无简释";
            }
        }];
    }];
    [self.briefQueue addOperation:op];
}

- (void)applyCorpusPreview:(NSDictionary *)preview toCell:(WDReviewCell *)cell row:(NSDictionary *)row path:(NSIndexPath *)path {
    NSString *key = row[@"word_key"];
    NSString *sentence = WDReviewText(preview[@"text"]);
    NSUInteger count = [row[@"sentence_count"] unsignedIntegerValue];
    cell.sentence.text = sentence.length ? sentence : (count && !preview ? @"正在读取原句…" : @"暂无原句");
    NSString *title = WDReviewText(preview[@"source_title"]);
    NSString *source = count ? [NSString stringWithFormat:@"%lu 条原句%@",(unsigned long)count,title.length ? [@" · " stringByAppendingString:title] : @""] : @"暂无原句";
    NSString *badge = WDSRSBadgeText(row,self.srsNow > 0 ? self.srsNow : [[NSDate date] timeIntervalSince1970]);
    NSString *lookup = WDReviewText(row[@"rating"]).length ? [NSString stringWithFormat:@"查词 %@ 次",row[@"lookup_count"] ?: @0] : @"未评级";
    cell.book.text = badge.length ? [NSString stringWithFormat:@"%@ · %@ · %@",badge,lookup,source] : [NSString stringWithFormat:@"%@ · %@",lookup,source];
    [cell.speech identifyVocabularyRow:path.row];
    [cell.speech setWord:key sentence:sentence];
}
- (void)requestCorpusPreview:(NSDictionary *)row {
    NSString *word = row[@"word_key"];
    if (![row[@"sentence_count"] unsignedIntegerValue] || self.corpusPreviews[word] || [self.pendingCorpusKeys containsObject:word]) return;
    [self.pendingCorpusKeys addObject:word];
    NSUInteger generation = self.briefGeneration;
    __weak WDVocabViewController *weakSelf = self;
    [self.briefQueue addOperationWithBlock:^{
        NSArray *cards = [WDStorage learningSentencesForWord:word error:NULL];
        NSDictionary *preview = cards.firstObject ?: @{};
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *self = weakSelf;
            if (!self || self.briefGeneration != generation) return;
            [self.pendingCorpusKeys removeObject:word];
            if (self.corpusPreviews.count > 200) [self.corpusPreviews removeAllObjects];
            self.corpusPreviews[word] = preview;
            for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
                if (path.row >= self.visibleRows.count) continue;
                NSDictionary *row = self.visibleRows[path.row];
                if (![row[@"word_key"] isEqual:word]) continue;
                WDReviewCell *cell = (WDReviewCell *)[self.tableView cellForRowAtIndexPath:path];
                if (!cell || ![cell.word.text isEqual:word]) continue;
                [self applyCorpusPreview:preview toCell:cell row:row path:path];
                [self.tableView beginUpdates]; [self.tableView endUpdates];
                break;
            }
        }];
    }];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    WDReviewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"review" forIndexPath:path];
    [cell applyTheme:self.theme];
    NSDictionary *row = self.visibleRows[path.row];
    NSString *key = row[@"word_key"];
    NSString *bookID = [row[@"book_id"] isKindOfClass:[NSString class]] ? row[@"book_id"] : @"";
    BOOL expanded = self.quiz.on && [key isEqualToString:self.expandedKey];
    BOOL showBrief = !self.quiz.on || (self.showBrief.on && !expanded);
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.row.%ld", (long)path.row];
    cell.word.text = key;
    cell.word.accessibilityLabel = [@"词条：" stringByAppendingString:key];
    [self applyCorpusPreview:self.corpusPreviews[key] toCell:cell row:row path:path];
    [self requestCorpusPreview:row];
    cell.meaning.hidden = !showBrief;
    cell.meaning.isAccessibilityElement = showBrief;
    cell.meaning.text = nil;
    if (showBrief) {
        NSString *cacheKey = WDVocabBriefCacheKey(bookID, key);
        NSString *brief = self.briefCache[cacheKey];
        if (brief) {
            cell.meaning.text = brief.length ? brief : @"暂无简释";
        } else {
            cell.meaning.text = @"…";
            [self enqueueBriefPrefetchStartingAtRow:(NSUInteger)path.row];
        }
    }
    cell.accessoryType = !self.quiz.on ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.grade.hidden = self.quiz.on;
    cell.grade.isAccessibilityElement = !self.quiz.on;
    cell.grade.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.grade.%ld", (long)path.row];
    cell.grade.accessibilityValue = self.quiz.on ? nil : row[@"rating"];
    [cell.grade setTitle:WDReviewText(row[@"rating"]).length ? [@"评级 " stringByAppendingString:row[@"rating"]] : @"未评级" forState:UIControlStateNormal];
    cell.grade.accessibilityLabel = [@"调整评级：" stringByAppendingString:key];
    cell.word.accessibilityHint = self.quiz.on ? (expanded ? @"点按收起答案" : @"点按揭晓答案") : @"点按查看个人语料";
    cell.answer.hidden = !expanded;
    cell.answer.accessibilityElementsHidden = !expanded;
    cell.definition.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.definition.%ld", (long)path.row];
    cell.ratings.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.rate.%ld", (long)path.row];
    cell.jump.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.jump.%ld", (long)path.row];
    cell.definition.text = expanded ? self.definition : nil;
    cell.definition.accessibilityValue = expanded ? self.definition : nil;
    cell.definition.contentOffset = CGPointZero;
    cell.ratings.selectedSegmentIndex = expanded && [WDReviewFilters() containsObject:row[@"rating"]] ? (NSInteger)[WDReviewFilters() indexOfObject:row[@"rating"]] - 1 : UISegmentedControlNoSegment;
    cell.ratings.accessibilityLabel = [@"直接改评：" stringByAppendingString:key];
    cell.jump.accessibilityLabel = [@"查看个人语料：" stringByAppendingString:key];
    [cell.grade removeTarget:self action:@selector(chooseGrade:) forControlEvents:UIControlEventTouchUpInside];
    [cell.grade addTarget:self action:@selector(chooseGrade:) forControlEvents:UIControlEventTouchUpInside];
    [cell.ratings removeTarget:self action:@selector(rateAnswer:) forControlEvents:UIControlEventValueChanged];
    [cell.ratings addTarget:self action:@selector(rateAnswer:) forControlEvents:UIControlEventValueChanged];
    [cell.jump removeTarget:self action:@selector(jumpBack:) forControlEvents:UIControlEventTouchUpInside];
    [cell.jump addTarget:self action:@selector(jumpBack:) forControlEvents:UIControlEventTouchUpInside];
    return cell;
}

// Resolve the current cell rather than keeping an index across searches or reuse.
- (NSDictionary *)rowForControl:(UIControl *)sender {
    UIView *view = sender;
    while (view && ![view isKindOfClass:[WDReviewCell class]]) view = view.superview;
    WDReviewCell *cell = (WDReviewCell *)view;
    NSIndexPath *path = cell ? [self.tableView indexPathForCell:cell] : nil;
    if (!path || (NSUInteger)path.row >= self.visibleRows.count) return nil;
    NSDictionary *row = self.visibleRows[path.row];
    return [cell.word.text isEqualToString:row[@"word_key"]] ? row : nil;
}

- (void)rateAnswer:(UISegmentedControl *)sender {
    NSDictionary *row = [self rowForControl:sender];
    NSInteger grade = sender.selectedSegmentIndex + 1;
    if (!row) return;
    sender.selectedSegmentIndex = [WDReviewFilters() containsObject:row[@"rating"]] ? (NSInteger)[WDReviewFilters() indexOfObject:row[@"rating"]] - 1 : UISegmentedControlNoSegment;
    if (self.busy || grade < 1 || (NSUInteger)grade >= WDReviewFilters().count ||
        ![self.expandedKey isEqualToString:row[@"word_key"]]) return;
    [self loadRowsUpdatingWord:row[@"word_key"] rating:WDReviewFilters()[grade]];
}

- (void)jumpBack:(UIButton *)sender {
    NSDictionary *row = [self rowForControl:sender];
    if (!self.busy && [self.expandedKey isEqualToString:row[@"word_key"]]) [self openRow:row];
}

- (void)chooseGrade:(UIButton *)button {
    if (self.busy || self.presentedViewController || self.quiz.on) return;
    NSDictionary *row = [self rowForControl:button];
    if (!row) return;
    [self.search resignFirstResponder];
    NSString *word = row[@"word_key"];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:word message:@"调整评级，保留原句"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak WDVocabViewController *weakSelf = self;
    for (NSString *grade in WDReviewFilters()) {
        if ([grade isEqualToString:@"全部"]) continue;
        BOOL current = [grade isEqual:row[@"rating"]];
        UIAlertAction *action = [UIAlertAction actionWithTitle:current ? [@"✓ " stringByAppendingString:grade] : grade
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *selected) {
                [weakSelf loadRowsUpdatingWord:word rating:grade];
            }];
        action.enabled = !current;
        [sheet addAction:action];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = button;
    sheet.popoverPresentationController.sourceRect = button.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (self.busy || self.navigationController.topViewController != self || (NSUInteger)path.row >= self.visibleRows.count) return;
    NSDictionary *row = self.visibleRows[path.row];
    [self.search resignFirstResponder];
    if (!self.quiz.on) {
        [self openRow:row];
        return;
    }
    NSString *key = row[@"word_key"];
    NSMutableArray *paths = [NSMutableArray arrayWithObject:path];
    NSString *previous = self.expandedKey;
    [self conceal];
    if (previous && ![previous isEqual:key]) {
        NSUInteger old = [self.visibleRows indexOfObjectPassingTest:^BOOL(NSDictionary *item, NSUInteger i, BOOL *stop) {
            return [item[@"word_key"] isEqual:previous];
        }];
        if (old != NSNotFound) [paths addObject:[NSIndexPath indexPathForRow:old inSection:path.section]];
    }
    NSString *book = WDReviewText(row[@"book_id"]);
    NSString *cacheKey = WDVocabBriefCacheKey(book, key);
    NSString *hit = [self.answers objectForKey:cacheKey];
    if (![previous isEqual:key]) {
        self.expandedKey = key;
        self.definition = hit ?: @"正在查词…";
    }
    [tableView reloadRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
    if (!self.expandedKey || hit) return;
    NSUInteger generation = self.expandGeneration;
    NSDictionary *catalog = self.catalog;
    NSCache *handles = self.dictionaries;
    __weak typeof(self) weakSelf = self;
    [self.queue addOperationWithBlock:^{
        NSString *source = catalog[book] ? book : @"sample";
        WDStorage *storage = [handles objectForKey:source];
        if (!storage) {
            storage = [[WDStorage alloc] initWithBookURL:catalog[source][@"bookURL"] error:NULL];
            if (![source isEqual:@"sample"] && ![storage.bookID isEqual:source]) {
                source = @"sample";
                storage = [[WDStorage alloc] initWithBookURL:nil error:NULL];
            }
            if (storage) [handles setObject:storage forKey:source];
        }
        NSString *answer = WDReviewDefinition([storage definitionsForWord:key].firstObject);
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review || generation != review.expandGeneration || ![review.expandedKey isEqual:key] ||
                (NSUInteger)path.row >= review.visibleRows.count || ![review.visibleRows[path.row][@"word_key"] isEqual:key]) return;
            [review.answers setObject:answer forKey:cacheKey];
            review.definition = answer;
            [review.tableView reloadRowsAtIndexPaths:@[path] withRowAnimation:UITableViewRowAnimationNone];
        }];
    }];
}

- (void)openSentenceReview {
    if(self.busy||self.navigationController.topViewController!=self)return;
    if(!self.visibleRows.count){[self showNotice:@"当前筛选没有可复习词条。"];return;}
    [self.search resignFirstResponder];[self conceal];[WDOfflineSpeech stop];
    [self.navigationController pushViewController:[[WDSentenceReviewController alloc] initWithRows:self.visibleRows theme:self.theme] animated:YES];
}

- (void)openRow:(NSDictionary *)row {
    if (self.navigationController.topViewController != self) return;
    NSString *word = WDReviewText(row[@"word_key"]);
    if (!word.length) return;
    [self.dictionaries removeAllObjects];
    [self.navigationController pushViewController:[[WDCorpusViewController alloc] initWithWord:word theme:self.theme] animated:YES];
}
@end
