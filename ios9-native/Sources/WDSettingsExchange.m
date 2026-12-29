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
    self.title = @"导出生词明细 (CSV)";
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
    WDSyncExportV3 = 1, WDSyncExportCSV, WDSyncImportJSON, WDSyncImportYAML, WDSyncExportYAML
};

@implementation WDSettingsViewController (Exchange)

- (void)appendVocabularyAndSyncToStack:(UIStackView *)stack {
    UIStackView *vocabCard = [self addCard:@"生词本" toStack:stack];
    UILabel *vocabHelp = [[UILabel alloc] init];
    vocabHelp.numberOfLines = 0;
    vocabHelp.font = [UIFont systemFontOfSize:15];
    vocabHelp.textColor = self.secondary;
    vocabHelp.text = @"支持导入或导出词汇评级（YAML），以及导出生词明细（CSV）。导入请将 wordbook.yaml 放入 Documents/WordDrizzle/（兼容原有文件名），导入前先备份；导出文件保存在 exports/。";
    [vocabCard addArrangedSubview:vocabHelp];
    NSArray *vocabActions = @[
        @[@(WDSyncImportYAML), @"导入词汇评级 (YAML)", @"import.yaml"],
        @[@(WDSyncExportYAML), @"导出词汇评级 (YAML)", @"export.yaml"],
        @[@(WDSyncExportCSV), @"导出生词明细 (CSV)", @"export.csv"]
    ];
    for (NSArray *item in vocabActions) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = [item[0] integerValue];
        [button setTitle:item[1] forState:UIControlStateNormal];
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        button.accessibilityLabel = item[1];
        button.accessibilityIdentifier = [@"wd.settings.sync." stringByAppendingString:item[2]];
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [button addTarget:self action:@selector(chooseSyncAction:) forControlEvents:UIControlEventTouchUpInside];
        [vocabCard addArrangedSubview:button];
    }
    UILabel *vocabStatus = [[UILabel alloc] init];
    vocabStatus.textColor = self.ink;
    vocabStatus.numberOfLines = 0;
    vocabStatus.font = [UIFont systemFontOfSize:15];
    vocabStatus.accessibilityIdentifier = @"wd.settings.vocab.status";
    vocabStatus.text = @"YAML 仅包含单词与评级；CSV 包含释义、例句与来源，适合导入 Excel 或 Anki。";
    [vocabCard addArrangedSubview:vocabStatus];
    self.vocabExchangeStatus = vocabStatus;

    UIStackView *syncCard = [self addCard:@"学习记录" toStack:stack];
    UILabel *syncHelp = [[UILabel alloc] init];
    syncHelp.numberOfLines = 0;
    syncHelp.font = [UIFont systemFontOfSize:15];
    syncHelp.textColor = self.secondary;
    syncHelp.text = @"仅同步学习记录（JSON V3）：词汇、独立原句、评级与复习、查词和阅读历史；不含书籍、书签、位置或设备设置。将 import.json 放入 Documents/WordDrizzle/，先预览后确认。旧 V2 不支持。";
    [syncCard addArrangedSubview:syncHelp];
    NSArray *syncActions = @[
        @[@(WDSyncExportV3), @"导出学习记录 (JSON)", @"export.v3"],
        @[@(WDSyncImportJSON), @"合并学习记录 (JSON)", @"import.json"]
    ];
    for (NSArray *item in syncActions) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = [item[0] integerValue];
        [button setTitle:item[1] forState:UIControlStateNormal];
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        button.accessibilityLabel = item[1];
        button.accessibilityIdentifier = [@"wd.settings.sync." stringByAppendingString:item[2]];
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [button addTarget:self action:@selector(chooseSyncAction:) forControlEvents:UIControlEventTouchUpInside];
        [syncCard addArrangedSubview:button];
    }
    UILabel *status = [[UILabel alloc] init];
    status.textColor = self.ink;
    status.numberOfLines = 0;
    status.font = [UIFont systemFontOfSize:15];
    status.accessibilityIdentifier = @"wd.settings.sync.status";
    status.text = @"导出保存在 exports/；确认导入前创建完整 SQLite 备份于 .learning-backups/，请妥善保管。";
    [syncCard addArrangedSubview:status];
    self.exchangeStatus = status;
}

- (void)finishExchange:(NSString *)message forVocab:(BOOL)forVocab {
    self.exchangeBusy = NO;
    self.navigationItem.prompt = nil;
    UILabel *target = forVocab ? self.vocabExchangeStatus : self.exchangeStatus;
    target.text = message;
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
    BOOL forVocab = action == WDSyncImportYAML || action == WDSyncExportYAML || action == WDSyncExportCSV;
    NSString *prompt = @"正在导出…";
    if (action == WDSyncImportYAML) prompt = @"正在备份并导入词汇评级…";
    else if (action == WDSyncImportJSON) prompt = @"正在备份并合并学习记录…";
    self.navigationItem.prompt = prompt;
    UILabel *target = forVocab ? self.vocabExchangeStatus : self.exchangeStatus;
    target.text = prompt;
    // A successful merge still invalidates the shelf if Settings has been popped.
    void (^onLibraryChanged)(void) = [self.onLibraryChanged copy];
    __weak WDSettingsViewController *weakSelf = self;
    [self.catalogQueue addOperationWithBlock:^{
        NSError *error = nil;
        NSDictionary *result = nil;
        NSURL *file = nil;
        switch (action) {
            case WDSyncExportV3: file = [WDExchange exportWithError:&error]; break;
            case WDSyncExportYAML: file = [WDExchange exportWordbookYAMLWithError:&error]; break;
            case WDSyncExportCSV: file = [WDExchange exportCSVForBookID:bookID
                                                         learningOnly:learningOnly
                                                         stubbornOnly:stubbornOnly
                                                          incremental:incremental
                                                                error:&error]; break;
            case WDSyncImportJSON: break; // JSON uses the reviewed-plan flow below.
            case WDSyncImportYAML: result = [WDExchange importWordbookWithError:&error]; break;
        }
        NSString *message = nil;
        if (result) {
            message = [NSString stringWithFormat:
                @"导入完成。新增 %@、更新 %@、跳过 %@、删除 %@、冲突 %@。\n完整备份：%@",
                result[@"added"],result[@"updated"],result[@"skipped"],result[@"removed"],result[@"conflicts"],result[@"backup"]];
        } else if (file) {
            if (action == WDSyncExportYAML) {
                message = [@"已导出词汇评级到 Documents/WordDrizzle/exports/" stringByAppendingString:file.lastPathComponent];
            } else {
                message = [@"已导出到 Documents/WordDrizzle/exports/" stringByAppendingString:file.lastPathComponent];
            }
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
            [weakSelf finishExchange:message forVocab:forVocab];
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
            [settings finishExchange:hasWords ? @"请先选择导出范围。" : problem forVocab:YES];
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

- (void)previewLearningImport {
    self.exchangeBusy=YES;self.navigationItem.prompt=@"正在校验 V3 并预览…";
    __weak typeof(self) weakSelf=self;
    [self.catalogQueue addOperationWithBlock:^{
        NSError *error=nil;NSDictionary *plan=[WDExchange previewImportFromURL:nil error:&error];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDSettingsViewController *settings=weakSelf;
            if(!settings)return;
            [settings finishExchange:plan?@"请核对合并预览。":(error.localizedDescription?:@"V3 校验失败。") forVocab:NO];
            if(!plan||settings.presentedViewController||settings.navigationController.topViewController!=settings)return;
            NSString *message=[NSString stringWithFormat:@"新增 %@、更新 %@、跳过 %@、删除 %@、冲突 %@。\n确认后先备份完整 SQLite；位置、书架和设备设置不变。",plan[@"added"],plan[@"updated"],plan[@"skipped"],plan[@"removed"],plan[@"conflicts"]];
            UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"V3 合并预览" message:message preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"备份并合并" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
                WDSettingsViewController *owner=weakSelf;if(!owner||owner.exchangeBusy)return;
                owner.exchangeBusy=YES;owner.navigationItem.prompt=@"正在备份并合并…";
                void (^refresh)(void)=[owner.onLibraryChanged copy];
                [owner.catalogQueue addOperationWithBlock:^{
                    NSError *applyError=nil;NSDictionary *result=[WDExchange applyImportPlan:plan error:&applyError];
                    NSString *text=result?[NSString stringWithFormat:@"V3 合并完成。完整备份：%@",result[@"backup"]]: (applyError.localizedDescription?:@"未合并。");
                    [[NSOperationQueue mainQueue] addOperationWithBlock:^{if(result&&refresh)refresh();[weakSelf finishExchange:text forVocab:NO];}];
                }];
            }]];
            [settings presentViewController:alert animated:YES completion:nil];
        }];
    }];
}

- (void)chooseSyncAction:(UIButton *)button {
    if (self.exchangeBusy || self.presentedViewController || self.navigationController.topViewController != self) return;
    WDSyncAction action = button.tag;
    if (action == WDSyncExportCSV) { [self chooseCSVScope]; return; }
    if (action == WDSyncExportV3 || action == WDSyncExportYAML) {
        [self runSyncAction:action bookID:nil learningOnly:NO stubbornOnly:NO incremental:NO];
        return;
    }
    if(action==WDSyncImportJSON){[self previewLearningImport];return;}
    NSString *message;
    NSString *confirmTitle;
    if (action == WDSyncImportYAML) {
        message = @"从 wordbook.yaml 补入词汇评级，已有评级与原句不变。";
        confirmTitle = @"备份并导入";
    } else return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:button.currentTitle
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak WDSettingsViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:confirmTitle
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *choice) {
            [weakSelf runSyncAction:action bookID:nil learningOnly:NO stubbornOnly:NO incremental:NO];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
