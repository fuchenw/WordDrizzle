#import "WDBookshelfViewController.h"
#import "WDReaderViewController.h"
#import "WDStorage.h"

@interface WDBookshelfViewController ()
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *books;
@property (nonatomic, strong) NSOperationQueue *catalogQueue;
@property (nonatomic, strong) UIBarButtonItem *refreshButton;
@property (nonatomic, copy) NSString *shelfNote;
@end

@implementation WDBookshelfViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"书架";
    self.books = @[];
    self.catalogQueue = [[NSOperationQueue alloc] init];
    self.catalogQueue.maxConcurrentOperationCount = 1;
    self.tableView.accessibilityIdentifier = @"wd.shelf";
    self.tableView.rowHeight = 84;
    self.tableView.backgroundColor = [UIColor colorWithRed:0.97 green:0.96 blue:0.92 alpha:1];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"生词本"
        style:UIBarButtonItemStylePlain target:self action:@selector(showVocabulary)];
    UIBarButtonItem *sync = [[UIBarButtonItem alloc] initWithTitle:@"导入同步"
        style:UIBarButtonItemStylePlain target:self action:@selector(showImport)];
    self.refreshButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
        target:self action:@selector(refreshShelf)];
    self.refreshButton.accessibilityLabel = @"刷新书架";
    self.navigationItem.rightBarButtonItems = @[self.refreshButton, sync];

    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshShelf) forControlEvents:UIControlEventValueChanged];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshShelf];
}

- (void)refreshShelf {
    if (!self.refreshButton.enabled) return;
    self.refreshButton.enabled = NO;
    self.tableView.allowsSelection = NO;
    self.navigationItem.prompt = @"正在整理书架…";

    // Only detached catalog rows cross queues. The reader owns its own handles.
    __weak WDBookshelfViewController *weakSelf = self;
    [self.catalogQueue addOperationWithBlock:^{
        NSError *error = nil;
        NSArray *rows = [WDStorage bookCatalogWithError:&error] ?: @[];
        BOOL failed = error != nil;
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            if (!shelf) return;
            shelf.books = rows;
            shelf.navigationItem.prompt = nil;
            if (!rows.count) {
                shelf.shelfNote = @"没有可打开的书，请检查书库后刷新。";
            } else if (failed) {
                shelf.shelfNote = @"未能完整读取书架，请检查书库后刷新。";
            } else if (!shelf.books.firstObject[@"bookURL"]) {
                shelf.shelfNote = @"暂未找到可用的本地图书。传入书籍后，下拉刷新书架。";
            } else {
                shelf.shelfNote = @"";
            }
            [shelf.tableView reloadData];
            [shelf.refreshControl endRefreshing];
            shelf.tableView.allowsSelection = YES;
            shelf.refreshButton.enabled = YES;
        }];
    }];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.books.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return self.shelfNote.length ? self.shelfNote : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Book"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"Book"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.textLabel.font = [UIFont boldSystemFontOfSize:20];
        cell.textLabel.textColor = [UIColor colorWithRed:0.10 green:0.28 blue:0.24 alpha:1];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:15];
        cell.detailTextLabel.textColor = [UIColor darkGrayColor];
    }
    NSDictionary *book = self.books[indexPath.row];
    NSNumber *chapter = book[@"chapterIndex"];
    NSString *progress = chapter ? [NSString stringWithFormat:@"上次读到第 %lu 章",
        (unsigned long)chapter.unsignedIntegerValue + 1] : @"未读";
    NSString *author = book[@"author"];
    cell.textLabel.text = book[@"title"];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@ · 共 %@ 章 · %@",
        book[@"bookURL"] ? @"" : @"内置示例 · ", progress, book[@"chapterCount"],
        author.length ? author : @"作者不详"];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!self.refreshButton.enabled || self.navigationController.topViewController != self ||
        (NSUInteger)indexPath.row >= self.books.count) return;
    NSDictionary *book = self.books[indexPath.row];
    WDStorage *storage = [[WDStorage alloc] initWithBookURL:book[@"bookURL"] error:NULL];
    // A transfer may have replaced this filename since the catalog scan.
    if (!storage || ![storage.bookID isEqualToString:book[@"bookID"]]) {
        [self refreshShelf];
        [self showNotice:@"无法打开这本书" message:@"书籍可能已被替换或移除，请从刷新后的书架重新选择。"];
        return;
    }
    WDReaderViewController *reader = [[WDReaderViewController alloc] initWithStorage:storage];
    reader.navigationItem.leftItemsSupplementBackButton = YES;
    [self.navigationController pushViewController:reader animated:YES];
}

- (void)showNotice:(NSString *)title message:(NSString *)message {
    if (self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showVocabulary {
    [self showNotice:@"生词本" message:@"当前版本可在阅读时标记单词。集中复习将在后续版本开放。"];
}

- (void)showImport {
    [self showNotice:@"导入同步" message:@"当前版本尚未开放学习记录导入与同步。"];
}

@end
