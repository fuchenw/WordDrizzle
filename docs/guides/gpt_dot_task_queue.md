# GPT Dot (`@狗蛋`) 跨轮任务队列与自动化契约 · 原生 iOS 9 App 专线 (`v3.0 / v0.6.0`)

> 本文件仅用于 **`ios9-native` 分支（iOS 9.0 原生 Objective-C / UIKit / TextKit / SQLite App）** 的单 PR 连续无人值守自动接力。
> - **前序基线**：第一阶段（v0.1：`N1–N5`, `C1–C2`, PR #5）与第二阶段（v0.2：`U1–U8`, PR #6）已全部落地合入 `e94a8f7`（Tag `v0.5.0-ios9-native-v02`）并经主人 iPad Air 2 真机验收通过。
> - **本轮开启第三阶段（v0.6.0：`V1 → V10` 全自动直通，终局实机闸门 `V_N6`）**，聚焦四大主线：**① Web 视觉对齐与网格书架/文件夹/完整设置页**、**② 原生直导 EPUB（含图文）/HTML/MD**、**③ 多词典双轨切换与 Windows 端 MDX 转库**、**④ 学习进度可视化与阅读全链路增强（Wi-Fi 传书、离线发音、顽固词、全文检索、生词率体检）**。
> - 背景与数据契约见 [docs/WordDrizzle-Execution-Plan.md](../WordDrizzle-Execution-Plan.md) 与 [docs/specs/cross-platform-schema-v1.md](../specs/cross-platform-schema-v1.md)。

---

## 0. 全局战略、预算与双闸门

### 0.1 战略聚焦（v0.6.0 四大主题）
1. **视觉与交互全面对齐 Web 版**：
   - 首页保持「单书架顶部按钮」布局：左上「生词本 + 学习统计」，右上「刷新 + 设置齿轮」；原「导入同步」入口收进设置页。
   - 书架升级为响应式卡片网格（`UICollectionView`，白卡圆角边框 + 浅灰底，夜间自适应），支持文件夹管理与书籍封面展示。
   - 新增独立设置页 `WDSettingsViewController`，全面对齐 `components/Settings.tsx`（词频门槛、三开关、译文字号与颜色、双调色板含自定义编辑、词书同步、多词典选择）。
2. **原生直导与图文阅读（限定 EPUB / HTML / MD）**：
   - 不包含 MOBI/AZW3/FB2/PDF 转换（由用户自行用 Calibre 转换）。
   - iPad 端支持直接导入 `EPUB`（含带图与封面提取）、`HTML`、`MD`，后台统一落盘为标准 `books/<book_id>.sqlite`。
   - 带图阅读严格采用 `ImageIO` 降采样 + LRU 缓存防 2GB 内存 OOM，点击插图支持独立缩放预览。
3. **多词典双轨体系与 MDX 预处理**：
   - Windows 端 `scripts/prepare-native-db.mjs` 新增 MDX 转 `dictionaries/<name>.sqlite`。
   - iPad 端支持多词典管理，分离「行间极简词典（单选，保 60fps）」与「点击详查词典（多选 + 排序，查词卡内切换）」。
4. **学习可视化与 6 项阅读增强**：
   - 学习进度页：纯 `CoreGraphics` + `CAShapeLayer` 矢量自绘（KPI 概览、词汇掌握变化堆叠面积图、评级环形图、12 周阅读热力图）。
   - 6 项增强：内置局域网 Wi-Fi 传书/传词典、离线单词/原句发音（`AVSpeechSynthesizer`）、单书预估生词率体检、查词频次与顽固词排序、书内全文检索与书签、同步协议平滑升级 JSON v2（100% 向下兼容 v1）。

### 0.2 闸门与直通策略
1. **过夜直通模式（最高效率，不设中途停工关口）**：
   - **`V1 → V10` 全程连续自动推进**；仅在同棒连续失败 2 次触发 `GEMINI_RESCUE_NEEDED` 时才自动挂起。
2. **`[BLOCKED_BY_OWNER]`（终局硬锁，仅人类主人可解锁）**：
   - **`V_N6` 为终局人工实机验收闸门**：等待主人下载最新 `.deb` 核对 SHA-256 并在 iPad Air 2 上安装实测 v0.6.0 全部功能。

### 0.3 本地 Codex 预算（纯云端推进，预算锁死为 0）
```yaml
track_mode: cloud_only
codex_budget:
  max_local_calls: 0
  max_local_tokens: 0
  max_step_minutes: 0
  max_same_step_retries: 3
rescue_policy: gemini_first
allow_runner_push_feat: false
```

---

## 1. 单 PR 连续自动接力与安全刹车铁律

1. **单 PR 连续滚动推进**：
   - 基于 `origin/ios9-native`（`e94a8f7`）维护唯一工作分支 `feat/worddrizzle-ios9-v06-upgrade` 及唯一一个指向 `ios9-native` 的 Draft PR。
   - 严格按 `V1 → V2 → V3 → V4 → V5 → V6 → V7 → V8 → V9 → V10 → V_N6` 顺序直通推进，**不要做完一棒就停工等人类传话**。
   - **每次推送前**跑通全套云端前置校验与离线回归：
     `node scripts/smoke-guard.mjs && node scripts/audit-ios9-deb.mjs --source-only --report /tmp/ios9-audit.md && npm run typecheck && npm test && npm run test:sqlite && npm run build && npm run build:ipad && BROWSER_CHANNEL=bundled npm run test:ipad`
   - 仅向 `feat/worddrizzle-ios9-v06-upgrade` 推送。提交后按 §2 发蓝卡并在末尾单独一行发送 `/smoke` 触发验收。
   - 在 `V10` 收口棒次必须核对 `ios9-native.yml` 的 `source-only` 与 `package` 均成功、五项二进制审计全过且 `.deb` 产物已上传。

2. **以下情况发黄色卡片（全文严禁出现 `/smoke`）**：
   - `V1–V10` 全部 `[DONE]` 且末次 `ios9-native.yml` + 回归通过，触及 `V_N6 [BLOCKED_BY_OWNER]`，收工交卷；
   - 触发主策划救援、同一棒因同一根本原因连续失败达到 3 次、或触及红线阻塞。

3. **工程红线与避坑铁律（必读）**：
   - **严禁推送 `main` / `ipad-ios9` / `ios9-native` 基线分支，严禁 `git push --force`**。
   - **严禁触碰 PC 现代版 UI (`App.tsx`、`components/`)、`ipad/` 与 `dist-ipad/WordDrizzle.html`**。
   - **原生源文件与框架三处登记铁律**：增删 `ios9-native/Sources/` 下的 `.h` / `.m` 文件或新增系统框架（如 `AVFoundation`、`ImageIO`、`WebKit`、`QuartzCore`）及系统库（如 `z`）时，**必须在同一提交内同步登记到以下 3 处**：
     1) `ios9-native/Makefile`（`WordDrizzle_FILES` / `WordDrizzle_FRAMEWORKS` / `WordDrizzle_LIBRARIES`）；
     2) `scripts/smoke-guard.mjs`（`nativeSources` / `requiredNative` / 框架白名单）；
     3) `scripts/audit-ios9-deb.mjs`（`nativeModules` 审计清单）。
   - **`sample_content.sqlite` 哈希铁律**：不得改动 `ios9-native/Resources/sample_content.sqlite` 的精确 `sampleSha256`。
   - **v1/v2 向下兼容铁律**：`user_state.sqlite` 升级必须支持旧库无损自动迁移；JSON v2 同步必须 100% 兼容旧版 v1 导出文件，不破坏已有生词、原句上下文与 UTF-16 阅读进度锚点。
   - **iOS 9.0 原生兼容与零外部依赖铁律**：仅使用系统内置框架与 `libsqlite3` / `libz`（ARC `-fobjc-arc`）；严禁引入第三方库或 Swift；严禁裸用 `safeAreaLayoutGuide`、`safeAreaInsets`、`UIImpactFeedbackGenerator`、`UIGraphicsImageRenderer`、`UIWindowScene`、`systemBackgroundColor`、`labelColor`、`NSISO8601DateFormatter` 等 iOS 10+ API；避免旧 SDK 缺失符号（如 `_memchr` 链接问题）。
   - **专属隔离与隐私铁律**：严禁读取、遍历、引用或提交 `local_private/`、`runtime/`、`data/`、`public/` 下的任何文件；禁止提交 `.epub`、`.mdx`、`*.dict`、`*.idx`、`*.deb`、`*.sdk/` 或除 `sample_content.sqlite` 外的任何 `.sqlite*`。
   - **真实性红线**：未在真机安装运行前，严禁宣称真机运行成功，必须分别报告源码审计、Node 测试、云端编译/包审计与真机待验状态。

---

## 2. PR 评论视觉区分规范

1. **正常交付 / 触发云端验收（蓝色卡片，末尾单独一行 `/smoke`）**：
   ```markdown
   > [!NOTE]
   > ### 🤖 [GPT Dot · @狗蛋] V<编号> <一句话标题>
   > **分支**：`feat/worddrizzle-ios9-v06-upgrade`（`<短SHA>`）｜ **动作**：提交 V<编号>，发起云端验收

   - **改动要点**：...
   - **云端自测**：...（注明源码审计、Node/SQLite/Playwright 回归、以及 `ios9-native.yml` 状态；真机实测留待 V_N6）

   /smoke
   ```

2. **收尾交卷 / 救援暂停 / 阻塞停工（黄色卡片，全文严禁出现 `/smoke`）**：
   ```markdown
   > [!WARNING]
   > ### 🛑 [GPT Dot · @狗蛋] 已停工，等待人工确认
   > **分支**：`feat/worddrizzle-ios9-v06-upgrade`（`<短SHA>`）｜ **原因**：<触及 V_N6 人工闸门 / 连续失败达上限 / 红线阻塞>

   - **已落地里程碑**：改动文件、通过的 Actions Run 链接、产物名称与审计结果。
   - **需要人工确认/阻塞点**：交卷后由主人下载最新 `.deb` 核对 SHA-256 并装入 iPad Air 2 实测验收。
   ```

---

## 3. 第三阶段连续任务看板（v0.6.0：`V1 → V10` → `V_N6`）

| 棒次 | 执行域 | 类别 | 目标与核心交付 | 状态 | 文件白名单、模块落点与验收要求 |
|---|---|---|---|---|---|
| **V1** | `[CLOUD]` | 数据底座 | **SQLite 无损迁移与跨端同步协议 v2（向下兼容 v1）** | `[DONE]` | 白名单：`ios9-native/**`、`services/nativeSync.ts`、`services/__tests__/nativeSync.test.ts`、`docs/specs/**`、`docs/guides/gpt_dot_task_queue.md`；**① 数据库自动迁移**：`WDStorage` 打开 `user_state.sqlite` 时自动建表/补列（不破坏旧数据）：新增 `folders (folder_id PRIMARY KEY, name, sort_order, created_at)`、`book_meta (book_id PRIMARY KEY, folder_id, cover_cached, last_opened_at, vocab_rate)`、`vocab_events (id INTEGER PRIMARY KEY AUTOINCREMENT, word_key, old_rating, new_rating, book_id, created_at)`、`reading_sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, book_id, date_key, duration_sec, chars_read)`、`bookmarks (bookmark_id PRIMARY KEY, book_id, chapter_id, char_offset, note, created_at)`，并为 `vocab` 表安全补齐 `lookup_count INTEGER DEFAULT 0`；**② 同步协议 v2**：扩展 `WDExchange` 与 `services/nativeSync.ts` 支持 `format_version: 2`（完整保留 v1 字段，新增可选扩展表合并），旧 v1 文件可直接导入；在 `nativeSync.test.ts` 补齐 v1/v2 互转与合并单测。 **记录：** `91ab156`；iOS 9 arm64 编译及完整链接、源码审计、Node 27/27、SQLite 21/21、双构建、Chromium/WebKit 通过；真机待验。 |
| **V2** | `[CLOUD]` | 书架与视觉 | **Web 风格网格书架、文件夹管理与顶部导航收敛** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 响应式网格书架**：将 `WDBookshelfViewController` 从 `UITableViewController` 升级为 `UICollectionView` 网格（iPad 横屏 4 列 / 竖屏 3 列），视觉对齐 `components/Library.tsx`（浅灰底 `#F9FAFB`、白卡 `12pt` 圆角 + `1px` `#E5E7EB` 边框、强调蓝 `#2563EB`，夜间自适应）；**② 顶部导航收敛**：左上「生词本」+「学习统计」入口，右上「刷新」+「设置齿轮」（原「导入同步」按钮从顶栏移除，移入 V3 设置页）；**③ 文件夹管理**：支持新建/重命名/删除文件夹、点击进入文件夹视图、长按书籍移入/移出文件夹，持久化至 `folders` / `book_meta`；卡片预留封面图区域与阅读进度/生词率展示位。 **记录：** `a16104b`；源码审计、iOS 9 arm64 编译及整程序链接、Node 27/27、SQLite 21/21、双构建与 Chromium/WebKit 通过；合成 SQLite 和版式复核通过，真机待验。 |
| **V3** | `[CLOUD]` | 设置页对齐 | **独立设置页全面对齐 Web 版（含导入同步收口）** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 新增 `WDSettingsViewController`**（同步登记三处清单），由书架右上角齿轮推入/弹出，分组白卡视觉对齐 `components/Settings.tsx`；**② 完整阅读偏好**：词频门槛（`全部 / 2k+ / 5k+ / 9k+ / 15k+`）、`译/频/词` 三开关、译文字号、译文颜色、词频调色板（预设 + 自定义 Hex 编辑）、生词 `1–5/w/i` 调色板（预设 + 自定义编辑）、阅读模式（点击翻页/连续滚动）；**③ 词书与同步收口**：将 JSON v1/v2 导出/导入、`wordbook.yaml` 导入、CSV 导出全部收进设置页「Wordbook & Sync」卡片（保留导入前强制备份 `exports/backup-*.json`）；**④ 词典配置区**：预留多词典选择入口（V6 接入）。 **记录：** `5214667`；源码审计、iOS 9 arm64 编译及链接、Node 27/27、SQLite 21/21、双构建与 Chromium/WebKit 通过；评级颜色、旧版数据兼容和备份路径复核通过，真机待验。 |
| **V4** | `[CLOUD]` | 原生直导 | **原生直导 EPUB / HTML / MD 与封面提取入库** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 文件关联与收件箱**：`Info.plist` 注册 `.epub` / `.html` / `.htm` / `.md` 的 `CFBundleDocumentTypes`，支持系统「用 WordDrizzle 打开」及自动扫描 `Documents/WordDrizzle/inbox/`；**② 新增 `WDBookImporter`**（同步登记三处清单，仅用系统 `libz` + `NSXMLParser` + `Foundation`）：实现轻量 ZIP 解包、EPUB2/3 OPF/NCX/NAV 分章解析、HTML/XHTML 清洗、Markdown 基础解析（按标题分章）、封面图与正文图片提取写入 `content.sqlite` 的 `assets (asset_id, mime_type, width, height, data BLOB)` 表，最终落盘至 `books/<book_id>.sqlite`（与 PC 预处理库 Schema 兼容）；**③ 内存防线**：后台串行队列导入，显示进度提示，分章流式写入防 2GB 内存 OOM。 **记录：** `c8ae473`；源码审计、iOS 9 arm64 编译及链接、Node 27/27、SQLite 21/21、双构建与 Chromium/WebKit 通过；ZIP 核心、plist 和收件箱模拟通过。系统文件关联及长书内存真机待验。 |
| **V5** | `[CLOUD]` | 图文阅读 | **带图 EPUB/HTML 渲染、降采样缓存与大图缩放预览** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 降采样与缓存**：接入系统 `ImageIO`（同步登记框架白名单），读取 `assets` 表图片时通过 `CGImageSourceCreateThumbnailAtIndex` 按屏幕可视宽度降采样 + `NSCache` LRU 缓存，严禁原图直接载入 `NSTextAttachment`；**② 图文混排与锚点保护**：`WDTextLayout` 与 `WDReaderViewController` 支持段落内插图渲染，确保图片不破坏 `WDGlossLayoutManager` 行间译文与 UTF-16 进度锚点；**③ 独立查看大图**：点击正文插图弹出黑色半透明 `UIScrollView` 缩放预览层（支持双指缩放、双击还原、轻点关闭）；**④ 书架封面**：书架网格卡片自动读取 `assets` 中的封面缩略图并本地缓存。 **记录：** `71114fb`；源码审计、iOS 9 arm64 编译及链接、Node 27/27、SQLite 21/21、双构建与 Chromium/WebKit 通过；图文 UTF-16 映射、缩放及缓存模型通过，真机待验。 |
| **V6** | `[CLOUD]` | 多词典与 MDX | **Windows 端 MDX 转库工具与 iPad 多词典双轨切换** | `[DONE]` | 白名单：`scripts/prepare-native-db.mjs`、`services/__tests__/nativeSync.test.ts`、`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① Windows MDX 预处理**：扩展 `scripts/prepare-native-db.mjs` 支持 `--mdx <file.mdx>`（纯 Node 解析 MDX v1.2/v2.0 词头与释义，支持可选 `--frequency`），输出标准 `dictionaries/<name>.sqlite`，并补充合成样本单测；**② iPad 多词典双轨路由**：`WDStorage` 扫描 `Documents/WordDrizzle/dictionaries/*.sqlite`（向下兼容根目录 `dictionary.sqlite`），区分「行间极简词典（单选，仅取短释义保 60fps）」与「点击详查词典（多选 + 排序）」；**③ 查词卡与设置接入**：查词卡支持多词典分段/Tab 切换，HTML 富文本释义使用 `WKWebView`（或安全自适应视图，同步登记框架）适配纸色/夜间主题；在 `WDSettingsViewController` 接入极简/详查词典选择与排序。 **记录：** `67e0727`；源码审计、iOS 9 arm64 编译及链接、Node 29/29、SQLite 23/23、双构建与 Chromium/WebKit 通过；实际 CLI 完成 40,000 条合成词条转换，物理设备待验。 |
| **V7** | `[CLOUD]` | 阅读增强 | **离线发音、查词频次/顽固词、书内全文检索与书签** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 离线发音**：接入 `AVFoundation`（`AVSpeechSynthesizer`，同步登记框架），在查词浮层与生词本卡片提供单词与英文原句朗读按钮；**② 查词频次与顽固词**：点词查义累加 `vocab.lookup_count`，`WDVocabViewController` 新增「顽固词（查词最多）」排序；**③ 书内全文检索**：阅读器顶栏增加搜索按钮，查询当前书 `paragraphs` 表，展示章节名与命中上下文，点击直跳对应章节与 UTF-16 偏移；**④ 书签**：阅读器支持添加/删除当前位置书签并在目录面板中切换「目录 / 书签」直跳。 **记录：** `3af61c8`；源码审计、原生 iOS 9 arm64 编译链接、Node 29/29、SQLite 23/23、双构建及 Chromium/WebKit 通过；UTF-16 搜索及同步兼容模型通过，真机待验。 |
| **V8** | `[CLOUD]` | 学习可视化 | **学习进度统计页与词汇掌握变化矢量图表** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 自动埋点**：阅读器记录 `reading_sessions`（按日累计时长与阅读字数），每次改评写入 `vocab_events`；**② 新增 `WDStatsViewController`**（同步登记三处清单），由书架左上角统计按钮进入；**③ 纯 `CoreGraphics` + `CAShapeLayer` 矢量自绘**（零图表库依赖，纸色/夜间自适应）：顶部 KPI 概览卡（累计时长、总词汇、已掌握数、连续学习天数）、词汇掌握变化堆叠面积图（支持 7/30/90 天切换）、当前评级分布环形图、近 12 周阅读活跃热力图。 **记录：** `3cac7fb`；源码审计、iOS 9 arm64 编译链接、Node 29/29、SQLite 23/23、双构建及 Chromium/WebKit 通过；阅读计时、日历汇总和图表模型通过，真机待验。 |
| **V9** | `[CLOUD]` | 效率与选书 | **内置局域网 Wi-Fi 传书/传词典与单书生词率体检** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 内置 Wi-Fi 传输**：新增 `WDWiFiTransferServer`（同步登记三处清单，纯 POSIX Socket 轻量 HTTP 服务），在设置页提供一键开关与本机局域网 IP 提示，支持浏览器拖拽上传 `.epub` / `.html` / `.md` / `.sqlite` / `wordbook.yaml` / `import.json` 自动归类并触发入库（关闭开关或退后台自动释放端口）；**② 单书生词率体检**：后台异步结合当前 `userLevel` 与 `user_state.sqlite` 计算书籍「预估生词率」，缓存至 `book_meta.vocab_rate` 并在书架卡片以轻量徽标展示。 **记录：** `838bae8`；源码审计、iOS 9 arm64 编译链接、Node 29/29、SQLite 23/23、双构建及 Chromium/WebKit 通过；双浏览器 14 次合成上传及 SQLite 防覆盖检查通过，真机待验。 |
| **V10** | `[CLOUD]` | 工程收口 | **三处清单审计、v0.6.0 版本号升级与云端出包五项审计** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 登记核对**：核查 `V1–V9` 所有新增 `.h`/`.m`、系统框架与库均已同步登记至 `Makefile`、`smoke-guard.mjs`、`audit-ios9-deb.mjs`；**② 版本与质量收口**：升级 `ios9-native/control` 与 `Info.plist` 版本至 `0.6.0`；核对 `sample_content.sqlite` SHA-256 未变、无 iOS 10+ 裸调用、无循环引用、新增控件具备清晰中文 `accessibilityLabel`/`accessibilityIdentifier`；**③ 全量验证**：跑通全套离线回归与 `ios9-native.yml` 的 `source-only` + `package` 真编译、签名与五项二进制审计，产出最新 `WordDrizzle-ios9-arm64.deb`。 **记录：** `52af76c`；0.6.0/build 6 三处版本一致，样书 SHA-256 不变，源码审计、全套云端回归及 iOS 9 arm64 编译链接通过；最终托管包与真机闸门待回执。 |
| **V_N6** | `[BLOCKED_BY_OWNER]` | **终局真机闸门** | **下载最新 `.deb` 核对 SHA-256、iPad Air 2 安装与 v0.6.0 全功能实机验收** | `[BLOCKED_BY_OWNER]` | **严禁自动化解锁！** 等待人类主人下载最新 `.deb`、核对 SHA-256 并装入越狱 iPad Air 2 实测：网格书架/文件夹、完整设置页、直导 EPUB（含图）/HTML/MD、多词典双轨与 MDX 转库、离线发音、全文检索/书签、学习进度矢量图表、Wi-Fi 传书及 JSON v2 同步。 |
