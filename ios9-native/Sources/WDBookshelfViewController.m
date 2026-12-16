#import "WDBookshelfViewController.h"
#import "WDReaderViewController.h"
#import "WDStorage.h"
#import "WDVocabViewController.h"
#import "WDExchange.h"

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
    self.tableView.accessibilityLabel = @"书架";
    self.tableView.rowHeight = 84;
    self.tableView.backgroundColor = [UIColor colorWithRed:0.97 green:0.96 blue:0.92 alpha:1];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"生词本"
        style:UIBarButtonItemStylePlain target:self action:@selector(showVocabulary)];
    self.navigationItem.leftBarButtonItem.accessibilityIdentifier = @"wd.shelf.vocab";
    self.navigationItem.leftBarButtonItem.accessibilityLabel = @"打开生词本";
    UIBarButtonItem *sync = [[UIBarButtonItem alloc] initWithTitle:@"导入同步"
        style:UIBarButtonItemStylePlain target:self action:@selector(showImport)];
    sync.accessibilityIdentifier = @"wd.shelf.sync";
    sync.accessibilityLabel = @"导入或导出学习记录";
    self.refreshButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
        target:self action:@selector(refreshShelf)];
    self.refreshButton.accessibilityIdentifier = @"wd.shelf.refresh";
    self.refreshButton.accessibilityLabel = @"刷新书架";
    self.navigationItem.rightBarButtonItems = @[self.refreshButton, sync];

    self.refreshControl = [[UIRefreshControl alloc] init];
    self.refreshControl.accessibilityIdentifier = @"wd.shelf.pullRefresh";
    self.refreshControl.accessibilityLabel = @"下拉刷新书架";
    [self.refreshControl addTarget:self action:@selector(refreshShelf) forControlEvents:UIControlEventValueChanged];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshShelf];
}

- (void)setShelfBusy:(BOOL)busy {
    self.navigationItem.leftBarButtonItem.enabled = !busy;
    for (UIBarButtonItem *item in self.navigationItem.rightBarButtonItems) item.enabled = !busy;
    self.tableView.allowsSelection = !busy;
    self.refreshControl.enabled = !busy;
}

- (void)refreshShelf {
    if (!self.refreshButton.enabled) return;
    [self setShelfBusy:YES];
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
            } else if (!shelf.books.lastObject[@"bookURL"]) {
                shelf.shelfNote = @"最后一本是内置示例书，可供试读。";
            } else {
                shelf.shelfNote = @"";
            }
            [shelf.tableView reloadData];
            [shelf.refreshControl endRefreshing];
            [shelf setShelfBusy:NO];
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
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"wd.shelf.book.%ld", (long)indexPath.row];
    cell.accessibilityLabel = [NSString stringWithFormat:@"打开《%@》，%@", cell.textLabel.text, cell.detailTextLabel.text];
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
    if (!self.refreshButton.enabled || self.navigationController.topViewController != self) return;
    WDVocabViewController *review = [[WDVocabViewController alloc] initWithStyle:UITableViewStylePlain];
    [self.navigationController pushViewController:review animated:YES];
}

- (void)runExchangeForFile:(NSString *)name {
    BOOL importing = name != nil;
    if (!self.refreshButton.enabled) return;
    [self setShelfBusy:YES];
    self.navigationItem.prompt = importing ? @"正在备份并合并学习记录…" : @"正在导出学习记录…";
    __weak WDBookshelfViewController *weakSelf = self;
    [self.catalogQueue addOperationWithBlock:^{
        NSError *error = nil;
        NSDictionary *result = nil;
        if ([name isEqualToString:@"wordbook.yaml"]) result = [WDExchange importWordbookWithError:&error];
        else if ([name isEqualToString:@"import.json"]) result = [WDExchange importWithError:&error];
        NSURL *file = importing ? nil : [WDExchange exportWithError:&error];
        NSString *title, *message;
        if (result) {
            title = @"导入完成";
            message = [NSString stringWithFormat:
                @"冲突 %@ 条：采用导入 %@ 条，保留本地 %@ 条。\n\n导入前备份：exports/%@",
                result[@"conflicts"], result[@"incomingWins"], result[@"localWins"], result[@"backup"]];
        } else if (file) {
            title = @"导出完成";
            message = [@"Documents/WordDrizzle/exports/" stringByAppendingString:file.lastPathComponent];
        } else {
            title = importing ? @"导入未完成" : @"导出未完成";
            message = error.localizedDescription ?: @"请检查学习库与文件后重试。";
        }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            shelf.navigationItem.prompt = nil;
            [shelf setShelfBusy:NO];
            if (result) [shelf refreshShelf];
            [shelf showNotice:title message:message];
        }];
    }];
}

- (void)showImport {
    if (self.presentedViewController || !self.refreshButton.enabled) return;
    [self setShelfBusy:YES];
    __weak WDBookshelfViewController *weakSelf = self;
    [self.catalogQueue addOperationWithBlock:^{
        NSArray *files = [WDExchange availableImportFiles];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            [shelf setShelfBusy:NO];
            if (shelf && shelf.navigationController.topViewController == shelf && !shelf.presentedViewController)
                [shelf presentExchangeFiles:files];
        }];
    }];
}

- (void)presentExchangeFiles:(NSArray<NSString *> *)files {
    NSString *found = files.count ? [@"已检测到：" stringByAppendingString:[files componentsJoinedByString:@"、"]]
        : @"没有可导入的文件。请放入 import.json 或 wordbook.yaml。";
    NSString *message = [NSString stringWithFormat:
        @"Documents/WordDrizzle/\n%@\n\n导入前自动备份。JSON 采用较新的记录；YAML 只补入新词，保留已有评级和原句。导出文件含原句，请妥善保管。", found];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"同步学习记录"
        message:message preferredStyle:UIAlertControllerStyleActionSheet];
    __weak WDBookshelfViewController *weakSelf = self;
    for (NSString *name in files) {
        [sheet addAction:[UIAlertAction actionWithTitle:[@"备份并导入 " stringByAppendingString:name]
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                [weakSelf runExchangeForFile:name];
            }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"导出 JSON" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { [weakSelf runExchangeForFile:nil]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.lastObject;
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
