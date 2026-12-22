#import "WDSettingsExchange.h"
#import "WDExchange.h"
#import "WDStorage.h"

// An imported vocabulary may refer to books no longer on the shelf.
// Reuse table rows rather than creating one alert action per book.
@interface WDCSVScopeController : UITableViewController
@property (nonatomic, copy) NSArray<NSString *> *bookIDs;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary *> *catalog;
@property (nonatomic) BOOL learningOnly;
@property (nonatomic) BOOL stubbornOnly;
@property (nonatomic) BOOL incremental;
@property (nonatomic) long long lastCsvAtMs;
@property (nonatomic, copy) void (^choose)(NSString *, BOOL, BOOL, BOOL);
@end

@implementation WDCSVScopeController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"导出 CSV";
    self.tableView.accessibilityIdentifier = @"wd.settings.csv.scope";
    self.tableView.accessibilityLabel = @"选择生词导出筛选与范围";
    self.tableView.rowHeight = 56;
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:@"wd.export.lastCsvAt"];
    if ([stored isKindOfClass:[NSNumber class]] && [stored longLongValue] > 0) {
        self.lastCsvAtMs = [stored longLongValue];
    }
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
        target:self action:@selector(cancelExport)];
    self.navigationItem.leftBarButtonItem.accessibilityIdentifier = @"wd.settings.csv.cancel";
    self.navigationItem.leftBarButtonItem.accessibilityLabel = @"取消导出";
}
- (void)cancelExport {
    self.choose = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"导出筛选（可选，可叠加）" : @"导出范围（点击即导出 Anki 友好 CSV）";
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? @"包含 Word、Rating、LookupCount、Brief、ContextSentence、BookTitle、UpdatedAt。" :
                          @"疑似公式的文本会加前导单引号，不改学习记录。";
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 3 : (1 + self.bookIDs.count);
}
- (NSString *)formattedLastExportTime {
    if (self.lastCsvAtMs <= 0) return @"尚无导出记录，本次将导出全部匹配词条";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    formatter.timeZone = [NSTimeZone localTimeZone];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm";
    NSString *text = [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:self.lastCsvAtMs / 1000.0]];
    return text.length ? [@"上次导出：" stringByAppendingString:text] : @"仅保留上次导出后新增或变动的词条";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"filter"];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"filter"];
        BOOL selected = NO;
        NSString *title = @"";
        NSString *subtitle = @"";
        NSString *identifier = @"";
        if (path.row == 0) {
            title = @"仅学习中生词（1–4 级）";
            subtitle = @"排除已掌握的 5 / w / i";
            identifier = @"wd.settings.csv.filter.learning";
            selected = self.learningOnly;
        } else if (path.row == 1) {
            title = @"仅顽固词（查词 ≥ 2 次）";
            subtitle = @"仅导出多次查词仍未熟的词条";
            identifier = @"wd.settings.csv.filter.stubborn";
            selected = self.stubbornOnly;
        } else {
            title = @"仅上次导出后增量";
            subtitle = [self formattedLastExportTime];
            identifier = @"wd.settings.csv.filter.incremental";
            selected = self.incremental;
        }
        cell.textLabel.text = title;
        cell.detailTextLabel.text = subtitle;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.accessibilityIdentifier = identifier;
        cell.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, subtitle];
        cell.accessibilityTraits = selected ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected) : UIAccessibilityTraitButton;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"scope"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"scope"];
    NSString *key = path.row ? self.bookIDs[path.row - 1] : nil;
    cell.textLabel.text = key ? (self.catalog[key][@"title"] ?: @"原书不在书架") : @"导出全部生词";
    cell.detailTextLabel.text = key ?: @"包括未关联书籍的词条";
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.accessibilityIdentifier = key ? [NSString stringWithFormat:@"wd.settings.csv.book.%ld", (long)path.row] : @"wd.settings.csv.all";
    cell.accessibilityLabel = key ? [NSString stringWithFormat:@"导出第 %ld 本书的生词，%@", (long)path.row, cell.textLabel.text]
                                  : @"导出全部生词，包括未关联书籍的词条";
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == 0) {
        if (path.row == 0) self.learningOnly = !self.learningOnly;
        else if (path.row == 1) self.stubbornOnly = !self.stubbornOnly;
        else self.incremental = !self.incremental;
        [tableView deselectRowAtIndexPath:path animated:YES];
        [tableView reloadRowsAtIndexPaths:@[path] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    if (!self.choose) return;
    void (^action)(NSString *, BOOL, BOOL, BOOL) = self.choose;
    self.choose = nil;
    NSString *key = path.row ? self.bookIDs[path.row - 1] : nil;
    action(key, self.learningOnly, self.stubbornOnly, self.incremental);
}
@end

typedef NS_ENUM(NSInteger, WDSyncAction) {
    WDSyncExportV2 = 1, WDSyncExportCSV, WDSyncImportJSON, WDSyncImportYAML
};

@implementation WDSettingsViewController (Exchange)

- (void)appendWordbookAndSyncToStack:(UIStackView *)stack {
    UIStackView *card = [self addCard:@"词书与同步 · Wordbook & Sync" toStack:stack];
    UILabel *help = [[UILabel alloc] init];
    help.numberOfLines = 0;
    help.font = [UIFont systemFontOfSize:15];
    help.textColor = self.secondary;
    help.text = @"请把 import.json 或 wordbook.yaml 放入 Documents/WordDrizzle/。导入前先备份，备份失败不会合并。导出和备份在 exports/，含学习原句，请妥善保管。";
    [card addArrangedSubview:help];
    NSArray *actions = @[
        @[@(WDSyncExportV2), @"导出学习记录 · JSON v2", @"export.v2"],
        @[@(WDSyncExportCSV), @"导出生词 · CSV", @"export.csv"],
        @[@(WDSyncImportJSON), @"导入学习记录 · JSON v2", @"import.json"],
        @[@(WDSyncImportYAML), @"导入词书 · wordbook.yaml", @"import.yaml"]
    ];
    for (NSArray *item in actions) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = [item[0] integerValue];
        [button setTitle:item[1] forState:UIControlStateNormal];
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        button.accessibilityLabel = item[1];
        button.accessibilityIdentifier = [@"wd.settings.sync." stringByAppendingString:item[2]];
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [button addTarget:self action:@selector(chooseSyncAction:) forControlEvents:UIControlEventTouchUpInside];
        [card addArrangedSubview:button];
    }
    UILabel *status = [[UILabel alloc] init];
    status.textColor = self.ink;
    status.numberOfLines = 0;
    status.font = [UIFont systemFontOfSize:15];
    status.accessibilityIdentifier = @"wd.settings.sync.status";
    status.text = @"JSON v2 保留文件夹、书签、查词次数和学习历史。";
    [card addArrangedSubview:status];
    self.exchangeStatus = status;
}

- (void)finishExchange:(NSString *)message {
    self.exchangeBusy = NO;
    self.navigationItem.prompt = nil;
    self.exchangeStatus.text = message;
    if (self.navigationController.topViewController == self && !self.presentedViewController)
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
}

- (void)runSyncAction:(WDSyncAction)action
               bookID:(NSString *)bookID
         learningOnly:(BOOL)learningOnly
         stubbornOnly:(BOOL)stubbornOnly
          incremental:(BOOL)incremental {
    if (self.exchangeBusy || self.navigationController.topViewController != self) return;
    self.exchangeBusy = YES;
    BOOL importing = action == WDSyncImportJSON || action == WDSyncImportYAML;
    self.navigationItem.prompt = importing ? @"正在备份并合并学习记录…" : @"正在导出…";
    self.exchangeStatus.text = self.navigationItem.prompt;
    // A successful merge still invalidates the shelf if Settings has been popped.
    void (^onLibraryChanged)(void) = [self.onLibraryChanged copy];
    __weak WDSettingsViewController *weakSelf = self;
    [self.catalogQueue addOperationWithBlock:^{
        NSError *error = nil;
        NSDictionary *result = nil;
        NSURL *file = nil;
        switch (action) {
            case WDSyncExportV2: file = [WDExchange exportWithError:&error]; break;
            case WDSyncExportCSV: file = [WDExchange exportCSVForBookID:bookID
                                                         learningOnly:learningOnly
                                                         stubbornOnly:stubbornOnly
                                                          incremental:incremental
                                                                error:&error]; break;
            case WDSyncImportJSON: result = [WDExchange importWithError:&error]; break;
            case WDSyncImportYAML: result = [WDExchange importWordbookWithError:&error]; break;
        }
        NSString *message = nil;
        if (result) {
            message = [NSString stringWithFormat:
                @"导入完成。冲突 %@ 条：采用导入 %@ 条，保留本地 %@ 条。\n导入前备份：exports/%@",
                result[@"conflicts"], result[@"incomingWins"], result[@"localWins"], result[@"backup"]];
        } else if (file) {
            message = [@"已导出到 Documents/WordDrizzle/exports/" stringByAppendingString:file.lastPathComponent];
            if (action == WDSyncExportCSV) {
                NSMutableArray<NSString *> *filters = [NSMutableArray array];
                if (learningOnly) [filters addObject:@"学习中 1–4 级"];
                if (stubbornOnly) [filters addObject:@"顽固词≥2次"];
                if (incremental) [filters addObject:@"增量"];
                if (filters.count) {
                    message = [message stringByAppendingFormat:@"\n筛选：%@", [filters componentsJoinedByString:@" · "]];
                }
            }
        } else {
            message = error.localizedDescription ?: @"操作未完成，请检查文件与可用空间。";
        }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            if (result && onLibraryChanged) onLibraryChanged();
            [weakSelf finishExchange:message];
        }];
    }];
}

- (void)chooseCSVScope {
    self.exchangeBusy = YES;
    self.navigationItem.prompt = @"正在读取生词来源…";
    __weak WDSettingsViewController *weakSelf = self;
    [self.catalogQueue addOperationWithBlock:^{
        NSError *error = nil;
        NSArray *rows = [WDStorage vocabularyWithError:&error];
        NSMutableSet *ids = [NSMutableSet set];
        for (NSDictionary *row in rows) {
            NSString *key = row[@"book_id"];
            if ([key isKindOfClass:NSString.class] && key.length) [ids addObject:key];
        }
        NSMutableDictionary *catalog = [NSMutableDictionary dictionary];
        if (ids.count) {
            for (NSDictionary *book in [WDStorage bookCatalogWithError:NULL]) {
                if ([ids containsObject:book[@"bookID"]]) catalog[book[@"bookID"]] = book;
            }
        }
        NSArray *bookIDs = [ids.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSComparisonResult order = [(catalog[a][@"title"] ?: a) localizedStandardCompare:(catalog[b][@"title"] ?: b)];
            return order == NSOrderedSame ? [a compare:b] : order;
        }];
        NSDictionary *titles = [catalog copy];
        BOOL hasWords = rows.count > 0;
        NSString *problem = error.localizedDescription ?: (rows ? @"生词本暂无可导出的词条。" : @"读取生词本失败。");
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSettingsViewController *settings = weakSelf;
            if (!settings) return;
            [settings finishExchange:hasWords ? @"请先选择导出范围。" : problem];
            if (!hasWords || settings.presentedViewController || settings.navigationController.topViewController != settings) return;
            WDCSVScopeController *scope = [[WDCSVScopeController alloc] initWithStyle:UITableViewStyleGrouped];
            scope.bookIDs = bookIDs;
            scope.catalog = titles;
            scope.choose = ^(NSString *bookID, BOOL learningOnly, BOOL stubbornOnly, BOOL incremental) {
                [weakSelf dismissViewControllerAnimated:YES completion:^{
                    [weakSelf runSyncAction:WDSyncExportCSV
                                     bookID:bookID
                               learningOnly:learningOnly
                               stubbornOnly:stubbornOnly
                                incremental:incremental];
                }];
            };
            UINavigationController *picker = [[UINavigationController alloc] initWithRootViewController:scope];
            picker.modalPresentationStyle = UIModalPresentationFormSheet;
            [settings presentViewController:picker animated:YES completion:nil];
        }];
    }];
}

- (void)chooseSyncAction:(UIButton *)button {
    if (self.exchangeBusy || self.presentedViewController || self.navigationController.topViewController != self) return;
    WDSyncAction action = button.tag;
    if (action == WDSyncExportCSV) { [self chooseCSVScope]; return; }
    if (action == WDSyncExportV2) {
        [self runSyncAction:action bookID:nil learningOnly:NO stubbornOnly:NO incremental:NO];
        return;
    }
    NSString *message;
    if (action == WDSyncImportJSON)
        message = @"从 import.json 合并（仅支持 JSON v2）。评级与进度取较新的记录，时间相同时保留本地。";
    else if (action == WDSyncImportYAML)
        message = @"从 wordbook.yaml 补入新词，已有评级与原句不变。";
    else return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:button.currentTitle
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak WDSettingsViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"备份并导入"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *choice) {
            [weakSelf runSyncAction:action bookID:nil learningOnly:NO stubbornOnly:NO incremental:NO];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
