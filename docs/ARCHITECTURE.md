# WordDrizzle 系统架构文档

> **版本基线**：`v0.8.0`（当前分支 `ios9-native`）
> **核心理念**：Local-First（本地优先）、离线可用、数据私有、零云端 API 依赖的英文原版透析阅读器。

---

## 1. 总体架构与三端形态

WordDrizzle 围绕同一套 **词汇评级模型（词频 `0–4` + 个人词书 `1–5 / w / i`）** 与 **跨端数据契约（SQLite + JSON v2）**，演进出三条面向不同硬件与运行环境的客户端形态，共享离线预处理与自动化质检工具链：

| 端侧形态 | 对应分支 / 目录 | 目标环境 | 核心技术栈 | 本地持久化 | 典型定位 |
| --- | --- | --- | --- | --- | --- |
| **PC Web 现代版** | `main`（根目录 + `components/` + `services/`） | 现代桌面浏览器 | React 18、TypeScript、Vite 6、Tailwind CSS、epubjs（`react-reader`）、Dexie 3、`compromise` | IndexedDB（`OpenDialectDB` v3） | 桌面端完整 EPUB 阅读、CFI 短语标注、快捷键评级、StarDict Range 查词 |
| **iPad 轻量 HTML 版** | `ipad-ios9`（`ipad/` + `scripts/build-ipad.mjs`） | iOS 9.0 Safari / iFile 查看器 | TypeScript → ES5、JSZip、自研轻点状态机、单文件内联打包 | `localStorage`（按文件名+大小键控） | 零越狱依赖、单文件离线直开、绕过旧版 WebKit 350ms 点按延迟 |
| **iOS 9 原生 App** | `ios9-native`（`ios9-native/`） | 越狱 iPad（iOS 9.0+ / `arm64`） | Objective-C（ARC）、UIKit、TextKit、CoreGraphics、ImageIO、AVFoundation、QuartzCore、`libsqlite3`、`libz`（零第三方库） | 三库分离 SQLite（`WDCT` / `WDDI` / `WDST`） | 独立桌面 App、多格式直导图文、多词典双轨、矢量统计图、局域网 Wi-Fi 传书 |

### 高层分层视图

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                        用户数据与离线内容资产（本地私有）                  │
│   EPUB / HTML / MD 电子书 · StarDict(.idx/.dict) · MDX 1.2/2.0 · COCA   │
└───────────────────┬─────────────────────────────────┬───────────────────┘
                    │ 浏览器本地直读                   │ Node 24 离线制库
                    ▼                                 ▼ (scripts/prepare-native-db.mjs)
┌───────────────────────────────────┐   ┌─────────────────────────────────┐
│  PC Web / iPad 轻量 HTML 端       │   │   iOS 9 原生离线 SQLite 资产     │
│  • IndexedDB (OpenDialectDB)      │   │   • books/*.sqlite     (WDCT)   │
│  • localStorage (ES5 单文件)      │   │   • dictionary.sqlite  (WDDI)   │
│  • HTTP Range StarDict / 内嵌小词典│   │   • dictionaries/*.sqlite       │
└───────────────────┬───────────────┘   └────────────────┬────────────────┘
                    │                                    │ 传书 / Open In / Wi-Fi HTTP
                    │   跨端同步协议 JSON v2              ▼
                    │   (services/nativeSync.ts ◄──► WDExchange.m)
                    │   & 个人词书 wordbook.yaml / CSV 导出
                    └────────────────────────► ┌──────────────────────────┐
                                               │  iOS 9 原生 App (v0.8.0) │
                                               │  UIKit + TextKit + SQLite│
                                               │  user_state.sqlite(WDST) │
                                               └──────────────────────────┘
```

---

## 2. 仓库目录结构

### 2.1 Git 追踪核心目录

| 路径 | 职责说明 |
| --- | --- |
| `App.tsx`, `index.tsx`, `index.html`, `index.css`, `constants.ts`, `types.ts` | PC Web 版应用入口、全局常量、默认调色板与 TypeScript 类型定义 |
| `components/` | PC Web 端 UI 组件：`Library.tsx`（书架）、`Reader.tsx`（阅读器）、`Settings.tsx`（偏好/词书/词典）、`Button.tsx` |
| `services/` | PC Web 端领域服务与跨端同步协议实现（含 `services/__tests__/` 单元测试） |
| `ipad/` | iOS 9 轻量 HTML 版源码：`epub.ts`（安全 XML 解析）、`reader.ts`（轻点状态机与局部刷新）、`style.css`、`index.html`、`tsconfig.json` |
| `ios9-native/` | iOS 9 原生 App 工程：23 对 `.h/.m` + `main.m`、`Makefile`、`control`、`Resources/Info.plist` 及合成样本 `sample_content.sqlite` |
| `scripts/` | 构建、预处理、基准测试、自动化 E2E 与安全审计脚本 |
| `docs/` | 架构文档、跨端数据规范（`docs/specs/`）、构建同步指南（`docs/guides/`）及演进方案 |
| `.github/workflows/` | 云端 CI 流水线：`ci.yml`（全量校验）、`ios9-native.yml`（零 WSL Theos 交叉编译与二进制审计）、`nightly_smoke.yml`（PR 自动化冒烟门禁） |

### 2.2 本地私有与构建产物目录（`.gitignore` 强制隔离）

| 路径 | 用途与安全红线 |
| --- | --- |
| `data/`, `public/` | 个人电子书、COCA 词频表（`public/data/coca20000.json`）、本地 StarDict 词典及个人词书；**禁止进入 Git 历史** |
| `dist/`, `dist-ipad/` | Vite Web 构建产物与 iPad 单文件 HTML 构建产物（其中 `dist-ipad/WordDrizzle.html` 为已校验基线，脚本禁止覆盖） |
| `build/` | 本地归档的云端 `.deb` 构建产物与审计报告 |
| `local_private/`, `runtime/` | 个人工作笔记、历史草稿归档（`local_private/archive_v01/`）、传书脚本与本地任务看板 |

---

## 3. PC Web 端架构（React + Vite + epubjs + Dexie）

### 3.1 视图与代码分割

- `App.tsx` 通过 `React.lazy` + `Suspense` 按需加载 `Reader` 与 `Settings`，首屏仅加载轻量 `Library` 视图。
- `vite.config.ts` 显式设置 `publicDir: false`，防止构建产物 `dist/` 意外打包个人词典或私有文件；开发服务器默认仅绑定 `127.0.0.1:3000`。

### 3.2 服务层模块拆分（`services/`）

| 模块 | 核心职责 |
| --- | --- |
| `db.ts` | 封装 Dexie（`OpenDialectDB` v3），包含 4 张表：`books`（EPUB 二进制与 `lastCfi`）、`vocab`（学习词条与语境）、`settings`（单行 `id='default'` 归一化配置）、`annotations`（CFI 短语高亮）。使用事务保障 `knownWordsUpdatedAt` 单调递增 |
| `settings.ts` | 配置归一化（`normalizeSettings`）、调色板长度补齐（词频 5 色、词书 7 色）与快捷键清洗 |
| `textProcessor.ts` | 核心透析渲染引擎：使用 `compromise` 进行英文词形还原（带 20,000 条上限内存缓存）；遍历 iframe 内 `TreeWalker` 文本节点，将英文词包装为 `<ruby class="dialect-word"><rb>原词</rb><rt>简释</rt></ruby>` 并按用户门槛和词书状态应用样式 |
| `readerStyles.ts` | 向 EPUB iframe 注入 CSS 变量（`--ruby-font-size`、`--ruby-color`、`--level-0..4-bg`、`--known-1..5/w/i-bg`）与样式表，实现零 DOM 重建切换译文/词频/词书三层可见性 |
| `rubyLayout.ts` | 双帧 `requestAnimationFrame` 后测量所有 `.dialect-rt` 包围盒，检测相邻注音碰撞并施加 `.dialect-rt-overlap` 隐藏；鼠标悬停时临时激活当前词注音并静音冲突邻居 |
| `selection.ts` | 处理短语划选：修剪首尾空白、提取句级上下文、按非空白片段切分 Range，交由 `epubjs` annotations 渲染多词高亮 |
| `dictionary.ts` | 按需拉取可选 `public/data/coca20000.json` 提供词频等级与简释，缺失时静默降级为空对象 |
| `stardict.ts` | 32 位 StarDict 稀疏块索引解析器（每 128 词保留 1 个锚点，避免数百万词头撑爆内存），二分定位块后线性扫描；通过 HTTP `Range: bytes=...` 请求单条释义（静态服务器不支持 206 时回退全量缓存） |
| `wordbook.ts` / `export.ts` | 简易 YAML（支持 `#` 注释）与 JSON 词书导入导出；单书生词 CSV（Anki 兼容）导出 |
| `nativeSync.ts` | 跨端同步协议 JSON v2 的严格校验、重复键拦截、快照冻结备份与无损合并引擎（已废弃 JSON v1） |

### 3.3 核心阅读渲染与交互流

1. **书籍挂载**：`Reader.tsx` 将 IndexedDB 中的 `ArrayBuffer` 交给 `ReactReader`（`epubjs` 分页模式），注册 `rendition.hooks.content` 钩子，并限制仅处理当前章节前后 `PROCESS_PAGE_RANGE = 15` 范围内的内容实例。
2. **增量装饰**：当 `knownWordsUpdatedAt` 或 `userLevel` 变化时，不重新分词，仅遍历已挂载的 `.dialect-word` 节点调用 `applyWordDecoration` 局部更新类与 `<rt>`。
3. **查词与标记**：点击词或划选短语后弹出底卡，优先查询激活的 StarDict 词典（支持原词 → 词元 → 首词回退），失败回退 COCA 简释；支持鼠标悬停按 `1–5 / w / i` 秒标与 `A / S / D` 切换三层显示。

---

## 4. iPad iOS 9 轻量 HTML 版架构（`ipad/`）

面向旧款 iPad（iOS 9.0–9.2 Safari / iFile 内置 `UIWebView`），以单文件离线 HTML 交付，解决旧系统缺乏现代 JS API 与 350ms 双击缩放等待问题。

### 4.1 编译与单文件构建流水线

1. **ES5 编译**：`tsc -p ipad` 按 `ipad/tsconfig.json`（`target: ES5`, `module: none`, `strict: true`）将 `ipad/epub.ts` 与 `ipad/reader.ts` 合并输出至 `node_modules/.cache/worddrizzle-ipad.js`。
2. **静态打包与守卫**：`scripts/build-ipad.mjs` 将 `jszip.min.js` 与编译产物拼接，使用 **Acorn** 严格按 `ecmaVersion: 5` 解析语法并拦截 `</script` 注入；随后将 CSS、Base64 编码的 EPUB 书籍与精简词典（`[level, definition]` 元组）内联进 `ipad/index.html`，原子重命名输出至：
   - `dist-ipad/index.html`（默认输出）
   - `dist-ipad/WordDrizzle-TouchOpt.html`（触控优化发行版）
   - `dist-ipad/WordDrizzle-TouchOpt-Bench.html`（内置 `data-wd-bench="1"` 诊断面板与独立存储前缀 `worddrizzle.ios9.bench.` 的压测版）

### 4.2 关键设计机制

- **安全脱离式 EPUB 解析（`ipad/epub.ts`）**：永不将 EPUB XHTML 挂载到主文档 DOM，仅通过 `DOMParser` 在脱离 XML 文档中提取文本；忽略 `script/style/rt/svg/iframe` 等节点；目录按 EPUB3 `nav[epub:type="toc"]` → NCX `navPoint` → 正文 `h1–h3` 回退解析。
- **自研快速轻点状态机（`ipad/reader.ts`）**：全局捕获阶段监听 `touchstart / touchmove / touchcancel / touchend`：
  - 仅单指、位移 `<= 10px` 且时长 `< 500ms` 视为有效轻点，在 `touchend` 同步触发回调；
  - 维护 `450ms` 窗口的 `recent` 列表拦截 `UIWebView` 合成 Ghost Click，避免双重触发；
  - 保留桌面鼠标（含 `pointerdown` 区分物理鼠标）与键盘快捷键（`←/→`、`A/S/D`）。
- **局部增量刷新与防跳动**：为每个单词赋予 `data-word` 属性；评级后仅查询匹配该词的 `span[data-word="..."]` 原地重绘样式与 `.wd-gloss`，不重建整页 DOM；隐藏译文层导致页面变短时动态补充 `min-height` 保持滚动位置不跳动。
- **存储与分页**：按 `1300 / 3000 / 12000` 字符（避开代理对截断）分段，以章内字符偏移 `offset` + `page` 持久化到 `localStorage`。

---

## 5. iOS 9 原生 App 架构（`ios9-native/` · v0.8.0）

面向越狱 iPad（`arm64`，`MinimumOSVersion = 9.0`，Debian 包架构 `iphoneos-arm`，安装路径 `/Applications/WordDrizzle.app`）。全量采用 Objective-C（ARC）与 iOS 9 系统原生框架（`UIKit`、`Foundation`、`CoreGraphics`、`ImageIO`、`AVFoundation`、`QuartzCore`、`libsqlite3`、`libz`），**零第三方依赖**。

### 5.1 模块分层与职责清单（23 个核心模块 + `main.m`）

| 层级 | 核心文件 | 职责说明 |
| --- | --- | --- |
| **应用入口** | `main.m`, `AppDelegate.h/.m` | 挂载 `WDNavigationController`（转发状态栏隐藏控制）与 `WDBookshelfViewController`；接管 iOS `openURL:options:`（Open In 直导）与 `applicationWillEnterForeground:` 收件箱扫描 |
| **书架与导航** | `WDBookshelfViewController.h/.m` | `UICollectionView` 网格书架（横屏 4 列 / 竖屏 3 列，纸色/纯白/夜间主题）、封面缩略图、阅读进度与生词率徽标、文件夹 CRUD 与归类；持有全局串行 `catalogQueue` 调度后台 IO |
| **阅读器核心** | `WDReaderViewController.h/.m`, `WDTextLayout.h/.m`, `WDGlossLayoutManager.h/.m`, `WDReaderNavigator.h/.m` | TextKit 阅读引擎；`WDTextLayout` 负责纯文本视图、UTF-16 偏移映射（隔离图片附件占位符与真实正文偏移）、触点反查词边界、点击翻页偏移计算；`WDGlossLayoutManager` 继承 `NSLayoutManager`，在 `drawGlyphsForGlyphRange:atPoint:` 中按词基线绘制单行行间中文释义并做水平防重叠裁剪，**不向文本流插入任何字符**；`WDReaderNavigator` 负责目录、全文搜索（最多 100 命中）与书签跳转 |
| **词典与查词** | `WDDictionaryUI.h/.m`, `WDOfflineSpeech.h/.m` | 双轨词典 UI：`WDDictionaryTabs` 展示多词典命中标签页，`WDStyledDefinition` 将可信/不可信 HTML 转为惰性 `NSAttributedString`（绝不执行脚本）；`WDOfflineSpeech` 封装单实例 `AVSpeechSynthesizer`，对英文字符做白名单过滤后朗读单词或原句节选 |
| **生词本与统计** | `WDVocabViewController.h/.m`, `WDStatsViewController.h/.m` | 生词本搜索、按评级/顽固词（`lookup_count`）排序、抽认卡自测与回跳原书语境；`WDStatsViewController` 使用纯 `CoreGraphics` + `CAShapeLayer` 自绘 KPI 概览、7/30/90 天掌握趋势堆叠面积图、评级环形图与 12 周活跃热力图（完整 VoiceOver 无障碍支持） |
| **设置与同步** | `WDSettingsViewController.h/.m`, `WDSettingsExchange.h/.m`, `WDExchange.h/.m` | 对齐 PC 端设置体系（词频门槛、三层开关、译文字号/颜色、双调色板与自定义 Hex、点击翻页/滚动模式、沉浸全屏）；`WDExchange` 实现严格 JSON v2 导出/导入（拒绝已废弃的 v1）、备份前置合并、PC `wordbook.yaml` 导入与单书/全量 CSV 导出 |
| **直导与媒体** | `WDBookInbox.h/.m`, `WDBookImporter.h/.m`, `WDBookImportContent.h/.m`, `WDZipArchive.h/.m`, `WDBookMedia.h/.m`, `WDImagePreviewViewController.h/.m` | 基于 `libz` 的只读 ZIP 解包与分章流式入库（支持 EPUB 图文 / HTML / MD），生成标准 `WDCT` SQLite；`WDBookMedia` 通过单并发 `NSOperationQueue` + `ImageIO` 降采样（最长边上限 2048px）+ 24 MiB / 64 张 `NSCache` LRU 缓存 + SHA-256 资产校验防 OOM 与防污染；`WDImagePreviewViewController` 支持缩略图秒开与异步高清缩放预览 |
| **局域网传书** | `WDWiFiTransferServer.h/.m`, `WDWiFiTransferInbox.h/.m` | 前台按需启停的纯 POSIX Socket HTTP/1.1 极简上传服务器：仅监听 `en0` 私有 IPv4，使用随机 URL Fragment 口令（`X-WD-Key` 常量时间比对）+ `Host`/`Origin` 校验，10 分钟自动超时；`WDWiFiTransferInbox` 以硬链接原子发布并自动分流：电子书入库、`WDDI` 词典入 `dictionaries/`（上限 16 本）、`wordbook.yaml`/`import.json` 需用户在 iPad 端二次确认后先备份再合并 |
| **存储与诊断** | `WDStorage.h/.m`, `WDBenchLogger.h/.m` | 全量 SQLite 读写与校验中心（见第 6 节）；`WDBenchLogger` 仅在启动环境变量 `WD_NATIVE_BENCH=1` 时记录 `launch/lookup/page/chapter` 耗时，不输出用户隐私 |

### 5.2 线程与并发隔离模型

- **主线程（UIKit）**：仅执行渲染、手势与轻量内存计算；不直接执行跨书同步、全书导入、图片解码或大查询。
- **书架串行工作队列（`catalogQueue`）**：统一串行化书架扫描、收件箱/Wi-Fi 导入、生词率抽样估算（带 `sqlite3_progress_handler` 取消钩子）、统计聚合与 `WDExchange` 导入导出，避免 SQLite 锁竞争。
- **单书阅读器线程隔离**：`WDStorage` 实例的 SQLite 句柄严格归属创建线程；图片解码队列（`WDImageQueue`，`maxConcurrentOperationCount = 1`）与书内搜索仅传递不可变 `bookID`/`bookURL` 并在工作线程独立只读打开连接。

---

## 6. 跨端数据架构与同步契约

### 6.1 三库分离 SQLite 模型（均使用 `PRAGMA user_version = 1`）

原生端通过 `PRAGMA application_id` 严格区分数据库用途，绝不依赖文件名或后缀：

| 数据库类别 | `application_id` | 沙盒路径 | 读写属性 | 核心表结构 |
| --- | --- | --- | --- | --- |
| **单书内容库** | `WDCT` (`0x57444354`) | `Documents/WordDrizzle/books/*.sqlite` | 只读（每书独立替换） | `meta`、`chapters`、`paragraphs`、`dictionary`；原生直导图文扩展 `assets`、`asset_placements` |
| **共享大词典** | `WDDI` (`0x57444449`) | `Documents/WordDrizzle/dictionary.sqlite` 及 `dictionaries/*.sqlite`（最多 16 本） | 只读（双轨独立选配） | `dictionary(headword PK, lemma, freq_rank, brief_zh, detail_text)` + `lemma` / `freq_rank` 索引 |
| **个人学习库** | `WDST` (`0x57445354`) | `Documents/WordDrizzle/user_state.sqlite` | 唯一可写 | v1 核心表：`vocab`、`reading_progress`；v2 事务增量扩展：`vocab.lookup_count`、`folders`、`book_meta`、`vocab_events`、`reading_sessions`、`bookmarks` 及本地缓冲表 `pending_lookups` |

### 6.2 身份标识与定位锚点

- **书籍身份（`book_id`）**：`SHA-256("worddrizzle.epub-text.v1\n" + JSON.stringify(chaptersParagraphs))`（64 位小写 Hex）。文件名、压缩方式、封面/插图变化或词表替换均不改变 `book_id`。
- **文本定位锚点**：跨端统一采用 `(book_id, chapter_index, char_offset)`，其中 `char_offset` 按 **UTF-16 代码单元**计算（章节内段落以单个 `\n` 拼接，每章从 0 起算），与 JavaScript 字符串索引及 iOS TextKit `NSRange` 天然对齐。
- **词条规范化（`word_key`）**：`NFC → trim → lowercase → NFC`，评级严格限定为 `'1' | '2' | '3' | '4' | '5' | 'w' | 'i'`。

### 6.3 跨端交换协议（JSON v2，已废弃 JSON v1）

由 `services/nativeSync.ts` 与 `ios9-native/Sources/WDExchange.m` 双向严格实现（仅接受 `format_version: 2`，明确拒绝 `format_version: 1`；SQLite `PRAGMA user_version = 1` 与 `book_id` `v1` 前缀不变）：

- **确定性校验**：拒绝非法原型、缺失/多余字段、JSON 重复键、孤立 UTF-16 代理单元、NUL 字符、非法时间戳或不完整锚点（`book_id / chapter_index / char_offset` 必须全有或全无）。
- **合并语义（`mergeNativeSync`）**：
  1. **只增不删**：输入中缺行永不解释为删除。
  2. **按时间戳决胜**：`vocab` 与 `reading_progress` 按 `updated_at` 取新；`folders` 与 `bookmarks` 按 `created_at` 取新；`book_meta` 按 `last_opened_at` 取新；时间戳相同时保留本地并记录冲突。
  3. **单调计数器**：`vocab.lookup_count` 独立取 `max(local, incoming)`，不累加也不误报评级冲突。
  4. **历史表多重集去重**：`vocab_events` 与 `reading_sessions` 的自增 `id` 仅单设备唯一，合并时按除 `id` 外的规范载荷多重集抵消，保留两端重复次数较大值，冲突 `id` 自动顺延重排。
  5. **备份前置**：原生端导入前必须先写入只读 `exports/backup-*.json`，备份失败中止写库；合并入库时采用基线快照 CAS（`applyState:ifUnchanged:error:`）防并发覆盖。

### 6.4 离线预处理管线（`scripts/prepare-native-db.mjs`）

基于 Node.js 24 内置 `node:sqlite`（`DatabaseSync`），零原生 C++ 编译依赖，支持三条独立制库模式（均先在同文件系统临时目录落盘校验后再原子重命名替换）：

1. **制书（`--sample` / `--epub`）**：流式解压校验 EPUB（上限 128 MiB），生成 `WDCT` 内容库并初始化/保留 `WDST` 状态库。
2. **StarDict 转库（`--idx` + `--dict`）**：常驻 32 位索引（上限 128 MiB），按偏移分段读取 `.dict`（上限 4 GiB，单释义上限 8 MiB），自动提取 Concise Bing 词频标注与 16 码点内极简中文释义，支持叠加外部 `--frequency coca.json`。
3. **MDX 转库（`--mdx`）**：纯 JS 解析未加密 MDX 1.2 / 2.0（存储块与 zlib 块 + Adler-32 校验），保留原始 HTML 供原生惰性详查，剥离标签生成行间纯文本简释。

---

## 7. 构建、测试与云端 CI 安全门禁

| 脚本 / 工作流 | 职责与核心校验项 |
| --- | --- |
| `scripts/smoke-guard.mjs` | 隐私与静态红线守卫：拦截私密目录/个人书/词典/`.env` 入库；强校验 `ios9-native` 23 个模块文件清单、`Info.plist`（禁止权限声明/ATS/文件共享）、`Makefile`、`control`、`sample_content.sqlite` 固定 SHA-256 及 iOS 10+ 禁用 API 黑名单 |
| `scripts/audit-ios9-deb.mjs` | 支持 `--source-only` 与 `--deb` 双模式：解析 `ar`/`tar`（不解压落盘防路径穿越）、校验 `md5sums`、`Info.plist`、薄 `arm64` Mach-O 头、`LC_VERSION_MIN_IPHONEOS = 9.0.0`、未定义符号/ObjC Selector 黑名单、以及 iOS 9 必需的 `ldid` SHA-1 Ad-hoc `CodeDirectory` 与逐页哈希封签 |
| `services/__tests__/` | 单元测试：`core.test.ts`（设置事务、词书、词形、StarDict 稀疏索引）、`nativeSync.test.ts`（JSON v2 校验/合并/冲突、拒绝 v1 与 SQLite 迁移/制库） |
| `scripts/test-browser.mjs` / `test-ipad.mjs` / `bench-ipad.mjs` | Playwright Chromium / WebKit 端到端回归测试与无头微基准（验证触控状态机、Ghost Click 拦截、局部 DOM 刷新与存储隔离） |
| `.github/workflows/ci.yml` | 手动全量校验：`smoke-guard` → `typecheck` → `npm test` → `npm run build` → `npm run build:ipad` |
| `.github/workflows/ios9-native.yml` | 零 WSL 云端编译流水线：先跑 `source-only`（含 CRLF `control` 回归），再在 `ubuntu-latest` 拉取校验固定 SHA-256 的 Theos + LLVM 交叉工具链 + `ldid` + iPhoneOS 9.3 SDK（自动修补 `liblaunch.dylib` 悬空符号），编译 `arm64` `.deb` 并执行 `audit-ios9-deb.mjs` 后仅归档 `.deb`/`.sha256`/`build-audit.md` |
| `.github/workflows/nightly_smoke.yml` | PR 评论 `/smoke` 触发的自动化冒烟门禁（拒绝 Fork PR），依次执行隐私守卫、构建单测、iPad E2E、Web E2E 与 SQLite/Bench 可选阶段，并按 `docs/guides/gpt_dot_task_queue.md` 自动路由进度 |

---

## 8. 架构边界与已知限制

1. **三端同步入口差异**：`services/nativeSync.ts` 已完整实现 JSON v2 校验与合并引擎，iOS 9 原生端已内置 JSON v2 导出与合并入口，PC Web 端当前通过 `Settings.tsx` 提供 YAML/JSON 词书导入导出，跨端进度合并目前通过离线 Node 脚本执行（详见 `docs/guides/ios9-native-build-and-sync.md`）。
2. **PC Web 与轻量版遗留存储**：PC Web 端 IndexedDB 沿用 `OpenDialectDB` 名称以兼容早期用户数据；`Library.tsx` 当前书籍去重键为 `${file.name}-${file.size}`，与原生端基于正文内容的 SHA-256 `book_id` 独立。
3. **隐私与分发边界**：仓库不包含正式 `LICENSE`（对外表述为“源码公开，拟采用非商业许可”），且严禁提交任何个人电子书、大词典、学习状态库或 Apple SDK。
