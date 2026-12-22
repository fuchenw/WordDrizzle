# N03 [P0]：词频与词典彻底解耦（iOS 原生端支持独立词频 JSON 文件）

- **优先级**：P0（解决切换无词频词典后词频高亮/门槛全面失效的架构短板）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDSettingsViewController.m`、`ios9-native/Sources/WDWiFiTransferServer.m`、`ios9-native/Sources/WDWiFiTransferInbox.m`、`docs/specs/cross-platform-schema-v1.md`（或新规范文档）

## 1. 现状根因分析

- **Web 版**：词频独立存放在 `public/data/coca20000.json`，与 StarDict 详查词典完全解耦。
- **iOS 9 原生版现状**：`freq_rank` 绑定在 `WDDI` 词典 SQLite 与书内 `dictionary` 表中（`WDStorage.m` 的 `summaryForWord:` 与 `estimateBookID:` 仅从词典库读 `freq_rank`）。
- **直接痛点**：一旦用户切换为不自带词频标注的 MDX 词典（例如牛津、朗文、韦氏等纯英英/英汉词典），所有单词的 `freq_rank` 变为 `NULL`，导致**词频底色高亮、词频门槛过滤（2k+/5k+/9k+/15k+）、查词卡词频徽章、单书生词率体检全部失效**。

## 2. 改造方案

### 2.1 独立词频文件约定与多格式兼容
- **沙盒路径**：`Documents/WordDrizzle/frequency.json`（可选文件，最大 32 MiB，与 Web 版 `coca20000.json` 理念对齐）。
- **兼容的 JSON 格式**（全部支持，减少用户转换成本）：
  1. **Web 版原生格式（`coca20000.json`）**：`{"word": {"lemma": "word", "level": 0..4, "definition": "..."}}`（若仅含 `level` 不含精确 `rank`，按层级映射代表排名或直接提供 `freq_band`：`0→1000`, `1→3500`, `2→7000`, `3→12000`, `4→20000`；若含 `rank`/`freq_rank` 则优先使用精确排名）；
  2. **精简键值排名格式**：`{"river": 1450, "abandon": 2810}`（与 `prepare-native-db.mjs --frequency` 格式一致）；
  3. **数组格式**：`[{"headword": "dogs", "lemma": "dog", "freq_rank": 950}]`。

### 2.2 内存只读词频索引（比 SQLite 更快且零卡顿）
- 在 `WDStorage` 内部（或独立组件）加载 `Documents/WordDrizzle/frequency.json`：
  - 使用 `lstat` + `O_NOFOLLOW` + 大小上限（32 MiB）安全校验；
  - 按文件 `(dev, ino, size, mtime)` 做缓存失效检测，解析后缓存在内存 `NSDictionary<NSString *, NSNumber *> *`（20k–60k 词条仅占 ~2–4 MiB RAM，O(1) 哈希查询，滚动零 SQLite 开销）；
  - 若 `coca20000.json` 同时自带 `definition`，在**未安装任何外部词典**时还可选作为极简行间释义兜底（有外部行间词典时仍由外部词典提供释义）。
- **词频查询统一入口**：`+ (NSNumber * _Nullable)frequencyRankForWord:(NSString *)word`（内部按 `WDWordKey` 精确查 + `WDHeadwords` 原形回退）：
  - **优先级**：独立 `frequency.json` > 行间词典 `freq_rank` > 书内词典 `freq_rank`；
  - 当存在 `frequency.json` 时，即使用户选用的 MDX 词典完全没有 `freq_rank`，以下全部模块照常工作：
    1. `WDReaderViewController` 滚动装饰（词频底色 0–4 档 + 词频门槛过滤）；
    2. `WDReaderViewController` 查词卡顶部词频徽章显示（`#1450` 或 `Level 1 (2k–5k)`）；
    3. `WDStorage estimateBookID:` 单书生词率体检。

### 2.3 Wi-Fi 传书与设置页可见性
- **Wi-Fi 传书直传支持**（`WDWiFiTransferServer.m` / `WDWiFiTransferInbox.m`）：
  - 允许直接上传 `frequency.json` 或 `coca20000.json`（上限 32 MiB），自动校验 JSON 结构有效性后原子替换写入 `Documents/WordDrizzle/frequency.json`（覆盖旧词频表需二次确认或明确提示，绝不触碰 `user_state.sqlite`）；
- **设置页状态展示**（`WDSettingsViewController.m`）：
  - 在「词典」或独立「词频表」区域展示当前词频来源状态（例如：`独立词频表已加载 · 20,000 词（frequency.json）` 或 `未安装独立词频表，当前回退使用词典自带词频`），支持一键重新扫描或移除独立词频表。

## 3. 边界条件与约束

- 严格遵循 `lstat` 防符号链接、拒绝非法 JSON / 超大文件（> 32 MiB）导致 2 GB 设备 OOM。
- 无 `frequency.json` 时行为 100% 平滑回退到词典自带 `freq_rank`，不破坏既有开箱体验。
- 词频查询在后台/主线程均须线程安全（解析完成后替换不可变 `NSDictionary` 引用）。

## 4. 验收标准

- [ ] 放入 Web 版 `coca20000.json`（改名或通过 Wi-Fi 上传为 `frequency.json`）后，即使挂载无词频的纯 MDX 词典，正文词频高亮、门槛过滤、查词卡词频显示与书架生词率体检全部正常工作。
- [ ] 同样兼容 `{"word": rank}` 与 `[{"headword": ..., "freq_rank": ...}]` 两种格式。
- [ ] 设置页清晰展示独立词频表加载状态与词条数。
- [ ] 通过 `smoke-guard.mjs` 与 `audit-ios9-deb.mjs --source-only`。
