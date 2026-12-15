#import "WDVocabViewController.h"
#import "WDReaderViewController.h"
#import "WDStorage.h"

static NSArray<NSString *> *WDReviewFilters(void) {
    return @[@"全部", @"1", @"2", @"3", @"4", @"5", @"w", @"i"];
}

@interface WDReviewCell : UITableViewCell
@property (nonatomic, strong) UILabel *word;
@property (nonatomic, strong) UILabel *meaning;
@property (nonatomic, strong) UILabel *sentence;
@property (nonatomic, strong) UIButton *grade;
@end

@implementation WDReviewCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    _word = [[UILabel alloc] init];
    _word.font = [UIFont boldSystemFontOfSize:21];
    _word.textColor = [UIColor colorWithRed:0.09 green:0.27 blue:0.23 alpha:1];
    _meaning = [[UILabel alloc] init];
    _meaning.font = [UIFont systemFontOfSize:16];
    _meaning.textColor = [UIColor darkGrayColor];
    _meaning.numberOfLines = 2;
    _sentence = [[UILabel alloc] init];
    _sentence.font = [UIFont fontWithName:@"Georgia" size:18] ?: [UIFont systemFontOfSize:18];
    _sentence.numberOfLines = 0;
    _grade = [UIButton buttonWithType:UIButtonTypeSystem];
    _grade.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    _grade.tintColor = _word.textColor;
    _grade.backgroundColor = [UIColor colorWithRed:0.88 green:0.95 blue:0.92 alpha:1];
    UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[_word, _meaning, _sentence]];
    lines.axis = UILayoutConstraintAxisVertical;
    lines.spacing = 6;
    lines.translatesAutoresizingMaskIntoConstraints = NO;
    _grade.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *body = self.contentView;
    [body addSubview:lines];
    [body addSubview:_grade];
    [NSLayoutConstraint activateConstraints:@[
        [lines.leadingAnchor constraintEqualToAnchor:body.leadingAnchor constant:16],
        [lines.topAnchor constraintEqualToAnchor:body.topAnchor constant:14],
        [lines.bottomAnchor constraintEqualToAnchor:body.bottomAnchor constant:-14],
        [lines.trailingAnchor constraintEqualToAnchor:_grade.leadingAnchor constant:-12],
        [_grade.trailingAnchor constraintEqualToAnchor:body.trailingAnchor constant:-8],
        [_grade.centerYAnchor constraintEqualToAnchor:body.centerYAnchor],
        [_grade.widthAnchor constraintEqualToConstant:78],
        [_grade.heightAnchor constraintEqualToConstant:44]
    ]];
    return self;
}
@end

@interface WDVocabViewController ()
@property (nonatomic, strong) NSOperationQueue *queue;
@property (nonatomic, strong) UISegmentedControl *filter;
@property (nonatomic, copy) NSArray<NSDictionary *> *allRows;
@property (nonatomic, copy) NSArray<NSDictionary *> *visibleRows;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *catalog;
@property (nonatomic, strong) NSCache<NSString *, WDStorage *> *dictionaries;
@property (nonatomic, copy) NSString *note;
@property (nonatomic) BOOL busy;
@end

@implementation WDVocabViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"生词本";
    self.tableView.accessibilityIdentifier = @"wd.vocab";
    self.tableView.estimatedRowHeight = 124;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    [self.tableView registerClass:[WDReviewCell class] forCellReuseIdentifier:@"review"];
    self.filter = [[UISegmentedControl alloc] initWithItems:WDReviewFilters()];
    self.filter.selectedSegmentIndex = 0;
    self.filter.accessibilityLabel = @"按评级筛选";
    self.filter.accessibilityIdentifier = @"wd.vocab.filter";
    [self.filter addTarget:self action:@selector(applyFilter) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.filter;
    self.queue = [[NSOperationQueue alloc] init];
    self.queue.maxConcurrentOperationCount = 1;
    self.dictionaries = [[NSCache alloc] init];
    self.dictionaries.countLimit = 3;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.dictionaries removeAllObjects];
    [self loadRowsUpdatingWord:nil rating:nil];
}

- (void)showError:(NSString *)message {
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
    self.navigationItem.prompt = key ? @"正在保存评级…" : @"正在读取生词本…";
    NSArray *current = self.allRows;
    __weak WDVocabViewController *weakSelf = self;
    [self.queue addOperationWithBlock:^{
        // Update by primary key only: rerating must not replace the original
        // sentence/anchor, even when the source book is currently unavailable.
        BOOL saved = !key || [WDStorage updateRating:rating forWord:key error:NULL];
        NSArray *rows = current;
        NSMutableDictionary *catalog = [NSMutableDictionary dictionary];
        if (!key) {
            rows = [WDStorage stateSnapshotWithError:NULL][@"vocab"];
            for (NSDictionary *book in [WDStorage bookCatalogWithError:NULL]) catalog[book[@"bookID"]] = book;
        } else if (saved) {
            // A single grade change does not need another full SQLite snapshot.
            NSMutableArray *next = [current mutableCopy];
            for (NSUInteger i = 0; i < next.count; i++) {
                if (![next[i][@"word_key"] isEqual:key]) continue;
                NSMutableDictionary *updated = [next[i] mutableCopy];
                updated[@"rating"] = rating;
                next[i] = [updated copy];
                break;
            }
            rows = [next copy];
        }
        NSDictionary *books = [catalog copy];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review) return;
            if (!key) review.catalog = books;
            review.navigationItem.prompt = nil;
            review.busy = NO;
            review.filter.enabled = YES;
            review.allRows = rows ?: @[];
            review.note = rows ? nil : @"未能读取学习记录，请返回书架后重试。";
            [review applyFilter];
            if (!saved) [review showError:@"评级未保存，请检查学习库后重试。"];
        }];
    }];
}

- (void)applyFilter {
    NSInteger choice = self.filter.selectedSegmentIndex;
    if (choice > 0 && (NSUInteger)choice < WDReviewFilters().count) {
        NSString *rating = WDReviewFilters()[choice];
        NSMutableArray *group = [NSMutableArray array];
        for (NSDictionary *row in self.allRows)
            if ([row[@"rating"] isEqual:rating]) [group addObject:row];
        self.visibleRows = group;
    } else self.visibleRows = self.allRows;
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.visibleRows.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.note.length) return self.note;
    if (!self.allRows.count) return self.busy ? nil : @"阅读时点词并标记评级，即可在此复习。";
    if (!self.visibleRows.count) return @"该分组还没有单词。";
    return [NSString stringWithFormat:@"共 %lu 个词 · 点词条返回原文，点右侧调整评级。",
            (unsigned long)self.visibleRows.count];
}

// Main-thread handles only, opened lazily for visible cells. Never read large
// definition bodies while scrolling. The sample provides shared dictionary
// access even for imported words without an available local book.
- (WDStorage *)dictionaryForBook:(NSString *)bookID {
    NSString *key = self.catalog[bookID] ? bookID : @"sample";
    WDStorage *source = [self.dictionaries objectForKey:key];
    if (!source) {
        source = [[WDStorage alloc] initWithBookURL:self.catalog[key][@"bookURL"] error:NULL];
        if (![key isEqualToString:@"sample"] && ![source.bookID isEqualToString:key])
            return [self dictionaryForBook:@""];
        if (source) [self.dictionaries setObject:source forKey:key];
    }
    return source;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    WDReviewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"review" forIndexPath:path];
    NSDictionary *row = self.visibleRows[path.row];
    NSString *key = row[@"word_key"];
    NSString *bookID = [row[@"book_id"] isKindOfClass:[NSString class]] ? row[@"book_id"] : @"";
    NSDictionary *entry = [[self dictionaryForBook:bookID] summaryForWord:key];
    NSString *brief = entry[@"brief_zh"];
    NSString *sentence = [row[@"context_sentence"] isKindOfClass:[NSString class]] ? row[@"context_sentence"] : nil;
    cell.word.text = key;
    cell.meaning.text = brief.length ? brief : @"暂无简释";
    cell.sentence.text = sentence.length ? sentence : @"暂无原句";
    cell.accessoryType = bookID.length ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.grade.tag = path.row;
    [cell.grade setTitle:[@"评级 " stringByAppendingString:row[@"rating"]] forState:UIControlStateNormal];
    cell.grade.accessibilityLabel = [@"调整评级：" stringByAppendingString:key];
    [cell.grade removeTarget:self action:@selector(chooseGrade:) forControlEvents:UIControlEventTouchUpInside];
    [cell.grade addTarget:self action:@selector(chooseGrade:) forControlEvents:UIControlEventTouchUpInside];
    return cell;
}

- (void)chooseGrade:(UIButton *)button {
    if (self.busy || self.presentedViewController || (NSUInteger)button.tag >= self.visibleRows.count) return;
    NSDictionary *row = self.visibleRows[button.tag];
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
    NSString *bookID = row[@"book_id"];
    NSNumber *chapter = row[@"chapter_index"], *offset = row[@"char_offset"];
    if (![bookID isKindOfClass:[NSString class]] || ![chapter isKindOfClass:[NSNumber class]] ||
        ![offset isKindOfClass:[NSNumber class]]) {
        [self showError:@"这条记录没有原书位置，仍可复习和调整评级。"];
        return;
    }
    // Do not trust cached handles or filenames after a transfer. A missing URL
    // may resolve the bundled sample, but only an exact book ID can open it.
    WDStorage *book = [[WDStorage alloc] initWithBookURL:self.catalog[bookID][@"bookURL"] error:NULL];
    WDReaderViewController *reader = book ? [[WDReaderViewController alloc] initWithStorage:book bookID:bookID
        chapterIndex:chapter.unsignedIntegerValue charOffset:offset.unsignedIntegerValue] : nil;
    if (!reader) {
        [self showError:@"找不到对应版本的书或原文位置。请传入原书后重新打开生词本。"];
        return;
    }
    [self.dictionaries removeAllObjects];
    [self.navigationController pushViewController:reader animated:YES];
}
@end
