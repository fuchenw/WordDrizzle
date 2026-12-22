# I01 [P0]：iOS 9 长按自由划词任意长度短语高亮、自动复制与入生词本

- **优先级**：P0（iOS 9 端明确刚需，与 PC Web 统一实现“任意长度划词进生词本”）
- **目标分支**：`ios9-native`
- **前置依赖**：`S02`
- **状态**：TODO
- **目标文件**：`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDTextLayout.h/.m`、`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDVocabViewController.m`

## 1. 现状限制与交互目标

1. **现状限制**：
   - `WDReaderViewController.m` L298 禁用系统选择（`reader.selectable = NO`），仅支持点词后按卡片底部 `← 扩词` / `扩词 →`，且 `WDMaxPhraseWords = 5` 硬上限（L31），无法自由拖动选择任意长度短语/表达。
   - 现有 `phraseMatches:ranges:`（L1754）按 `2..WDMaxPhraseWords` 枚举全部 n-gram 查 SQLite，无法扩展到任意长度（如 6–20 词的习语/固定搭配/长表达）。
2. **目标体验**：
   - **零手势冲突**：普通轻点仍是秒查单词、15% 边缘仍是翻页、上下滑动仍是流畅滚动；
   - **长按拖动自由划词**：在正文任意词上长按约 `0.35s` 进入划词态（视觉高亮反馈），手指拖动实时按词边界/字符范围吸附扩展选区（支持跨行、反向拖动、拖到屏幕上下边缘自动平滑微滚）；
   - **松手即用**：松手瞬间自动将选中原文复制到系统剪贴板（`[UIPasteboard generalPasteboard].string = ...`）并给出轻提示，同时弹出查词/评级卡，可一键评 `1–5/w/i` 直接持久化进 `user_state.sqlite` 的 `vocab` 表（带来源书名 `book_title` 与完整所在句 `context_sentence`）；
   - **全书高亮复现 & 跨端同步**：评完级后，该短语不仅当下高亮，在生词本、Anki CSV 与 JSON v2 同步中全部可见，且正文中再次出现同一短语自动高亮。

## 2. 核心技术方案

### 2.1 长按拖选状态机（`WDReaderViewController.m` + `WDTextLayout.h/.m`）
- 在 `self.reader` 上新增 `UILongPressGestureRecognizer`（`minimumPressDuration = 0.35`，`allowableMovement = 12`，通过 `gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:` 与 `tap`/`pan` 明确互斥，长按一旦 `Began` 即临时锁定 `reader.scrollEnabled = NO`，`Ended/Cancelled/Failed` 立即恢复）。
- 在 `WDTextLayout` 新增触点定位辅助方法：
  - `characterIndexClosestToPoint:inTextView:`（比严格墨迹框略宽松，手指在行间或词缝滑动时仍平滑吸附到最近词边界，绝不乱跳）；
  - `normalizedPhraseKeyForRange:`（提取选区原文，合并连续空白为单空格、转小写 NFC，用于稳定匹配与落库 `word_key`；保留原始大小写文本用于自动复制剪贴板）。
- 选区长度与安全边界：
  - 支持任意词数（不再受 5 词限制），仅设防误拖保护上限（如 UTF-16 长度 ≤ 512 字符、不允许跨章节/包含 NUL 字节），且避免拆分 UTF-16 代理对。
- 实时视觉反馈：
  - 拖动过程中使用临时选区背景色（高对比半透明高亮层，不破坏正文已有的底色属性）实时绘制选中范围；
  - 手指靠近阅读器顶部/底部 44pt 热区时通过轻量 `CADisplayLink` 自动慢速滚动视口，支持跨屏划选长表达。
- 松手处理：
  - 若选区有效：写入 `[UIPasteboard generalPasteboard].string`（主线程同步、仅写入纯文本），显示“已复制”轻提示，打开查词卡显示选中文本、多词典精确命中（若词典有该短语词条则展示详义，否则展示“短语已选中，可直接评级收藏”）、保留 `← 扩词` / `扩词 →` 微调能力（微调也解除 5 词限制）。

### 2.2 任意长度短语的正文高亮匹配引擎（替代 `2..5` 暴力 n-gram）
- 在 `WDStorage` 中维护一份内存缓存的**已评级短语首词索引**（`NSDictionary<NSString *, NSArray<NSDictionary *> *> *`，键为短语首个规范词，值为按长度降序排列的 `{key, tokens, rating}` 列表；仅在 `vocab` 中存在含空格短语时构建，评级变动或同步后增量刷新）：
  - 滚动渲染视口时，对视口内每个词先做 **O(1) 哈希查首词索引**；99% 的普通单词直接跳过，**零 SQLite 查询**；
  - 仅当某词命中首词索引时，按长度降序顺次比对后续词（兼容原文内部标点/换行空白归一化），最长匹配优先、不重叠覆盖；
  - 时间复杂度从原 `O(N * maxLen)` + SQLite 批量查询降至近乎 `O(N)` 内存查表，无论短语是 2 词还是 20 词都不掉帧。

### 2.3 生词本与查词卡长短语排版适配（`WDVocabViewController.m` / `WDReaderViewController.m`）
- 查词卡标题（`lookupWord`）支持长短语自动多行折行（`numberOfLines = 0` 或 2–3 行自适应高度），不截断或撑爆顶部工具栏；
- 生词本列表 Cell 标题支持长短语自动换行（动态行高适配），避免 iOS 9 上单行 `...` 截断导致看不全短语。

## 3. 验收标准

- [ ] 长按正文约 0.35s 拖动可自由选中 2 词、6 词、15 词甚至整句（≤512 字符），支持跨行与反向拖动，松手不误触发翻页或单点查词。
- [ ] 松手后剪贴板自动包含选中短语原文，并弹出查词卡；评 `1–5/w/i` 后即时持久化高亮并写入 `user_state.sqlite` 的 `vocab` 表（含 `book_title` 与完整原句）。
- [ ] 杀进程重启或翻页回来后，已评级的任意长度短语高亮准确恢复，且生词本、7 列 Anki CSV、JSON v2 同步均正常显示该短语。
- [ ] 不引入任何 iOS 10+ API 与 `@try/@catch`，通过 `node scripts/smoke-guard.mjs` 与 `node scripts/audit-ios9-deb.mjs --source-only`。
