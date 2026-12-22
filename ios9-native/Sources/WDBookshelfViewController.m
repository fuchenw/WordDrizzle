#import "AppDelegate.h"
#import "WDBookshelfViewController.h"
#import "WDReaderViewController.h"
#import "WDStorage.h"
#import "WDVocabViewController.h"
#import "WDSettingsViewController.h"
#import "WDStatsViewController.h"
#import "WDBookInbox.h"
#import "WDBookMedia.h"

static UIColor *WDShelfColor(unsigned rgb) {
    return [UIColor colorWithRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0 alpha:1];
}

static UIColor *WDAccent(BOOL night) { return WDShelfColor(night ? 0x93C5FD : 0x2563EB); }
static UIColor *WDInk(BOOL night) { return WDShelfColor(night ? 0xF9FAFB : 0x111827); }
static UIColor *WDSecondary(BOOL night) { return WDShelfColor(night ? 0xCBD5E1 : 0x4B5563); }

// Draw the lightweight placeholder, not a decoded cover, when no artwork is available.
@interface WDShelfCard : UIView
@property (nonatomic) BOOL night;
@property (nonatomic) BOOL folder;
@property (nonatomic, strong) UIImage *thumbnail;
@end

@implementation WDShelfCard
- (void)drawRect:(CGRect)rect {
    CGFloat line = 1.0 / self.contentScaleFactor;
    UIBezierPath *card = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, line/2, line/2)
                                                    cornerRadius:12];
    [WDShelfColor(self.night ? 0x1F2937 : 0xFFFFFF) setFill];
    [card fill];
    [WDShelfColor(self.night ? 0x475569 : 0xE5E7EB) setStroke];
    card.lineWidth = line;
    [card stroke];
    CGRect cover = CGRectMake(1, 1, self.bounds.size.width - 2, 126);
    [WDShelfColor(self.night ? 0x334155 : 0xEEF2F7) setFill];
    UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:cover
        byRoundingCorners:UIRectCornerTopLeft | UIRectCornerTopRight cornerRadii:CGSizeMake(11, 11)];
    [clip fill];

    CGFloat x = floor(CGRectGetMidX(cover));
    if (self.folder) {
        [WDAccent(self.night) setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x - 27, 44, 23, 16) cornerRadius:4] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x - 27, 50, 54, 34) cornerRadius:4] fill];
    } else if (self.thumbnail) {
        CGSize size = self.thumbnail.size;
        CGFloat scale = MIN(cover.size.width / size.width, cover.size.height / size.height);
        CGFloat w = size.width * scale, h = size.height * scale;
        [clip addClip];
        [self.thumbnail drawInRect:CGRectMake(CGRectGetMidX(cover) - w / 2,
            CGRectGetMidY(cover) - h / 2, w, h)];
    } else {
        [WDShelfColor(0x94A3B8) setStroke];
        UIBezierPath *book = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(x - 17, 41, 34, 46)
                                                         cornerRadius:4];
        [book moveToPoint:CGPointMake(x - 9, 41)];
        [book addLineToPoint:CGPointMake(x - 9, 87)];
        [book moveToPoint:CGPointMake(x - 2, 53)];
        [book addLineToPoint:CGPointMake(x + 11, 53)];
        book.lineWidth = 3;
        [book stroke];
    }
}
@end

@interface WDShelfCell : UICollectionViewCell
@property (nonatomic, strong) UILabel *titleLine, *author, *progress;
@property (nonatomic, strong) UIButton *move, *rate;
@property (nonatomic, strong) NSOperation *coverRequest;
@property (nonatomic) NSUInteger coverGeneration;
@end

@implementation WDShelfCell
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        WDShelfCard *card = [[WDShelfCard alloc] initWithFrame:self.bounds];
        card.opaque = NO;
        card.backgroundColor = UIColor.clearColor;
        card.contentMode = UIViewContentModeRedraw;
        self.backgroundView = card;
        _titleLine = [[UILabel alloc] init];
        _titleLine.font = [UIFont boldSystemFontOfSize:18];
        _titleLine.numberOfLines = 2;
        _author = [[UILabel alloc] init];
        _progress = [[UILabel alloc] init];
        _rate = [UIButton buttonWithType:UIButtonTypeSystem];
        _rate.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        _rate.titleLabel.adjustsFontSizeToFitWidth = YES;
        [self.contentView addSubview:_rate];
        for (UILabel *label in @[_author, _progress]) label.font = [UIFont systemFontOfSize:14];
        for (UILabel *label in @[_titleLine, _author, _progress]) {
            label.isAccessibilityElement = NO;
            [self.contentView addSubview:label];
        }
        _move = [UIButton buttonWithType:UIButtonTypeSystem];
        [_move setTitle:@"移动" forState:UIControlStateNormal];
        [self.contentView addSubview:_move];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width;
    self.titleLine.frame = CGRectMake(14, 135, width - 28, 45);
    self.author.frame = CGRectMake(14, 183, width - 28, 19);
    self.progress.frame = CGRectMake(14, 202, width - 28, 21);
    self.rate.frame = CGRectMake(10, 223, width - 20, 44);
    self.move.frame = CGRectMake(width - 58, 4, 54, 44);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.65 : 1;
}

- (BOOL)moveFromVoiceOver:(UIAccessibilityCustomAction *)action {
    if (self.move.hidden || !self.move.enabled) return NO;
    [self.move sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

- (BOOL)estimateFromVoiceOver:(UIAccessibilityCustomAction *)action {
    if (self.rate.hidden) return NO;
    [self.rate sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}

- (void)clearCover {
    ++_coverGeneration;
    [self.coverRequest cancel];
    self.coverRequest = nil;
    WDShelfCard *card = (WDShelfCard *)self.backgroundView;
    card.thumbnail = nil;
    self.move.backgroundColor = UIColor.clearColor;
    [card setNeedsDisplay];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self clearCover];
}

- (void)display:(NSDictionary *)row index:(NSInteger)index night:(BOOL)night movable:(BOOL)movable {
    BOOL folder = !row[@"bookID"];
    WDShelfCard *card = (WDShelfCard *)self.backgroundView;
    card.night = night;
    card.folder = folder;
    [self clearCover];
    if (!folder && row[@"coverAssetID"]) {
        // A catalog reload can rebind the same cell and book ID to a different file.
        NSUInteger generation = self.coverGeneration;
        NSUInteger pixels = (NSUInteger)ceil(MAX(126, self.bounds.size.width) * self.contentScaleFactor);
        __weak WDShelfCell *weakCell = self;
        self.coverRequest = [WDBookMedia loadCoverForBook:row maxPixelSize:pixels completion:^(UIImage *image) {
            WDShelfCell *cell = weakCell;
            if (!cell || cell.coverGeneration != generation) return;
            cell.coverRequest = nil;
            if (!image || image.size.width <= 0 || image.size.height <= 0) return;
            WDShelfCard *target = (WDShelfCard *)cell.backgroundView;
            target.thumbnail = image;
            cell.move.backgroundColor = WDShelfColor(target.night ? 0x1F2937 : 0xFFFFFF);
            [target setNeedsDisplay];
        }];
    }
    self.titleLine.textColor = WDInk(night);
    self.author.textColor = WDSecondary(night);
    self.rate.hidden = folder;
    self.rate.tintColor = WDAccent(night);
    self.rate.backgroundColor = [WDAccent(night) colorWithAlphaComponent:0.08];
    self.rate.accessibilityIdentifier = [NSString stringWithFormat:@"wd.shelf.estimate.%ld", (long)index];
    self.progress.textColor = self.move.tintColor = WDAccent(night);
    self.move.hidden = folder || (!movable && !row[@"bookURL"]);
    self.move.accessibilityIdentifier = [NSString stringWithFormat:@"wd.shelf.move.%ld", (long)index];
    self.move.accessibilityLabel = [NSString stringWithFormat:@"移动或删除《%@》", row[@"title"] ?: @""];
    NSMutableArray *actions = [NSMutableArray array];
    if (!folder) [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"抽样预估生词率"
        target:self selector:@selector(estimateFromVoiceOver:)]];
    if (!self.move.hidden) [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"移动或删除书籍"
        target:self selector:@selector(moveFromVoiceOver:)]];
    self.accessibilityCustomActions = actions;
    if (folder) {
        self.titleLine.text = row[@"name"];
        self.author.text = [NSString stringWithFormat:@"%@ 本书", row[@"count"]];
        self.progress.text = @"打开文件夹  ›";
        self.rate.accessibilityLabel = nil;
        [self.rate setTitle:nil forState:UIControlStateNormal];
        self.accessibilityIdentifier = [NSString stringWithFormat:@"wd.shelf.folder.%ld", (long)index];
        self.accessibilityLabel = [NSString stringWithFormat:@"文件夹 %@，%@", self.titleLine.text, self.author.text];
        self.accessibilityHint = @"打开后可重命名或删除文件夹";
    } else {
        self.titleLine.text = row[@"title"];
        NSString *author = [row[@"author"] length] ? row[@"author"] : @"作者不详";
        self.author.text = row[@"bookURL"] ? author : [@"内置示例 · " stringByAppendingString:author];
        NSNumber *chapter = row[@"chapterIndex"], *fraction = row[@"progressFraction"], *rate = row[@"vocabRate"];
        NSString *progress = chapter ? [NSString stringWithFormat:@"第 %lu / %@ 章",
            (unsigned long)chapter.unsignedIntegerValue + 1, row[@"chapterCount"]] :
            [NSString stringWithFormat:@"未读 · 共 %@ 章", row[@"chapterCount"]];
        self.progress.text = fraction ? [progress stringByAppendingFormat:@" · %.0f%%", fraction.doubleValue * 100] : progress;
        NSString *label = rate ? [NSString stringWithFormat:@"上次预估生词率 %.1f%% · 重测", rate.doubleValue * 100] :
            @"抽样预估生词率";
        self.rate.accessibilityLabel = label;
        [self.rate setTitle:label forState:UIControlStateNormal];
        self.accessibilityIdentifier = [NSString stringWithFormat:@"wd.shelf.book.%ld", (long)index];
        self.accessibilityLabel = [NSString stringWithFormat:@"打开《%@》，%@，%@，%@",
            self.titleLine.text, self.author.text, self.progress.text, label];
        self.accessibilityHint = !self.move.hidden ? @"双击阅读，长按可移动或删除" : @"双击阅读";
    }
}
@end

@interface WDBookshelfViewController () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@property (nonatomic, strong) UICollectionView *grid;
@property (nonatomic, strong) UIRefreshControl *pullRefresh;
@property (nonatomic, strong) UILabel *heading, *note;
@property (nonatomic, strong) UIButton *back, *create, *rename, *remove;
@property (nonatomic, copy) NSArray<NSDictionary *> *books, *folders, *rows;
@property (nonatomic, copy) NSDictionary *currentFolder;
@property (nonatomic, copy) NSString *shelfNote;
@property (nonatomic, strong) NSOperationQueue *uiQueryQueue;
@property (nonatomic, strong) NSOperationQueue *importQueue;
@property (nonatomic, strong) NSOperation *estimate;
@property (nonatomic, strong) UIBarButtonItem *refreshButton;
@property (nonatomic) BOOL night, busy, foldersAvailable;
@property (nonatomic) BOOL scanningInbox, rescanRequested, needsCatalogReload;
@property (nonatomic, copy) NSString *importNote;
@end

@implementation WDBookshelfViewController

- (UIButton *)button:(NSString *)title key:(NSString *)key action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.accessibilityLabel = title;
    button.accessibilityIdentifier = [@"wd.shelf." stringByAppendingString:key];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"书架";
    self.automaticallyAdjustsScrollViewInsets = NO;
    self.uiQueryQueue = [[NSOperationQueue alloc] init];
    self.uiQueryQueue.maxConcurrentOperationCount = 1;
    self.uiQueryQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    self.importQueue = [[NSOperationQueue alloc] init];
    self.importQueue.maxConcurrentOperationCount = 1;
    self.importQueue.qualityOfService = NSQualityOfServiceUtility;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(cancelEstimateOnBackground:)
        name:UIApplicationDidEnterBackgroundNotification object:nil];

    UIBarButtonItem *vocab = [[UIBarButtonItem alloc] initWithTitle:@"生词本"
        style:UIBarButtonItemStylePlain target:self action:@selector(showVocabulary)];
    vocab.accessibilityIdentifier = @"wd.shelf.vocab";
    vocab.accessibilityLabel = @"打开生词本";
    UIBarButtonItem *stats = [[UIBarButtonItem alloc] initWithTitle:@"学习统计"
        style:UIBarButtonItemStylePlain target:self action:@selector(showStatistics)];
    stats.accessibilityIdentifier = @"wd.shelf.stats";
    stats.accessibilityLabel = @"打开学习统计";
    self.navigationItem.leftBarButtonItems = @[vocab, stats];
    UIBarButtonItem *settings = [[UIBarButtonItem alloc] initWithTitle:@"⚙︎"
        style:UIBarButtonItemStylePlain target:self action:@selector(showSettings)];
    [settings setTitleTextAttributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:25] } forState:UIControlStateNormal];
    settings.accessibilityIdentifier = @"wd.shelf.settings";
    settings.accessibilityLabel = @"设置";
    self.refreshButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
        target:self action:@selector(refreshInboxAndShelf)];
    self.refreshButton.accessibilityIdentifier = @"wd.shelf.refresh";
    self.refreshButton.accessibilityLabel = @"刷新书架";
    self.navigationItem.rightBarButtonItems = @[settings, self.refreshButton];

    self.heading = [[UILabel alloc] init];
    self.heading.font = [UIFont boldSystemFontOfSize:26];
    self.heading.accessibilityTraits = UIAccessibilityTraitHeader;
    [self.view addSubview:self.heading];
    self.note = [[UILabel alloc] init];
    self.note.font = [UIFont systemFontOfSize:14];
    self.note.numberOfLines = 2;
    self.note.accessibilityIdentifier = @"wd.shelf.status";
    [self.view addSubview:self.note];
    self.back = [self button:@"‹ 书架" key:@"back" action:@selector(returnToShelf)];
    self.back.accessibilityLabel = @"返回书架";
    self.create = [self button:@"＋ 新建文件夹" key:@"create" action:@selector(editFolder)];
    self.rename = [self button:@"重命名" key:@"rename" action:@selector(editFolder)];
    self.remove = [self button:@"删除文件夹" key:@"delete" action:@selector(confirmRemoval)];

    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.minimumLineSpacing = layout.minimumInteritemSpacing = 18;
    layout.sectionInset = UIEdgeInsetsMake(8, 24, 24, 24);
    self.grid = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    self.grid.dataSource = self;
    self.grid.delegate = self;
    self.grid.alwaysBounceVertical = YES;
    self.grid.accessibilityIdentifier = @"wd.shelf";
    self.grid.accessibilityLabel = @"书架";
    [self.grid registerClass:[WDShelfCell class] forCellWithReuseIdentifier:@"card"];
    [self.grid addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)]];
    [self.view addSubview:self.grid];

    // On iOS 9 the scroll view does not yet expose a refreshControl property.
    self.pullRefresh = [[UIRefreshControl alloc] init];
    self.pullRefresh.accessibilityIdentifier = @"wd.shelf.pullRefresh";
    self.pullRefresh.accessibilityLabel = @"下拉刷新书架";
    [self.pullRefresh addTarget:self action:@selector(refreshInboxAndShelf) forControlEvents:UIControlEventValueChanged];
    [self.grid insertSubview:self.pullRefresh atIndex:0];
    [self reloadFolder:nil];
    [self refreshInboxAndShelf];
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    CGFloat top = self.topLayoutGuide.length, width = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height - top - self.bottomLayoutGuide.length;
    CGFloat left = self.currentFolder ? 100 : 24;
    self.back.frame = CGRectMake(16, top + 4, 74, 44);
    self.heading.frame = CGRectMake(left, top + 4, MAX(0, width - left - 200), 44);
    self.note.frame = CGRectMake(24, top + 48, MAX(0, width - 48), 36);
    self.create.frame = CGRectMake(width - 152, top + 4, 132, 44);
    self.rename.frame = CGRectMake(width - 192, top + 4, 70, 44);
    self.remove.frame = CGRectMake(width - 116, top + 4, 100, 44);
    CGRect frame = CGRectMake(0, top + 84, width, MAX(0, height - 84));
    BOOL changed = !CGSizeEqualToSize(frame.size, self.grid.bounds.size);
    self.grid.frame = frame;
    if (changed) [self.grid.collectionViewLayout invalidateLayout];
}

- (CGSize)collectionView:(UICollectionView *)grid layout:(UICollectionViewLayout *)layout
    sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger columns = self.view.bounds.size.width > self.view.bounds.size.height ? 4 : 3;
    return CGSizeMake(MAX(1, floor((grid.bounds.size.width - 48 - (columns - 1) * 18) / columns)), 268);
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.night ? UIStatusBarStyleLightContent : UIStatusBarStyleDefault;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSInteger theme = WDCurrentReaderTheme();
    self.night = (theme == 2);
    self.view.backgroundColor = self.grid.backgroundColor = WDShelfColor(self.night ? 0x111827 : 0xF9FAFB);
    self.view.tintColor = self.pullRefresh.tintColor = WDAccent(self.night);
    self.heading.textColor = WDInk(self.night);
    self.note.textColor = WDSecondary(self.night);
    self.remove.tintColor = WDShelfColor(self.night ? 0xFCA5A5 : 0xB91C1C);
    WDApplyNavigationBarTheme(self.navigationController.navigationBar, theme);
    [self setNeedsStatusBarAppearanceUpdate];
    [self.navigationController setNeedsStatusBarAppearanceUpdate];
    [self.grid reloadData];
    [self refreshShelf];
}

- (void)cancelEstimateOnBackground:(NSNotification *)notification { [self cancelEstimate]; }

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_estimate cancel];
}

- (void)viewWillDisappear:(BOOL)animated {
    [self cancelEstimate];
    [super viewWillDisappear:animated];
}

- (void)setShelfBusy:(BOOL)busy {
    if (busy) [self cancelEstimate];
    self.busy = busy;
    for (UIBarButtonItem *item in self.navigationItem.leftBarButtonItems) item.enabled = !busy;
    for (UIBarButtonItem *item in self.navigationItem.rightBarButtonItems) item.enabled = !busy;
    self.grid.userInteractionEnabled = !busy;
    self.pullRefresh.enabled = !busy;
    self.back.enabled = !busy;
    self.create.enabled = self.rename.enabled = self.remove.enabled = !busy && self.foldersAvailable;
}

- (void)refreshInboxAndShelf {
    self.importNote = nil;
    [self refreshShelf];
    [self scanBookInbox];
}

- (BOOL)enqueueIncomingBookURL:(NSURL *)url {
    if (![WDBookInbox acceptsDocumentURL:url]) return NO;
    [self loadViewIfNeeded];
    [self scheduleBookImport:url];
    return YES;
}

- (void)scanBookInbox {
    if (!self.isViewLoaded) return;
    if (self.scanningInbox) {
        self.rescanRequested = YES;
        return;
    }
    self.scanningInbox = YES;
    [self scheduleBookImport:nil];
}

- (void)scheduleBookImport:(NSURL *)url {
    __weak WDBookshelfViewController *weakSelf = self;
    [self.importQueue addOperationWithBlock:^{
        NSUInteger imported = 0;
        NSString *message = [WDBookInbox processURL:url progress:^(NSString *progress) {
            [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                weakSelf.navigationItem.prompt = progress;
            }];
        } imported:&imported];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            if (!shelf) return;
            if (!url) {
                shelf.scanningInbox = NO;
                if (shelf.rescanRequested) {
                    shelf.rescanRequested = NO;
                    [shelf scanBookInbox];
                }
            }
            shelf.navigationItem.prompt = nil;
            if (message) {
                shelf.shelfNote = shelf.importNote = message;
                shelf.note.text = message;
                if (shelf.navigationController.topViewController == shelf)
                    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
            }
            // A manual refresh or folder write might still be completing.
            if (imported) {
                if (shelf.busy) shelf.needsCatalogReload = YES;
                else [shelf refreshShelf];
            }
        }];
    }];
}

- (void)refreshShelf {
    if (self.busy) return;
    self.needsCatalogReload = NO;
    [self setShelfBusy:YES];
    self.note.text = @"正在整理书架…";
    __weak WDBookshelfViewController *weakSelf = self;
    [self.uiQueryQueue addOperationWithBlock:^{
        NSError *error = nil;
        NSArray *rows = [WDStorage bookCatalogWithError:&error] ?: @[];
        NSArray *folders = [WDStorage shelfFoldersWithError:NULL];
        NSString *note = error.localizedDescription;
        if (!folders) note = @"无法读取文件夹，暂时显示全部书籍。";
        else if (!note && !rows.count) note = @"没有可打开的书，请检查书库后刷新。";
        else if (!note && ![rows.firstObject objectForKey:@"bookURL"]) note = @"暂无本地图书，当前为内置示例。";
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            if (!shelf) return;
            shelf.books = rows;
            shelf.folders = folders ?: @[];
            shelf.foldersAvailable = folders != nil;
            shelf.shelfNote = error ? note : (shelf.importNote ?: note);
            [shelf reloadFolder:shelf.currentFolder[@"folderID"]];
            [shelf.pullRefresh endRefreshing];
            [shelf setShelfBusy:NO];
            if (shelf.needsCatalogReload) [shelf refreshShelf];
        }];
    }];
}

- (void)reloadFolder:(NSString *)folderID {
    [self cancelEstimate];
    NSDictionary *selected = nil;
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    for (NSDictionary *folder in self.folders) {
        NSString *key = folder[@"folderID"];
        counts[key] = @0;
        if ([key isEqualToString:folderID]) selected = folder;
    }
    NSMutableArray *books = [NSMutableArray array];
    for (NSDictionary *book in self.books) {
        NSString *key = book[@"folderID"];
        BOOL filed = key && counts[key];
        if (filed) counts[key] = @([counts[key] unsignedIntegerValue] + 1);
        // A missing, stale or inaccessible folder must never hide a book.
        if (selected ? [key isEqualToString:folderID] : !filed) [books addObject:book];
    }
    NSMutableArray *result = [NSMutableArray array];
    if (!selected) {
        for (NSDictionary *folder in self.folders) {
            NSMutableDictionary *row = [folder mutableCopy];
            row[@"count"] = counts[row[@"folderID"]];
            [result addObject:row];
        }
    }
    [result addObjectsFromArray:books];
    self.rows = result;
    self.currentFolder = selected;
    self.heading.text = selected ? selected[@"name"] : @"我的藏书";
    self.back.hidden = self.rename.hidden = self.remove.hidden = !selected;
    self.create.hidden = selected != nil;
    self.note.text = self.shelfNote ?: (selected && !books.count ?
        @"此文件夹暂无图书，返回书架后长按一本书即可移入。" :
        [NSString stringWithFormat:@"%@ 本书 · 长按书籍可移动或删除",
            @(selected ? books.count : self.books.count)]);
    [self.view setNeedsLayout];
    [self.grid reloadData];
}

- (void)returnToShelf {
    [self reloadFolder:nil];
    self.grid.contentOffset = CGPointZero;
}

- (NSInteger)collectionView:(UICollectionView *)grid numberOfItemsInSection:(NSInteger)section {
    return self.rows.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)grid cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    WDShelfCell *cell = [grid dequeueReusableCellWithReuseIdentifier:@"card" forIndexPath:indexPath];
    [cell display:self.rows[indexPath.item] index:indexPath.item night:self.night movable:self.foldersAvailable];
    [cell.rate addTarget:self action:@selector(estimateButton:) forControlEvents:UIControlEventTouchUpInside];
    [cell.move addTarget:self action:@selector(moveButton:) forControlEvents:UIControlEventTouchUpInside];
    return cell;
}

- (void)collectionView:(UICollectionView *)grid didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [grid deselectItemAtIndexPath:indexPath animated:YES];
    if (self.busy || self.navigationController.topViewController != self || self.presentedViewController ||
        (NSUInteger)indexPath.item >= self.rows.count) return;
    NSDictionary *book = self.rows[indexPath.item];
    if (!book[@"bookID"]) {
        [self reloadFolder:book[@"folderID"]];
        self.grid.contentOffset = CGPointZero;
        return;
    }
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

- (void)performFolderChange:(BOOL (^)(NSError **))change {
    if (self.busy || !self.foldersAvailable) return;
    [self setShelfBusy:YES];
    __weak WDBookshelfViewController *weakSelf = self;
    [self.uiQueryQueue addOperationWithBlock:^{
        NSError *error = nil;
        BOOL success = change(&error);
        NSString *message = error.localizedDescription ?: @"请刷新书架后重试。";
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            [shelf setShelfBusy:NO];
            [shelf refreshShelf];
            if (!success) [shelf showNotice:@"未能更新书架" message:message];
        }];
    }];
}

- (void)editFolder {
    if (self.busy || self.presentedViewController) return;
    NSString *key = self.currentFolder[@"folderID"], *name = self.currentFolder[@"name"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:key ? @"重命名文件夹" : @"新建文件夹"
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = field.accessibilityLabel = @"文件夹名称";
        field.accessibilityIdentifier = @"wd.shelf.folderName";
        field.text = name;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak WDBookshelfViewController *weakSelf = self;
    __weak UITextField *field = alert.textFields.firstObject;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *value = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [weakSelf performFolderChange:^BOOL(NSError **error) {
            return key ? [WDStorage renameFolderID:key name:value error:error] :
                         [WDStorage createFolderNamed:value error:error];
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmRemoval {
    if (self.busy || !self.currentFolder || self.presentedViewController) return;
    NSString *key = self.currentFolder[@"folderID"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:
        [NSString stringWithFormat:@"删除“%@”？", self.currentFolder[@"name"]]
        message:@"书籍将移回书架，阅读记录不受影响。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak WDBookshelfViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除文件夹" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            [weakSelf performFolderChange:^BOOL(NSError **error) {
                return [WDStorage deleteFolderID:key error:error];
            }];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)longPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan)
        [self offerMoveAtPoint:[gesture locationInView:self.grid]];
}

- (void)cancelEstimate {
    if (!self.estimate) return;
    [self.estimate cancel];
    self.estimate = nil;
    self.note.text = self.shelfNote;
}

- (void)estimateButton:(UIButton *)sender {
    if (self.busy || self.presentedViewController || self.navigationController.topViewController != self) return;
    CGPoint center = CGPointMake(CGRectGetMidX(sender.bounds), CGRectGetMidY(sender.bounds));
    NSIndexPath *index = [self.grid indexPathForItemAtPoint:[sender convertPoint:center toView:self.grid]];
    if (!index || (NSUInteger)index.item >= self.rows.count) return;
    NSDictionary *book = self.rows[index.item];
    NSString *bookID = book[@"bookID"];
    if (!bookID) return;
    [self cancelEstimate];
    self.note.text = [NSString stringWithFormat:@"正在抽样《%@》，离开书架将取消…", book[@"title"]];
    __weak WDBookshelfViewController *weakSelf = self;
    NSBlockOperation *job = [[NSBlockOperation alloc] init];
    __weak NSOperation *weakJob = job;
    [job addExecutionBlock:^{
        NSError *error = nil;
        NSDictionary *result = [WDStorage estimateBookID:bookID bookURL:book[@"bookURL"]
            cancelled:^BOOL{ return !weakJob || weakJob.isCancelled; } error:&error];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            WDBookshelfViewController *shelf = weakSelf;
            if (!shelf.estimate || shelf.estimate != weakJob) return;
            shelf.estimate = nil;
            NSString *note = error.localizedDescription ?: @"无法估算生词率，请刷新后重试。";
            if (result) {
                // Do not retain a reused cell or assume its old grid position.
                NSMutableArray *books = [shelf.books mutableCopy];
                NSUInteger position = [books indexOfObjectIdenticalTo:book];
                if (position == NSNotFound) { [shelf refreshShelf]; return; }
                NSMutableDictionary *row = [book mutableCopy];
                row[@"vocabRate"] = result[@"vocabRate"];
                books[position] = [row copy];
                shelf.books = books;
                [shelf reloadFolder:shelf.currentFolder[@"folderID"]];
                NSString *rule = [result[@"level"] integerValue] ?
                    [NSString stringWithFormat:@"未评且超出 %@ 或无词频", result[@"level"]] :
                    [NSString stringWithFormat:@"门槛为全部，按 %@ 基准并排除基础功能词", result[@"threshold"] ?: @2000];
                note = [NSString stringWithFormat:@"抽样 %@ 词次，预估生词 %@ 次。计入 1–4 级、%@；不计 5/w/i。",
                    result[@"total"], result[@"candidates"], rule];
            }
            shelf.note.text = note;
            UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, note);
        }];
    }];
    self.estimate = job;
    [self.importQueue addOperation:job];
}

- (void)moveButton:(UIButton *)sender {
    [self offerMoveAtPoint:[sender convertPoint:CGPointMake(27, 22) toView:self.grid]];
}

- (void)confirmDeleteBook:(NSDictionary *)book {
    if (self.busy || self.presentedViewController || !book[@"bookID"] || !book[@"bookURL"]) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:
        [NSString stringWithFormat:@"删除《%@》？", book[@"title"]]
        message:@"将移除书库文件，已学词条与复习记录保留。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak WDBookshelfViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除书籍" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            WDBookshelfViewController *shelf = weakSelf;
            if (!shelf || shelf.busy) return;
            [shelf setShelfBusy:YES];
            NSString *bookID = book[@"bookID"];
            NSURL *bookURL = book[@"bookURL"];
            [shelf.uiQueryQueue addOperationWithBlock:^{
                NSError *error = nil;
                BOOL success = [WDStorage deleteBookID:bookID bookURL:bookURL error:&error];
                NSString *message = error.localizedDescription ?: @"未能删除书籍，请刷新书架后重试。";
                [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                    WDBookshelfViewController *owner = weakSelf;
                    if (!owner) return;
                    [owner setShelfBusy:NO];
                    [owner refreshShelf];
                    if (!success) [owner showNotice:@"未能删除书籍" message:message];
                }];
            }];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)offerMoveAtPoint:(CGPoint)point {
    if (self.busy || self.presentedViewController ||
        self.navigationController.topViewController != self) return;
    NSIndexPath *index = [self.grid indexPathForItemAtPoint:point];
    if (!index || (NSUInteger)index.item >= self.rows.count) return;
    NSDictionary *book = self.rows[index.item];
    if (!book[@"bookID"]) return;
    if (!book[@"bookURL"]) {
        [self showNotice:@"内置示例书无法移动或删除"
                 message:@"内置示例书没有独立文件，无法移入书架子目录或删除。请先导入本地书籍后再管理。"];
        return;
    }
    BOOL canMove = self.foldersAvailable && (self.folders.count || self.currentFolder);
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:
        [NSString stringWithFormat:@"%@《%@》", canMove ? @"管理" : @"", book[@"title"]]
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak WDBookshelfViewController *weakSelf = self;
    if (canMove) {
        void (^addDestination)(NSString *, NSString *) = ^(NSString *title, NSString *key) {
            [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                [weakSelf performFolderChange:^BOOL(NSError **error) {
                    return [WDStorage moveBookID:book[@"bookID"] bookURL:book[@"bookURL"] toFolderID:key error:error];
                }];
            }]];
        };
        if (self.currentFolder) addDestination(@"移回书架", nil);
        for (NSDictionary *folder in self.folders) {
            if (![folder[@"folderID"] isEqualToString:self.currentFolder[@"folderID"]])
                addDestination([@"移入 · " stringByAppendingString:folder[@"name"]], folder[@"folderID"]);
        }
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"删除书籍" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            [weakSelf confirmDeleteBook:book];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.grid;
    sheet.popoverPresentationController.sourceRect = CGRectMake(point.x, point.y, 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showStatistics {
    if (self.busy || self.presentedViewController || self.navigationController.topViewController != self) return;
    WDStatsViewController *stats = [[WDStatsViewController alloc] initWithCatalogQueue:self.uiQueryQueue];
    [self.navigationController pushViewController:stats animated:YES];
}

- (void)showSettings {
    if (self.busy || self.presentedViewController || self.navigationController.topViewController != self) return;
    __weak WDBookshelfViewController *weakSelf = self;
    WDSettingsViewController *settings = [[WDSettingsViewController alloc]
        initWithCatalogQueue:self.uiQueryQueue onLibraryChanged:^{ [weakSelf refreshShelf]; }];
    [self.navigationController pushViewController:settings animated:YES];
}

@end
