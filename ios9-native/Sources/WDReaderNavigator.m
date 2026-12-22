#import "WDReaderNavigator.h"
#import "WDStorage.h"

@interface WDReaderNavigator () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property(nonatomic, strong) WDStorage *storage;
@property(nonatomic, copy) NSArray<NSDictionary *> *chapters;
@property(nonatomic, copy) NSArray<NSDictionary *> *rows;
@property(nonatomic) NSUInteger current;
@property(nonatomic) NSUInteger offset;
@property(nonatomic, copy) NSString *matchedQuery;
@property(nonatomic, copy) WDReaderJump choose;
@property(nonatomic) BOOL searching;
@property(nonatomic, strong) UISegmentedControl *tabs;
@property(nonatomic, strong) UIButton *mark;
@property(nonatomic, copy) NSString *currentMarkID;
@property(nonatomic, strong) UISearchBar *searchBar;
@property(nonatomic, strong) NSOperationQueue *worker;
@property(nonatomic) NSUInteger generation;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, strong) UITableView *table;
@end

@implementation WDReaderNavigator

- (instancetype)initWithStorage:(WDStorage *)storage chapters:(NSArray<NSDictionary *> *)chapters
                        current:(NSUInteger)current offset:(NSUInteger)offset
                        search:(BOOL)search choose:(WDReaderJump)choose {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _storage = storage;
    _chapters = [chapters copy];
    _current = current;
    _offset = offset;
    _searching = search;
    _choose = [choose copy];
    self.preferredContentSize = CGSizeMake(408, 480);
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor whiteColor];
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:10],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-10],
        [stack.topAnchor constraintEqualToAnchor:self.topLayoutGuide.bottomAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:self.bottomLayoutGuide.topAnchor]
    ]];
    if (self.searching) {
        self.worker = [[NSOperationQueue alloc] init];
        self.worker.maxConcurrentOperationCount = 1;
        self.worker.qualityOfService = NSQualityOfServiceUserInitiated;
        self.searchBar = [[UISearchBar alloc] init];
        self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
        self.searchBar.placeholder = @"搜索本书正文";
        self.searchBar.accessibilityIdentifier = @"wd.search.query";
        self.searchBar.accessibilityLabel = self.searchBar.placeholder;
        self.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
        self.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.searchBar.delegate = self;
        [stack addArrangedSubview:self.searchBar];
        [self.searchBar.heightAnchor constraintEqualToConstant:44].active = YES;
    } else {
        self.tabs = [[UISegmentedControl alloc] initWithItems:@[@"目录", @"书签"]];
        self.tabs.accessibilityIdentifier = @"wd.chapter.tabs";
        self.tabs.accessibilityLabel = @"章节目录与书签";
        self.tabs.selectedSegmentIndex = 0;
        [self.tabs addTarget:self action:@selector(reloadContents) forControlEvents:UIControlEventValueChanged];
        [stack addArrangedSubview:self.tabs];
        [self.tabs.heightAnchor constraintEqualToConstant:38].active = YES;
        self.mark = [UIButton buttonWithType:UIButtonTypeSystem];
        self.mark.accessibilityIdentifier = @"wd.bookmark.toggle";
        [self.mark addTarget:self action:@selector(toggleBookmark) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:self.mark];
        NSLayoutConstraint *markHeight = [self.mark.heightAnchor constraintEqualToConstant:44];
        markHeight.priority = 999; // UIStackView collapses hidden bookmarks control on the TOC tab.
        markHeight.active = YES;
    }
    self.status = [[UILabel alloc] init];
    self.status.font = [UIFont systemFontOfSize:14];
    self.status.textColor = [UIColor darkGrayColor];
    self.status.textAlignment = NSTextAlignmentCenter;
    self.status.accessibilityIdentifier = @"wd.navigator.status";
    [stack addArrangedSubview:self.status];
    [self.status.heightAnchor constraintEqualToConstant:28].active = YES;
    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.delegate = self;
    self.table.dataSource = self;
    self.table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.table.tableFooterView = [[UIView alloc] init];
    [stack addArrangedSubview:self.table];
    if (self.searching) {
        self.table.accessibilityIdentifier = @"wd.search.list";
        self.table.accessibilityLabel = @"本书搜索结果";
        self.table.rowHeight = 92;
        self.status.text = @"输入字词搜索本书";
    } else {
        [self reloadContents];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.searching) [self.searchBar becomeFirstResponder];
    else [self scrollToCurrentChapter];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    ++self.generation;
    [self.worker cancelAllOperations];
    [self.searchBar resignFirstResponder];
}

- (void)scrollToCurrentChapter {
    if (!self.tabs.selectedSegmentIndex && self.current < self.rows.count)
        [self.table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)self.current inSection:0]
                         atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
}

- (void)reloadContents {
    BOOL marks = self.tabs.selectedSegmentIndex == 1;
    self.rows = marks ? [self.storage bookmarks] : self.chapters;
    self.table.accessibilityIdentifier = marks ? @"wd.bookmark.list" : @"wd.chapter.list";
    self.table.accessibilityLabel = marks ? @"本书书签" : @"章节目录";
    self.table.rowHeight = marks ? 84 : 48;
    self.status.text = marks ? (self.rows.count ? @"点按跳转，向左滑动删除" : @"本书还没有书签")
        : [NSString stringWithFormat:@"共 %lu 章", (unsigned long)self.rows.count];
    self.currentMarkID = nil;
    BOOL anchor = self.current < self.chapters.count && self.offset != NSNotFound;
    if (marks && anchor) {
        for (NSDictionary *row in self.rows) {
            if ([row[@"chapter_id"] isEqual:self.chapters[self.current][@"chapter_index"]] &&
                [row[@"char_offset"] isEqual:@(self.offset)]) {
                self.currentMarkID = row[@"bookmark_id"];
                break;
            }
        }
    }
    self.mark.hidden = !marks;
    self.mark.enabled = anchor && self.storage.canSaveState;
    NSString *title = !self.storage.canSaveState ? @"只读，无法编辑书签" :
        !anchor ? @"当前位置不可标记" : self.currentMarkID ? @"删除当前位置书签" : @"添加当前位置书签";
    [self.mark setTitle:title forState:UIControlStateNormal];
    self.mark.accessibilityLabel = title;
    [self.table reloadData];
    [self.table setContentOffset:CGPointZero animated:NO];
    if (!marks && self.view.window) [self scrollToCurrentChapter];
}

- (void)toggleBookmark {
    if (!self.mark.enabled || self.tabs.selectedSegmentIndex != 1 || self.current >= self.chapters.count) return;
    NSInteger chapterID = [self.chapters[self.current][@"chapter_index"] integerValue];
    BOOL success = self.currentMarkID ? [self.storage removeBookmarkID:self.currentMarkID] :
        [self.storage addBookmarkAtChapterID:chapterID charOffset:self.offset note:nil];
    if (success) [self reloadContents];
    else self.status.text = @"书签未保存，请重试";
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)path {
    return self.tabs.selectedSegmentIndex == 1 && self.storage.canSaveState && (NSUInteger)path.row < self.rows.count;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style
forRowAtIndexPath:(NSIndexPath *)path {
    if (style != UITableViewCellEditingStyleDelete || ![self tableView:tableView canEditRowAtIndexPath:path]) return;
    if ([self.storage removeBookmarkID:self.rows[path.row][@"bookmark_id"]]) [self reloadContents];
    else self.status.text = @"书签未删除，请重试";
}

// Only immutable identity values cross to the serial worker. A stale running
// query may finish, but it cannot replace rows for a newer query or dismissal.
- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text {
    NSUInteger generation = ++self.generation;
    [self.worker cancelAllOperations];
    self.rows = @[];
    [self.table reloadData];
    NSString *query = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    if (!query.length || query.length > 128) {
        self.status.text = query.length ? @"请缩短搜索内容（限 128 个字符）" : @"输入字词搜索本书";
        return;
    }
    self.status.text = @"正在搜索…";
    NSString *book = self.storage.bookID;
    NSURL *url = self.storage.bookURL;
    __weak WDReaderNavigator *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        WDReaderNavigator *owner = weakSelf;
        if (!owner || owner.generation != generation) return;
        [owner.worker addOperationWithBlock:^{
            NSArray *hits = [WDStorage searchBookID:book bookURL:url query:query];
            dispatch_async(dispatch_get_main_queue(), ^{
                WDReaderNavigator *panel = weakSelf;
                if (!panel || panel.generation != generation) return;
                panel.matchedQuery = query;
                panel.rows = hits ?: @[];
                panel.status.text = !hits ? @"搜索失败，请重新打开本书" : !hits.count ? @"本书未找到匹配内容" :
                    hits.count >= 100 ? @"仅显示前 100 处匹配" :
                    [NSString stringWithFormat:@"找到 %lu 处匹配", (unsigned long)hits.count];
                [panel.table reloadData];
                [panel.table setContentOffset:CGPointZero animated:NO];
            });
        }];
    });
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)bar {
    [bar resignFirstResponder];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    BOOL marks = self.tabs.selectedSegmentIndex == 1;
    NSString *kind = self.searching ? @"search" : marks ? @"bookmark" : @"chapter";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kind];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kind];
        cell.detailTextLabel.numberOfLines = 3;
        cell.detailTextLabel.textColor = [UIColor darkGrayColor];
    }
    NSDictionary *row = self.rows[path.row];
    NSUInteger chapter = [row[marks ? @"chapter_id" : @"chapter_index"] unsignedIntegerValue];
    NSString *title = [NSString stringWithFormat:@"第 %lu 章  %@", (unsigned long)chapter + 1, row[@"title"]];
    NSString *detail = self.searching ? row[@"context"] : nil;
    BOOL checked = !self.searching && chapter == self.current;
    if (marks) {
        detail = [row[@"note"] length] ? row[@"note"] : [NSString stringWithFormat:@"章内位置 %@", row[@"char_offset"]];
        checked = [self.currentMarkID isEqual:row[@"bookmark_id"]];
    }
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.accessoryType = checked ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"wd.%@.row.%ld", kind, (long)path.row];
    cell.accessibilityLabel = detail.length ? [NSString stringWithFormat:@"%@，%@", title, detail] : title;
    cell.accessibilityTraits = UIAccessibilityTraitButton | (checked ? UIAccessibilityTraitSelected : 0);
    cell.accessibilityValue = checked ? (marks ? @"当前位置" : @"当前章节") : nil;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    if ((NSUInteger)path.row >= self.rows.count) return;
    BOOL marks = self.tabs.selectedSegmentIndex == 1;
    NSDictionary *row = self.rows[path.row];
    NSUInteger chapter = [row[marks ? @"chapter_id" : @"chapter_index"] unsignedIntegerValue];
    NSUInteger offset = self.searching || marks ? [row[@"char_offset"] unsignedIntegerValue] : NSNotFound;
    WDReaderJump choose = self.choose;
    NSString *query = self.searching ? self.matchedQuery : nil;
    [self dismissViewControllerAnimated:YES completion:^{ if (choose) choose(chapter, offset, query); }];
}

@end
