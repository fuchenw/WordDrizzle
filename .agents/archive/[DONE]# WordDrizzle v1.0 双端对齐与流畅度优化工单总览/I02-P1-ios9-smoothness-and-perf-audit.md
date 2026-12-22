# I02 [P1]：iOS 9 整体流畅度排查与 3 项热路径性能优化（含后台传书队列防中断）

- **优先级**：P1（消除 A8X / iOS 9 真机阅读、标词、生词本展开与批量传书时的掉帧和中断问题）
- **目标分支**：`ios9-native`
- **前置依赖**：`S03`、`I01`
- **状态**：TODO
- **目标文件**：`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDVocabViewController.m`、`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDSettingsViewController.m`、`ios9-native/Sources/WDWiFiTransferInbox.m`

## 1. 源码核查定位的性能与流畅度痛点

1. **阅读器标词后清空全章词典缓存并整屏重扫（`WDReaderViewController.m` L2028–2031）**：
   - 每次评完一个词就执行 `[self.summaries removeAllObjects]` 并传 `matchingKey:nil` 触发整屏所有词重新走 `summaryForWord:` + `ratingForWord:` + 短语重算，在快速连续标词时主线程抖动明显。
2. **生词本点词展开在主线程同步查大词典 + 整表 `reloadData`（`WDVocabViewController.m` L874–879）**：
   - 点击某一行展开详义时，在主线程调用 `[self dictionaryForBook:...]`（可能同步 `sqlite3_open_v2`）与 `[storage definitionsForWord:key]`（对 5 本大型牛津 `.sqlite` 同步查词 + HTML 富文本解析），再调用全表 `[tableView reloadData]`，大生词本下明显掉帧。
3. **阅读器短语与词典查表热路径二次冗余（`WDStorage.m` / `WDReaderViewController.m`）**：
   - `I01` 引入任意长度短语后，需核查快速惯性滚动（`scrollViewDidScroll:` / `queueDecoration`）时的装饰节流、`summaries` 缓存命中率与 `WDGlossLayoutManager` 重绘范围；
   - 查词/切换词典标签时，避免对同一大词典重复 `lstat` 校验与重复解析同一条 HTML 详义。
4. **顺带修复真机已暴露的 Wi-Fi 批量传书体验痛点（`WDSettingsViewController.m` L541–544）**：
   - 当前离开设置页会立刻 `stopTransfers:` 并中断后台串行队列里正在转库的第 2 本 EPUB，导致传 2 本只看到 1 本。

## 2. 优化方案

### 2.1 阅读器标词精确局部更新（`WDReaderViewController.m`）
- 标单个词（`lookupWordCount == 1`）后：
  - 不再 `[self.summaries removeAllObjects]`；仅精准移除 `self.summaries` 中**原词与共享同一规范词根的缓存项**（遍历 `self.summaries.allKeys` 中命中该词根的少数 key，保留其余 99% 无关词的简释/词频缓存）；
  - 调用 `decorateViewport:YES matchingKey:` 仅重绘视口内命中的目标词及其同词根屈折词，跳过无关词与短语表全量重建。
- 标短语（`lookupWordCount > 1`）后：
  - 仅增量刷新 `WDStorage` 内存短语首词索引，并只重算当前视口 `phraseHighlights`，保留所有单词的 `summaries` 缓存。
- 滚动装饰节流：快速惯性滑动（`decelerating` 速度较高）时合并 `queueDecoration` 调度，停稳或进入未准备视口边界时立即补绘。

### 2.2 生词本异步详义加载与单行刷新（`WDVocabViewController.m`）
- 点击 Cell 展开详义时：
  - 先立即在主线程展开占位态（如“正在查词…”），仅刷新涉及的旧展开行与新展开行（`reloadRowsAtIndexPaths:withRowAnimation:UITableViewRowAnimationAutomatic`），不再整表 `reloadData`；
  - 在后台串行队列异步查询 `definitionsForWord:` 并构建 `WDStyledDefinition` 富文本（带递增 `expandGeneration` 防快速连点错行），完成后回主线程更新并局部刷新该行高度；
  - 增加轻量 `NSCache`（上限 32 条）缓存最近展开的详义结果，反复点开同一词 0ms 瞬开。

### 2.3 词典查询缓存与 Wi-Fi 后台转库保护
- 在 `WDStorage` 的查词热路径核查并确保 `ratingForWord:` 复用预编译 `sqlite3_stmt`、`definitionsForWord:` 复用 `WDDetailConnection` 连接池且不反复重载未变更的词典列表。
- `WDSettingsViewController.m` 离开设置页时：仅停止新的 HTTP 监听端口（避免后台长期开端口），**不再粗暴取消已接收完成、正在后台转库入书架的上传任务**；转库失败时保留错误提示供用户查看。

## 3. 验收标准

- [ ] 阅读器内连续快速标 10 个词，不再清空全章 `summaries` 缓存，通过 `WD_NATIVE_BENCH=1` 对比标词耗时显著下降且无滚动跳动。
- [ ] 生词本拥有 500+ 词条并挂载多本大型牛津词典时，点击任意行展开详义无主线程卡顿，快速连点不同行无串行/闪烁，二次展开瞬开。
- [ ] 连续通过 Wi-Fi 上传 2 本 EPUB 后切回书架，两本书均可完整入库不丢失。
- [ ] 通过 `node scripts/smoke-guard.mjs`、`node scripts/audit-ios9-deb.mjs --source-only` 及云端 ARM64 `.deb` 编译审计（零 iOS 10+ API、零 `@try/@catch`）。
