# T05 [P1]：SQLite 查询热路径优化、词典缓存刷新与后台队列解耦

- **优先级**：P1（iPad Air 2 滚动/查词 60fps 流畅度与后台并发响应）
- **状态**：DONE
- **目标文件**：`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDBookshelfViewController.m`、`ios9-native/Sources/WDSettingsViewController.m`、`ios9-native/Sources/WDStatsViewController.m`、`ios9-native/Sources/WDVocabViewController.m`

## 1. 问题描述与源码依据

1. **`_dictionaryFiles` 缓存永不刷新**（`WDStorage.m` L1780–1783, L1794, L1822）：
   - `WDStorage` 实例仅在首次调用时扫描一次 `_dictionaryFiles`。`briefChanged:` 仅置 `self.briefResolved = NO`，未清空 `_dictionaryFiles`；通过 Wi-Fi 新上传或删除词典后，已打开的阅读器或生词本缓存句柄无法感知新词典。
2. **主线程滚动与点词存在重复 SQLite Prepare/Open 开销**（`WDStorage.m` L1799–1809, L1835–1848）：
   - `ratingForWord:` 在阅读器主线程滚动装饰时对每个未缓存词均执行一次 `sqlite3_prepare_v2` + `sqlite3_step` + `sqlite3_finalize`（而 `summaryForWord:` 已复用了 `_sharedBrief` / `_bookBrief` 预编译语句）。
   - `definitionsForWord:` 每次点词对所有选中的详查词典重新执行 `lstat` + `sqlite3_open_v2` + `PRAGMA application_id/user_version` + `table_info` + `sqlite3_close`。
   - `WDVocabViewController.m`（L371–381）在 `cellForRowAtIndexPath:` 滚动主线程中同步打开 `WDStorage` 句柄并执行 `summaryForWord:`。
3. **`ratingsForPhraseKeys:` 无短语批次空跑全 NULL 查询**（`WDStorage.m` L1864–1878）：
   - 当某 128 词批次内没有任何含空格键时，仍执行一次绑定全 NULL 的 `SELECT ... WHERE word_key IN (NULL, ...)`。
4. **全局共享串行 `catalogQueue` 导致收件箱批导入阻塞设置页与统计页**（`WDBookshelfViewController.m` L248–249, L398; `WDSettingsViewController.m` L210）：
   - 收件箱单次最多串行解析 16 本 EPUB，期间点击「学习统计」或「设置页加载词典列表」均被长时间卡在队尾。
5. **词典上传校验强度评估**（`WDStorage.m` L1256–1262）：
   - `validateWiFiDictionaryAtURL:` 仅用 `EXISTS` 确认至少有 1 行合法数据（设计上为避免全表扫描阻塞），需在代码注释明确其与 `WDLookup` 逐行防线的分工，并增加抽样/首尾行校验。

## 2. 改造方案

1. **词典目录变更广播与缓存失效**：
   - 新增 `WDDictionaryCatalogChangedNotification`（或在 Wi-Fi 词典入库、`setBriefDictionaryID:` / `setDetailDictionaryIDs:` 时广播）；`WDStorage` 收到后清空 `_dictionaryFiles`、关闭并重置 `_briefDB` 与详查句柄缓存。
2. **预编译语句复用与短语空批剪枝**：
   - 在 `WDStorage` 实例中缓存 `_ratingStmt`（`SELECT rating FROM vocab WHERE word_key=?1`），并在 `dealloc` 统一 `sqlite3_finalize`；
   - `ratingsForPhraseKeys:` 先过滤出有效含空格短语数组再分批查询，空批次直接返回 `@{}`；
   - 对 `definitionsForWord:` 可保留短生命周期（如最近一次点词后延迟关闭或在 `dealloc`/内存警告时释放）的只读详查连接池（上限如 3 个），显著降低多词典点词延迟。
3. **读写队列分级解耦**：
   - 区分 `importQueue`（低优先级，专门承载收件箱批量导书、单书生词率抽样）与 `uiQueryQueue`（高优先级，承载书架目录刷新、统计只读快照、词典目录扫描），互不阻塞；仅在写库变更后通过轻量回调触发书架刷新。
4. **生词本简释异步/预热加载**：
   - `WDVocabViewController` 在 `loadRowsUpdatingWord:` 的后台线程顺带预取或分页批量查询可见词条的 `brief_zh` 存入内存字典，避免在 `cellForRowAtIndexPath:` 主线程同步打开 SQLite。

## 3. 验收标准

- [ ] Wi-Fi 新上传词典后，无需杀进程即可在设置页与阅读器即时生效。
- [ ] `ratingForWord:` 复用预编译 `sqlite3_stmt`；`ratingsForPhraseKeys:` 跳过无空格空批。
- [ ] 收件箱导入大体积 EPUB 期间，打开「设置页」与「学习统计」可在 200ms 内完成界面渲染不卡死。
- [ ] `WDVocabViewController` 快速滚动 500+ 生词条目时不产生主线程 SQLite `open` 调用。
- [ ] 通过 `smoke-guard.mjs`、`audit-ios9-deb.mjs --source-only` 与云端编译审计。
