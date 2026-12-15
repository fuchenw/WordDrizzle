#import "WDVocabViewController.h"
#import "WDReaderViewController.h"
#import "WDStorage.h"
#import "WDExchange.h"

static NSArray<NSString *> *WDReviewFilters(void) {
    return @[@"全部", @"1", @"2", @"3", @"4", @"5", @"w", @"i"];
}

static NSString *WDReviewText(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

// Shared entries store plain text. Book-local entries may instead hold a
// string, an array or an object in detail_json. Never render either as HTML.
static NSString *WDReviewDefinition(NSDictionary *entry) {
    NSString *detail = entry[@"detail_text"];
    if (detail.length) return detail;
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

@interface WDReviewCell : UITableViewCell
@property (nonatomic, strong) UILabel *word;
@property (nonatomic, strong) UILabel *book;
@property (nonatomic, strong) UILabel *meaning;
@property (nonatomic, strong) UILabel *sentence;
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
    _definition.accessibilityIdentifier = @"wd.vocab.definition";
    _definition.accessibilityLabel = @"完整词典释义";
    _ratings = [[UISegmentedControl alloc] initWithItems:[WDReviewFilters() subarrayWithRange:NSMakeRange(1, 7)]];
    _ratings.accessibilityIdentifier = @"wd.vocab.rate";
    _ratings.tintColor = _word.textColor;
    _jump = [UIButton buttonWithType:UIButtonTypeSystem];
    [_jump setTitle:@"返回原文" forState:UIControlStateNormal];
    _jump.accessibilityIdentifier = @"wd.vocab.jump";
    _answer = [[UIStackView alloc] initWithArrangedSubviews:@[_definition, _ratings, _jump]];
    _answer.axis = UILayoutConstraintAxisVertical;
    _answer.spacing = 0;
    UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[heading, _book, _meaning, _sentence, _answer]];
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
@end

// An imported vocabulary may refer to books no longer on the shelf.
// Reuse table rows rather than creating one alert action per book.
@interface WDCSVScopeController : UITableViewController
@property (nonatomic, copy) NSArray<NSString *> *bookIDs;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *catalog;
@property (nonatomic, copy) void (^choose)(NSString *);
@end

@implementation WDCSVScopeController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"导出 CSV";
    self.tableView.accessibilityIdentifier = @"wd.vocab.csv.scope";
    self.tableView.accessibilityLabel = @"选择生词导出范围";
    self.tableView.rowHeight = 56;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
        target:self action:@selector(cancelExport)];
    self.navigationItem.leftBarButtonItem.accessibilityIdentifier = @"wd.vocab.csv.cancel";
    self.navigationItem.leftBarButtonItem.accessibilityLabel = @"取消导出";
}
- (void)cancelExport {
    self.choose = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"含原句，不受搜索和评级筛选影响。";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"疑似公式的文本会加前导单引号，不改学习记录。";
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1 + self.bookIDs.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"scope"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"scope"];
    NSString *key = path.row ? self.bookIDs[path.row - 1] : nil;
    cell.textLabel.text = key ? (self.catalog[key][@"title"] ?: @"原书不在书架") : @"导出全部生词";
    cell.detailTextLabel.text = key ?: @"包括未关联书籍的词条";
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.accessibilityIdentifier = key ? [NSString stringWithFormat:@"wd.vocab.csv.book.%ld", (long)path.row] : @"wd.vocab.csv.all";
    cell.accessibilityLabel = key ? [NSString stringWithFormat:@"导出第 %ld 本书的生词，%@", (long)path.row, cell.textLabel.text]
                                  : @"导出全部生词，包括未关联书籍的词条";
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    if (!self.choose) return;
    void (^action)(NSString *) = self.choose;
    self.choose = nil;
    NSString *key = path.row ? self.bookIDs[path.row - 1] : nil;
    action(key);
}
@end

@interface WDVocabViewController () <UISearchBarDelegate>
@property (nonatomic, strong) UISearchBar *search;
@property (nonatomic, strong) UISwitch *quiz;
@property (nonatomic, strong) UISwitch *showBrief;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, copy) NSArray<NSString *> *exportBookIDs;
@property (nonatomic, copy) NSString *expandedKey;
@property (nonatomic, copy) NSString *definition;
@property (nonatomic, strong) NSOperationQueue *searchQueue;
@property (nonatomic) NSUInteger revision;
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
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"导出 CSV"
        style:UIBarButtonItemStylePlain target:self action:@selector(chooseCSVScope)];
    self.navigationItem.rightBarButtonItem.accessibilityIdentifier = @"wd.vocab.csv";
    self.navigationItem.rightBarButtonItem.accessibilityLabel = @"导出生词本 CSV";
    self.tableView.accessibilityIdentifier = @"wd.vocab";
    self.tableView.accessibilityLabel = @"生词本";
    self.tableView.estimatedRowHeight = 124;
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
    UIStackView *controls = [[UIStackView alloc] initWithArrangedSubviews:@[self.search, test, self.quiz, brief, self.showBrief]];
    controls.alignment = UIStackViewAlignmentCenter;
    controls.spacing = 10;
    self.hint = [[UILabel alloc] init];
    self.hint.font = [UIFont systemFontOfSize:14];
    self.hint.textColor = [UIColor darkGrayColor];
    self.hint.text = @"点词条返回原文，点右侧调整评级。各组数量为全库统计。";
    UIStackView *tools = [[UIStackView alloc] initWithArrangedSubviews:@[controls, self.filter, self.hint]];
    tools.axis = UILayoutConstraintAxisVertical;
    tools.spacing = 8;
    tools.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 136)];
    [header addSubview:tools];
    [NSLayoutConstraint activateConstraints:@[
        [tools.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [tools.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [tools.topAnchor constraintEqualToAnchor:header.topAnchor constant:4],
        [controls.heightAnchor constraintEqualToConstant:44],
        [self.filter.heightAnchor constraintEqualToConstant:44]
    ]];
    self.tableView.tableHeaderView = header;
    self.queue = [[NSOperationQueue alloc] init];
    self.queue.maxConcurrentOperationCount = 1;
    self.dictionaries = [[NSCache alloc] init];
    self.dictionaries.countLimit = 3;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self conceal];
    [self.dictionaries removeAllObjects];
    [self loadRowsUpdatingWord:nil rating:nil];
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
    self.navigationItem.rightBarButtonItem.enabled = NO;
    self.navigationItem.prompt = key ? @"正在保存评级…" : @"正在读取生词本…";
    NSArray *current = self.allRows;
    __weak WDVocabViewController *weakSelf = self;
    [self.queue addOperationWithBlock:^{
        // Update by primary key only: rerating must not replace the original
        // sentence/anchor, even when the source book is currently unavailable.
        BOOL saved = !key || [WDStorage updateRating:rating forWord:key error:NULL];
        NSArray *rows = current;
        NSMutableDictionary *catalog = [NSMutableDictionary dictionary];
        NSMutableSet *ids = [NSMutableSet set];
        if (!key) {
            rows = [WDStorage stateSnapshotWithError:NULL][@"vocab"];
            for (NSDictionary *row in rows) {
                NSString *bookID = WDReviewText(row[@"book_id"]);
                if (bookID.length) [ids addObject:bookID];
            }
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
        NSArray *bookIDs = [ids.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSString *left = books[a][@"title"] ?: a;
            NSString *right = books[b][@"title"] ?: b;
            NSComparisonResult order = [left localizedStandardCompare:right];
            return order == NSOrderedSame ? [a compare:b] : order;
        }];
        NSCountedSet *counts = [[NSCountedSet alloc] init];
        for (NSDictionary *row in rows) [counts addObject:row[@"rating"]];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review) return;
            if (!key) {
                review.catalog = books;
                review.exportBookIDs = bookIDs;
            }
            review.navigationItem.rightBarButtonItem.enabled = rows.count > 0;
            review.navigationItem.prompt = nil;
            review.busy = NO;
            review.filter.enabled = YES;
            review.allRows = rows ?: @[];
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

- (void)chooseCSVScope {
    if (self.busy || self.presentedViewController || !self.allRows.count) return;
    [self.search resignFirstResponder];
    WDCSVScopeController *scopes = [[WDCSVScopeController alloc] initWithStyle:UITableViewStylePlain];
    scopes.bookIDs = self.exportBookIDs;
    scopes.catalog = self.catalog;
    UINavigationController *picker = [[UINavigationController alloc] initWithRootViewController:scopes];
    picker.preferredContentSize = CGSizeMake(390, MIN(470, 202 + 56 * scopes.bookIDs.count));
    __weak WDVocabViewController *weakSelf = self;
    scopes.choose = ^(NSString *bookID) {
        WDVocabViewController *review = weakSelf;
        // Compact-width presentations can re-enter viewWillAppear while
        // dismissing. Reserve the worker before the automatic vocabulary reload.
        review.busy = YES;
        review.navigationItem.rightBarButtonItem.enabled = NO;
        [review dismissViewControllerAnimated:YES completion:^{ [review exportCSVForBook:bookID]; }];
    };
    picker.modalPresentationStyle = UIModalPresentationPopover;
    picker.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)exportCSVForBook:(NSString *)bookID {
    self.navigationItem.prompt = @"正在导出生词…";
    __weak WDVocabViewController *weakSelf = self;
    [self.queue addOperationWithBlock:^{
        NSError *error = nil;
        NSURL *file = [WDExchange exportCSVForBookID:bookID error:&error];
        NSString *message = file ? [@"已导出到 Documents/WordDrizzle/exports/" stringByAppendingString:file.lastPathComponent]
            : (error.localizedDescription ?: @"CSV 导出失败，请检查学习库和存储空间。");
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            review.busy = NO;
            review.navigationItem.prompt = nil;
            review.navigationItem.rightBarButtonItem.enabled = YES;
            [review showNotice:message];
        }];
    }];
}

- (void)conceal {
    self.expandedKey = nil;
    self.definition = nil;
}

- (void)changeMode {
    [self.search resignFirstResponder];
    if (!self.quiz.on) self.showBrief.on = NO;
    self.showBrief.enabled = self.quiz.on;
    self.hint.text = self.quiz.on ? @"点词条揭晓或收起答案，可直接改评。各组数量为全库统计。"
                                  : @"点词条返回原文，点右侧调整评级。各组数量为全库统计。";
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
    if (!query.length && !rating) {
        self.visibleRows = rows;
        [self.tableView reloadData];
        return;
    }
    __weak WDVocabViewController *weakSelf = self;
    [self.searchQueue addOperationWithBlock:^{
        NSMutableArray *group = [NSMutableArray array];
        for (NSDictionary *row in rows) {
            if (rating && ![row[@"rating"] isEqual:rating]) continue;
            if (query.length && [row[@"word_key"] rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound &&
                [WDReviewText(row[@"context_sentence"]) rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound)
                continue;
            [group addObject:row];
        }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDVocabViewController *review = weakSelf;
            if (!review || revision != review.revision) return;
            [review conceal];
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
    if (!self.visibleRows.count) return @"没有匹配的词条，请调整搜索或评级筛选。";
    return [NSString stringWithFormat:@"当前显示 %lu 个词条。",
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
    BOOL expanded = self.quiz.on && [key isEqualToString:self.expandedKey];
    BOOL showBrief = !self.quiz.on || (self.showBrief.on && !expanded);
    NSString *title = self.catalog[bookID][@"title"];
    NSString *sentence = WDReviewText(row[@"context_sentence"]);
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.row.%ld", (long)path.row];
    cell.word.text = key;
    cell.word.accessibilityLabel = [@"词条：" stringByAppendingString:key];
    cell.book.text = title.length ? title : (bookID.length ? @"原书不在书架" : @"未关联书籍");
    cell.sentence.text = sentence.length ? sentence : @"暂无原句";
    cell.meaning.hidden = !showBrief;
    cell.meaning.isAccessibilityElement = showBrief;
    cell.meaning.text = nil;
    if (showBrief) {
        NSString *brief = [[self dictionaryForBook:bookID] summaryForWord:key][@"brief_zh"];
        cell.meaning.text = brief.length ? brief : @"暂无简释";
    }
    cell.accessoryType = !self.quiz.on && bookID.length ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    cell.grade.hidden = self.quiz.on;
    cell.grade.isAccessibilityElement = !self.quiz.on;
    cell.grade.accessibilityIdentifier = [NSString stringWithFormat:@"wd.vocab.grade.%ld", (long)path.row];
    cell.grade.accessibilityValue = self.quiz.on ? nil : row[@"rating"];
    [cell.grade setTitle:[@"评级 " stringByAppendingString:row[@"rating"]] forState:UIControlStateNormal];
    cell.grade.accessibilityLabel = [@"调整评级：" stringByAppendingString:key];
    cell.word.accessibilityHint = self.quiz.on ? (expanded ? @"点按收起答案" : @"点按揭晓答案") : @"点按返回原文";
    cell.answer.hidden = !expanded;
    cell.answer.accessibilityElementsHidden = !expanded;
    cell.definition.text = expanded ? self.definition : nil;
    cell.definition.accessibilityValue = expanded ? self.definition : nil;
    cell.definition.contentOffset = CGPointZero;
    cell.ratings.selectedSegmentIndex = expanded ? (NSInteger)[WDReviewFilters() indexOfObject:row[@"rating"]] - 1 : UISegmentedControlNoSegment;
    cell.ratings.accessibilityLabel = [@"直接改评：" stringByAppendingString:key];
    cell.jump.accessibilityLabel = [@"返回原文：" stringByAppendingString:key];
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
    sender.selectedSegmentIndex = (NSInteger)[WDReviewFilters() indexOfObject:row[@"rating"]] - 1;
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
    if ([self.expandedKey isEqualToString:key]) {
        [self conceal];
    } else {
        self.expandedKey = key;
        WDStorage *storage = [self dictionaryForBook:WDReviewText(row[@"book_id"])];
        self.definition = WDReviewDefinition([storage definitionsForWord:key].firstObject);
    }
    [tableView reloadData];
    if (self.expandedKey) [tableView scrollToRowAtIndexPath:path atScrollPosition:UITableViewScrollPositionNone animated:YES];
}

- (void)openRow:(NSDictionary *)row {
    if (self.navigationController.topViewController != self) return;
    NSString *bookID = row[@"book_id"];
    NSNumber *chapter = row[@"chapter_index"], *offset = row[@"char_offset"];
    if (![bookID isKindOfClass:[NSString class]] || ![chapter isKindOfClass:[NSNumber class]] ||
        ![offset isKindOfClass:[NSNumber class]]) {
        [self showNotice:@"这条记录没有原书位置，仍可复习和调整评级。"];
        return;
    }
    // Do not trust cached handles or filenames after a transfer. A missing URL
    // may resolve the bundled sample, but only an exact book ID can open it.
    WDStorage *book = [[WDStorage alloc] initWithBookURL:self.catalog[bookID][@"bookURL"] error:NULL];
    WDReaderViewController *reader = book ? [[WDReaderViewController alloc] initWithStorage:book bookID:bookID
        chapterIndex:chapter.unsignedIntegerValue charOffset:offset.unsignedIntegerValue] : nil;
    if (!reader) {
        [self showNotice:@"找不到对应版本的书或原文位置。请传入原书后重新打开生词本。"];
        return;
    }
    [self.dictionaries removeAllObjects];
    [self.navigationController pushViewController:reader animated:YES];
}
@end
