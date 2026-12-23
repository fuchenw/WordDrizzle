# WordDrizzle 系统架构文档

> **版本基线**：`ios9-native` `v0.8.2`（build 10） + `main`（PC Web v1.0 双端对齐） + `ipad-ios9`（轻量 HTML）
> **核心理念**：Local-First（本地优先）、离线可用、数据私有、零云端 API 依赖的英文原版透析阅读器。

---

## 1. 总体架构与三端形态

WordDrizzle 围绕同一套 **词汇评级模型（词频 `0–4` + 个人词书 `1–5 / w / i`）**、**统一规则词形引擎（336 项不规则词表）**、**轻量离线 SRS 调度算法** 与 **跨端数据契约（SQLite + 严格 JSON v2 + 7 列 Anki CSV）**，按平台拆分为三条独立维护的长期分支：

| 端侧形态 | 对应分支 / 目录 | 目标环境 | 核心技术栈 | 本地持久化 | 典型定位 |
| --- | --- | --- | --- | --- | --- |
| **PC Web 现代版** | `main`（根目录 + `components/` + `services/`） | 现代桌面浏览器 | React 18、TypeScript、Vite 6、Tailwind CSS、epubjs（`react-reader`）、Dexie 3、自研规则词形引擎（已移除 `compromise`）、Web Speech API | IndexedDB（`OpenDialectDB` v4） | 桌面端完整 EPUB 阅读、独立生词本与离线 SRS、学习统计页、3 主题与书签、StarDict Range 查词、JSON v2 UI 同步 |
| **iPad 轻量 HTML 版** | `ipad-ios9`（`ipad/` + `scripts/build-ipad.mjs`） | iOS 9.0 Safari / iFile 查看器 | TypeScript → ES5、JSZip、自研轻点状态机、单文件内联打包 | `localStorage`（按文件名+大小键控） | 零越狱依赖、单文件离线直开、绕过旧版 WebKit 350ms 点按延迟 |
| **iOS 9 原生 App** | `ios9-native`（`ios9-native/`） | 越狱 iPad（iOS 9.0+ / `arm64`） | Objective-C（ARC）、UIKit、TextKit、CoreGraphics、ImageIO、AVFoundation、QuartzCore、`libsqlite3`、`libz`（零第三方库） | 三库分离 SQLite（`WDCT` / `WDDI` / `WDST`）+ 独立 `frequency.json` | 独立桌面 App、多格式直导图文、实机文件夹同步、任意短语划词、多词典双轨、离线 SRS、矢量统计图、局域网 Wi-Fi 传书 |

### 高层分层视图

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                        用户数据与离线内容资产（本地私有）                  │
│   EPUB / HTML / MD 电子书 · StarDict(.idx/.dict) · MDX 1.2/2.0 · COCA   │
└───────────────────┬─────────────────────────────────┬───────────────────┘
                    │ 浏览器本地直读                   │ Node 24 离线制库 / 原生直导
                    ▼                                 ▼ (scripts/prepare-native-db.mjs)
┌───────────────────────────────────┐   ┌─────────────────────────────────┐
│  PC Web (main) / iPad HTML 端     │   │   iOS 9 原生离线资产             │
│  • IndexedDB (OpenDialectDB v4)   │   │   • books/[folder/]*.sqlite(WDCT)│
│  • 独立 Vocab/SRS/Stats + JSON v2 │   │   • dictionaries/*.sqlite (WDDI)│
│  • localStorage (ES5 单文件)      │   │   • frequency.json (独立词频表)  │
└───────────────────┬───────────────┘   └────────────────┬────────────────┘
                    │                                    │ Wi-Fi 传书 / Open In / 直拷
                    │   严格跨端同步协议 JSON v2          ▼
                    │   (services/nativeSync.ts ◄──► WDExchange.m)
                    │   & wordbook.yaml / 7 列增量 Anki CSV
                    └────────────────────────► ┌──────────────────────────┐
                                               │  iOS 9 原生 App (v0.8.2) │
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
| `components/` | PC Web 端 UI 组件：`main` 主干含 `Library.tsx`（书架）、`Reader.tsx`（阅读器）、`Vocab.tsx`（生词本与 SRS 自测）、`Stats.tsx`（统计页）、`Settings.tsx`（数据/同步）、`Preferences.tsx`（偏好配置）、`Button.tsx`（`ios9-native` 分支保持 Web 冻结快照，双分支隔离演进） |
| `services/` | 领域服务与跨端同步协议实现（`main` 含 6 组单元测试，`ios9-native` 含 `core`、`headwords`、`nativeSync` 3 组共测单测） |
| `ipad/` | iOS 9 轻量 HTML 版源码：`epub.ts`（安全 XML 解析）、`reader.ts`（轻点状态机与局部刷新）、`style.css`、`index.html`、`tsconfig.json` |
| `ios9-native/` | iOS 9 原生 App 工程：23 对 `.h/.m` + `main.m`、`layout/DEBIAN/preinst`（升级前安全停服脚本）、`Makefile`（`gzip` 压缩）、`control`、`Resources/Info.plist` 及合成样本 `sample_content.sqlite` |
| `scripts/` | 构建、离线制库（`prepare-native-db.mjs`、`build_coca_dictionary.py`）、基准测试、自动化 E2E 与安全审计脚本 |
| `docs/` | 架构文档（`ARCHITECTURE.md`）、跨端数据规范（`docs/specs/cross-platform-schema-v1.md`）与原生制库同步指南（`docs/guides/ios9-native-build-and-sync.md`） |
| `.github/workflows/` | 云端 CI 流水线（全部第三方 Action 均固定至完整 commit SHA）：`ci.yml`（全量校验）、`ios9-native.yml`（零 WSL Theos 交叉编译与二进制审计）、`nightly_smoke.yml`（PR 自动化冒烟门禁） |
| `.agents/archive/` | 已完成历史演进工单与验证记录归档 |

### 2.2 本地私有与构建产物目录（`.gitignore` 强制隔离）

| 路径 | 用途与安全红线 |
| --- | --- |
| `data/`, `public/` | 个人电子书、COCA 词频表（`public/data/coca20000.json`）、本地 StarDict 词典及个人词书；**禁止进入 Git 历史** |
| `dist/`, `dist-ipad/` | Vite Web 构建产物与 iPad 单文件 HTML 构建产物（其中 `dist-ipad/WordDrizzle.html` 为已校验基线，脚本禁止覆盖） |
| `build/` | 本地归档的云端 `.deb` 构建产物与审计报告 |
| `local_private/`, `runtime/` | 个人工作笔记、历史草稿归档、传书脚本与本地工作树/验证缓存 |

---

## 3. PC Web 端架构（`main` 主干 · React + Vite + epubjs + Dexie）

> 注：PC Web 端的完整 v1.0 双端对齐功能位于 `main` 分支；`ios9-native` 分支遵循双分支隔离原则，仅维护原生代码、跨端协议与共测脚本，不反向覆盖 `main` 专属前端 UI。

### 3.1 视图与代码分割

- `App.tsx` 顶栏提供 `Library`、`Vocab`（带实时到期复习角标）、`Stats` 与 `Data` 四个主视图，通过 `React.lazy` + `Suspense` 按需加载 `Reader`、`Vocab`、`Stats` 与 `Settings`（内部拆分 `Preferences.tsx`），首屏仅加载轻量 `Library` 视图。
- `vite.config.ts` 显式设置 `publicDir: false`，防止 `dist/` 打包个人词典或私有文件；本地 `vite preview` 路由可读取当前工作树下的 `public/` 本地词典供联调（通过 `npm run test:dictionary` 验证）；开发服务器默认仅绑定 `127.0.0.1:3000`。

### 3.2 服务层模块拆分（`main` 分支 `services/`）

| 模块 | 核心职责 |
| --- | --- |
| `db.ts` | 封装 Dexie（`OpenDialectDB` **v4**），包含 9 张表：`books`、`vocab`（扩展 `rating`/`lookupCount`/`updatedAt`/`bookTitle`/`sourceHash`/`chapterIndex`/`charOffset`）、`settings`、`annotations`、`vocabEvents`、`readingSessions`、`bookmarks`、`pending`（未评级词查词缓冲）、`ratings`（单键增量评级缓冲，避免热路径整行重写 `settings`），含 v3 → v4 自动无损迁移 |
| `settings.ts` | 配置归一化（`normalizeSettings`），涵盖 3 主题（`paper`/`white`/`night`）、查词字号（12–24px）、按评级撤译文（`glossHideMode`: `0/1/2`）、语音口音/语速、`lastCsvExportAt`、双调色板与快捷键清洗 |
| `lemmatizer.ts` | 双端统一的轻量规则英文词形引擎（替代已移除的 `compromise`）：内置 **336 项不规则词表** 与后缀还原规则（20,000 条 LRU 缓存），与 iOS 原生 `WDStorage.m` 逐项一致 |
| `textProcessor.ts` | 核心透析渲染引擎：基于 `lemmatizer.ts` 遍历 iframe 文本节点并分批渲染 `<ruby class="dialect-word"><rb>原词</rb><rt>简释</rt></ruby>`，支持按 `glossHideMode` 撤除已熟评级译文 |
| `readerStyles.ts` | 向 EPUB iframe 注入 3 套阅读主题与 CSS 变量（`--ruby-font-size`、`--ruby-color`、`--level-0..4-bg`、`--known-1..5/w/i-bg`），实现零 DOM 重建切换译文/词频/词书三层可见性 |
| `rubyLayout.ts` | 合帧（`requestAnimationFrame`）测量 `.dialect-rt` 包围盒以隐藏碰撞注音；单键评级时走增量更新路径，避免触发全页 `getBoundingClientRect` 回流 |
| `selection.ts` / `context.ts` | 处理跨块任意短语划选（512 UTF-16 代码单元上限）、剪贴板自动复制、CFI 多词高亮与句级语境提取（`mergeContextSentences` 最多保留 3 条去重例句、上限 600 字符） |
| `dictionary.ts` / `stardict.ts` | `dictionary.ts` 按需加载可选 `public/data/coca20000.json`（支持 `rank` 字段，由 `scripts/build_coca_dictionary.py` 生成）；`stardict.ts` 提供 32 位稀疏块索引（每 128 词 1 锚点）与 HTTP Range 按需取义（含越界校验） |
| `srs.ts` | 轻量无表结构改动离线间隔重复调度：评级 `1–4` 基准间隔 `12h / 2d / 6d / 15d`，顽固词（`lookupCount >= 3`）间隔折半，`5/w/i` 不参与复习 |
| `speech.ts` | 基于浏览器本地 Web Speech API（`localService` 优先）的离线朗读，支持 `en-US`/`en-GB` 口音回退、语速调节与 240 字符上限清洗 |
| `reading.ts` / `stats.ts` | `reading.ts` 追踪前台阅读时长与字数（支持跨午夜分段、切后台暂停、120 秒闲置截止，以 64 个 `0` 作为 Web 匿名 `book_id` 追加不可变记录）；`stats.ts` 按本地日聚合 7/30/90 天趋势、连续天数与分布 |
| `wordbook.ts` / `export.ts` | 原型安全（`Object.create(null)`）YAML/JSON 词书解析与格式化；**7 列 Anki 兼容 CSV**（`Word,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt`，带 UTF-8 BOM）全量与增量导出 |
| `nativeSync.ts` | 跨端同步协议 **JSON v2**（含可选 `book_title`，明确拒绝 v1）的严格校验、重复键拦截、快照冻结备份与无损合并引擎，已直接接入 `Settings.tsx` 同步 UI |

### 3.3 核心阅读渲染与交互流

1. **书籍挂载与性能热路径**：`Reader.tsx` 将 IndexedDB 中的 `ArrayBuffer` 交给 `ReactReader`（`epubjs` 分页模式），采用事件委托、分批处理、按需分页与合帧测量，单键评级直接写入 `ratings` 缓冲表并原地刷新对应词样式与译文，不重绘整章。
2. **查词、语境与标词**：点击词或划选短语后弹出底卡（支持 12–24px 字号调节、COCA 排名展示与本地语音朗读），优先查询 StarDict 词典并回退 COCA 简释；支持鼠标悬停按 `1–5 / w / i` 秒标与 `A / S / D` 切换三层显示，同时自动写入 `vocab`、`vocabEvents`、来源 `bookTitle` 与去重例句。
3. **复习与统计闭环**：`Vocab.tsx` 提供书名/词条搜索、短语筛选、抽认卡自测（空格揭晓、数字键改评）与按 SRS 到期排序；`Stats.tsx` 聚合 `vocabEvents` 与 `readingSessions` 呈现学习趋势。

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

## 5. iOS 9 原生 App 架构（`ios9-native/` · v0.8.2）

面向越狱 iPad（`arm64`，`MinimumOSVersion = 9.0`，Debian 包架构 `iphoneos-arm`，安装路径 `/Applications/WordDrizzle.app`，打包采用 `gzip` 压缩以兼容 iOS 9 `dpkg`，并内置 `layout/DEBIAN/preinst` 升级前安全停服脚本）。全量采用 Objective-C（ARC，`-fobjc-arc -fno-objc-exceptions`）与 iOS 9 系统原生框架（`UIKit`、`Foundation`、`CoreGraphics`、`ImageIO`、`AVFoundation`、`QuartzCore`、`libsqlite3`、`libz`），**零第三方依赖**。

### 5.1 模块分层与职责清单（23 个核心模块 + `main.m` + `DEBIAN/preinst`）

| 层级 | 核心文件 | 职责说明 |
| --- | --- | --- |
| **应用入口** | `main.m`, `AppDelegate.h/.m` | 挂载 `WDNavigationController` 与全局主题同步工具 `WDApplyNavigationBarTheme`（统一同步导航栏与状态栏深浅色）；接管 iOS `openURL:options:`（Open In 直导）与 `applicationWillEnterForeground:` 收件箱扫描 |
| **书架与导航** | `WDBookshelfViewController.h/.m` | `UICollectionView` 网格书架（横屏 4 列 / 竖屏 3 列，纸色/纯白/夜间主题）、封面缩略图、阅读进度与生词率徽标、文件夹与实机 `books/` 一级子目录双向同步、安全删书（保留已学生词） |
| **阅读器核心** | `WDReaderViewController.h/.m`, `WDTextLayout.h/.m`, `WDGlossLayoutManager.h/.m`, `WDReaderNavigator.h/.m` | TextKit 阅读引擎：`WDTextLayout` 负责 UTF-16 偏移映射（隔离图片占位符与正文偏移）、任意长度长按拖选（0.35s 触发、512 UTF-16 上限、自动复制原文、最长非重叠短语索引）与点击翻页计算；`WDGlossLayoutManager` 在 `drawGlyphsForGlyphRange:atPoint:` 中按词基线绘制单行行间译文并做水平防重叠裁剪，支持按 `glossHideMode`（`0: 仅 w/i`、`1: 5/w/i`、`2: 3–5/w/i`）撤除译文；滚动期间延迟章节装饰并跳过离屏查询，单词改评仅做局部重绘；`WDReaderNavigator` 负责目录、全文搜索（最多 100 命中）与书签跳转 |
| **词典与查词** | `WDDictionaryUI.h/.m`, `WDOfflineSpeech.h/.m` | 重构后的高区分度查词卡（大面积释义区、展开模式、可调字号、异步详义查询与缓存）：`WDDictionaryTabs` 展示多词典标签页，`WDStyledDefinition` 将可信/不可信 HTML 转为惰性 `NSAttributedString`（绝不执行脚本）；`WDOfflineSpeech` 封装单实例 `AVSpeechSynthesizer`，支持美/英口音与语速调节，白名单过滤后朗读单词或原句 |
| **生词本与统计** | `WDVocabViewController.h/.m`, `WDStatsViewController.h/.m` | 生词本搜索、按评级 / 顽固词（`lookup_count`）/ 离线 SRS 到期排序、抽认卡自测与回跳原书语境；`WDStatsViewController` 使用纯 `CoreGraphics` + `CAShapeLayer` 自绘 KPI 概览、7/30/90 天掌握趋势堆叠面积图、评级环形图与 12 周活跃热力图（完整 VoiceOver 支持） |
| **设置与同步** | `WDSettingsViewController.h/.m`, `WDSettingsExchange.h/.m`, `WDExchange.h/.m` | 对齐 PC 端设置体系（词频门槛、三层开关、按评级撤译文、译文与查词卡字号/颜色、独立 `frequency.json` 状态管理、双调色板与自定义 Hex、点击翻页/滚动模式、沉浸全屏、统一「生词本 / 学习记录」措辞）；`WDExchange` 实现严格 JSON v2 导出/导入（含 `book_title`，拒绝 v1）、备份前置合并、Web 兼容 `wordbook.yaml` 导入与导出（`exportWordbookYAMLWithError:`）、以及 7 列过滤/增量 Anki CSV 导出 |
| **直导与媒体** | `WDBookInbox.h/.m`, `WDBookImporter.h/.m`, `WDBookImportContent.h/.m`, `WDZipArchive.h/.m`, `WDBookMedia.h/.m`, `WDImagePreviewViewController.h/.m` | 基于 `libz` 的只读 ZIP 解包与分章流式入库（EPUB 图文 / HTML / MD），兼容 `<svg><image>` 封面插图、HTML4 命名实体映射、Base64 空白容错与 HTML `<title>` 提取；`WDBookMedia` 通过单并发 `NSOperationQueue` + `ImageIO` 降采样（最长边上限 2048px）+ 24 MiB / 64 张 `NSCache` LRU 缓存 + SHA-256 资产校验防 OOM；`WDImagePreviewViewController` 支持缩略图秒开与异步高清缩放预览 |
| **局域网传书** | `WDWiFiTransferServer.h/.m`, `WDWiFiTransferInbox.h/.m` | 前台按需启停的纯 POSIX Socket HTTP/1.1 极简上传服务器：仅监听 `en0` 私有 IPv4，支持 4 位数字 PIN 或可选局域网免口令模式（`Host`/`Origin` 校验，10 分钟自动超时）；通过 self-pipe 安全唤醒并在工作线程关闭监听 fd 消除竞态，重试 `EINTR`；`WDWiFiTransferInbox` 原子发布并分流：电子书入库、`WDDI` 词典入 `dictionaries/`（上限 16 本，触发 `WDDictionaryCatalogChangedNotification` 实时刷新）、`frequency.json`/`coca20000.json` 与 `wordbook.yaml`/`import.json` 经 iPad 端确认后生效，离开设置页后继续完成已接收队列入库 |
| **存储与诊断** | `WDStorage.h/.m`, `WDBenchLogger.h/.m` | 全量 SQLite 读写与校验中心：内置双端统一 336 项不规则词表规则词形引擎（`headwordCandidatesForWord:`）、独立 `frequency.json` 内存快照缓存、高频语句预编译缓存、轻量离线 SRS 算法（`12h/2d/6d/15d`，`lookup_count >= 3` 折半）与最多 3 条去重多例句合并；`WDBenchLogger` 仅在环境变量 `WD_NATIVE_BENCH=1` 时记录性能指标，不输出用户隐私 |
| **升级守卫** | `layout/DEBIAN/preinst` | `dpkg` 安装或升级前安全检查并终止旧版 `WordDrizzle` 进程（先 `TERM` 后 `KILL`），避免覆盖运行中二进制；内容由固定 SHA-256 与 LF 换行锁定 |

### 5.2 线程与并发隔离模型

- **主线程（UIKit）**：仅执行渲染、手势与轻量内存计算；不直接执行跨书同步、全书导入、图片解码或大查询；滚动期间延迟章节装饰与离屏查询，保证 60fps 流畅度。
- **后台队列解耦**：将耗时的收件箱批量导书、生词率抽样估算（带 `sqlite3_progress_handler` 取消钩子）与设置/统计轻量查询按职责拆分调度，避免批量导书阻塞设置页与统计页交互。
- **单书阅读器线程隔离**：`WDStorage` 实例的 SQLite 句柄严格归属创建线程；收到 `WDDictionaryCatalogChangedNotification` 时仅置脏标记并在所属线程惰性重开；图片解码队列（`WDImageQueue`，`maxConcurrentOperationCount = 1`）与书内搜索仅传递不可变 `bookID`/`bookURL` 并在工作线程独立只读打开连接。

---

## 6. 跨端数据架构与同步契约

### 6.1 三库分离 SQLite + 独立词频表模型（SQLite 均使用 `PRAGMA user_version = 1`）

原生端通过 `PRAGMA application_id` 严格区分 SQLite 用途，绝不依赖文件名或后缀：

| 资产类别 | 标识 | 沙盒路径 | 读写属性 | 核心结构与规则 |
| --- | --- | --- | --- | --- |
| **单书内容库** | `WDCT` (`0x57444354`) | `Documents/WordDrizzle/books/[<folder>/]*.sqlite` | 只读（每书独立替换） | `meta`、`chapters`、`paragraphs`、`dictionary`；原生直导图文扩展 `assets`、`asset_placements`；支持一级物理子目录与书架文件夹双向同步 |
| **共享大词典** | `WDDI` (`0x57444449`) | `Documents/WordDrizzle/dictionary.sqlite` 及 `dictionaries/*.sqlite`（最多 16 本） | 只读（双轨独立选配） | `dictionary(headword PK, lemma, freq_rank, brief_zh, detail_text)` + `lemma` / `freq_rank` 索引 |
| **独立词频表** | UTF-8 JSON（上限 32 MiB） | `Documents/WordDrizzle/frequency.json` | 原子替换只读快照 | 兼容 Web `coca20000.json`、精简 `{"word": rank}` 及数组三种格式；启用独立表后精确查原文词形，未收录归第 4 档。仅无可用独立表时采用词典排名 |
| **个人学习库** | `WDST` (`0x57445354`) | `Documents/WordDrizzle/user_state.sqlite` | 唯一可写 | v1 核心表：`vocab`、`reading_progress`；事务增量扩展：`vocab.lookup_count`、`vocab.book_title`、`folders`、`book_meta`、`vocab_events`、`reading_sessions`、`bookmarks` 及本地缓冲表 `pending_lookups` |

### 6.2 身份标识与定位锚点

- **书籍身份（`book_id`）**：`SHA-256("worddrizzle.epub-text.v1\n" + JSON.stringify(chaptersParagraphs))`（64 位小写 Hex）。文件名、压缩方式、封面/插图变化或词表替换均不改变 `book_id`。Web 端匿名阅读会话使用 64 个 `0` 表示无书籍关联。
- **文本定位锚点**：跨端统一采用 `(book_id, chapter_index, char_offset)`，其中 `char_offset` 按 **UTF-16 代码单元**计算（章节内段落以单个 `\n` 拼接，每章从 0 起算），与 JavaScript 字符串索引及 iOS TextKit `NSRange` 天然对齐。
- **词条规范化（`word_key`）**：`NFC → trim → lowercase → NFC`，评级严格限定为 `'1' | '2' | '3' | '4' | '5' | 'w' | 'i'`。

### 6.3 跨端交换协议（严格 JSON v2 + 7 列 Anki CSV + YAML）

由 `services/nativeSync.ts` 与 `ios9-native/Sources/WDExchange.m` 双向严格实现（仅接受 `format_version: 2`，明确拒绝 `format_version: 1`；SQLite `PRAGMA user_version = 1` 与 `book_id` `v1` 前缀不变）：

- **确定性校验**：拒绝非法原型、缺失/多余字段、JSON 重复键、孤立 UTF-16 代理单元、NUL 字符、非法时间戳或不完整锚点（`book_id / chapter_index / char_offset` 必须全有或全无）。`vocab` 行支持可选 `book_title`（省略为 `null`，胜方缺失时保留另一方书名）。
- **合并语义（`mergeNativeSync`）**：
  1. **只增不删**：输入中缺行永不解释为删除。
  2. **按时间戳决胜**：`vocab` 与 `reading_progress` 按 `updated_at` 取新；`folders` 与 `bookmarks` 按 `created_at` 取新；`book_meta` 按 `last_opened_at` 取新；时间戳相同时保留本地并记录冲突。
  3. **单调计数器**：`vocab.lookup_count` 独立取 `max(local, incoming)`，不累加也不误报评级冲突。
  4. **历史表多重集去重**：`vocab_events` 与 `reading_sessions` 的自增 `id` 仅单设备唯一，合并时按除 `id` 外的规范载荷多重集抵消，保留两端重复次数较大值，冲突 `id` 自动顺延重排。
  5. **备份前置**：导入前必须先写入只读备份（原生端 `exports/backup-*.json`、Web 端冻结快照），备份失败中止写库；原生端采用基线快照 CAS（`applyState:ifUnchanged:error:`）防并发覆盖。
- **双端统一导出格式**：
  - **7 列 Anki CSV**：`Word,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt`（带 UTF-8 BOM），双端均支持按学习中/顽固词筛选与基于时间戳的增量导出；
  - **YAML 词书**：Web 与 iOS 9 原生端均支持 `words:` 格式的词汇评级导入与导出。

### 6.4 离线预处理管线（`scripts/prepare-native-db.mjs`）

基于 Node.js 24 内置 `node:sqlite`（`DatabaseSync`），零原生 C++ 编译依赖，使用 `BigInt` 精确比对文件 inode 防止 NTFS 别名精度丢失，支持三条独立制库模式（均先在同文件系统临时目录落盘校验后再原子重命名替换）：

1. **制书（`--sample` / `--epub`）**：流式解压校验 EPUB（上限 128 MiB），生成 `WDCT` 内容库并初始化/保留 `WDST` 状态库。
2. **StarDict 转库（`--idx` + `--dict`）**：常驻 32 位索引（上限 128 MiB），按偏移分段读取 `.dict`（上限 4 GiB，单释义上限 8 MiB），自动提取词频标注与极简中文释义，支持叠加外部 `--frequency coca.json`。
3. **MDX 转库（`--mdx`）**：纯 JS 解析未加密 MDX 1.2 / 2.0（存储块与 zlib 块 + Adler-32 校验），保留原始 HTML 供原生惰性详查，剥离标签生成行间纯文本简释。

---

## 7. 构建、测试与云端 CI 安全门禁

| 脚本 / 工作流 | 职责与核心校验项 |
| --- | --- |
| `scripts/smoke-guard.mjs` | 隐私与静态红线守卫：拦截私密目录/个人书/词典/`.env` 入库；强校验 `ios9-native` 23 个模块 + `main.m` + `layout/DEBIAN/preinst`（固定 SHA-256 与 `100755` 权限）、`Info.plist`（禁止权限声明/ATS/文件共享）、`Makefile`、`control`、`sample_content.sqlite` 固定 SHA-256 及 iOS 10+ 禁用 API 黑名单 |
| `scripts/audit-ios9-deb.mjs` | 支持 `--source-only` 与 `--deb` 双模式：解析 `ar`/`tar`（强制校验 `gzip` 成员 `control.tar.gz`/`data.tar.gz` 与 `preinst`、不解压落盘防路径穿越）、校验 `md5sums`、`Info.plist`、薄 `arm64` Mach-O 头、`LC_VERSION_MIN_IPHONEOS = 9.0.0`、未定义符号/ObjC Selector 黑名单、以及 iOS 9 必需的 `ldid` SHA-1 Ad-hoc `CodeDirectory` 与逐页哈希封签 |
| `services/__tests__/` | 单元测试：`ios9-native` 覆盖 `core.test.ts`、`headwords.test.ts`（跨端 336 项不规则词表一致性）、`nativeSync.test.ts`（JSON v2 校验/合并/拒绝 v1/SQLite 迁移与制库）；`main` 另覆盖 `lemmatizer.test.ts`、`migration.test.ts`（Dexie v3→v4）、`srs.test.ts`、`stats.test.ts` |
| `scripts/test-browser.mjs` / `test-ipad.mjs` / `bench-ipad.mjs` / `test-local-dictionary.mjs` | Playwright Chromium / WebKit 端到端回归测试、本地词典预览验收与无头微基准 |
| `.github/workflows/ci.yml` | 手动全量校验（Action 固定 SHA）：`smoke-guard` → `typecheck` → `npm test` → `npm run build` → `npm run build:ipad` |
| `.github/workflows/ios9-native.yml` | 零 WSL 云端编译流水线（Action 与工具链均固定 SHA-256）：先跑 `source-only`（含 CRLF `control` 回归），再在 `ubuntu-latest` 使用固定版本 Theos + LLVM + `ldid` + iPhoneOS 9.3 SDK（自动修补 `liblaunch.dylib` 悬空符号）编译 `arm64` `.deb`（`-fobjc-arc -fno-objc-exceptions`）并执行 `audit-ios9-deb.mjs` 后仅归档 `.deb`/`.sha256`/`build-audit.md` |
| `.github/workflows/nightly_smoke.yml` | PR 评论 `/smoke` 触发的自动化冒烟门禁（Action 固定 SHA，拒绝 Fork PR），依次执行隐私守卫、构建单测、iPad E2E、Web E2E 与 SQLite/Bench 可选阶段 |

---

## 8. 架构边界与已知限制

1. **双端分支与同步边界**：PC Web（`main`）与 iOS 9 原生（`ios9-native`）保持分支隔离，统一通过 JSON v2、YAML 词书与 7 列 Anki CSV 交换数据；Web 端仅交换生词、词汇事件与匿名阅读会话（`book_id` 为 64 个 `0`），不与 iOS 原生端同步本地书架、书签及单书阅读进度。
2. **PC Web 与轻量版遗留存储**：PC Web 端 IndexedDB 沿用 `OpenDialectDB`（当前 v4）名称以兼容早期用户数据；`Library.tsx` 书籍去重键为 `${file.name}-${file.size}`，与原生端基于正文内容的 SHA-256 `book_id` 独立。
3. **隐私与分发边界**：仓库不包含正式 `LICENSE`（对外表述为“源码公开，拟采用非商业许可”），且严禁提交任何个人电子书、大词典、学习状态库或 Apple SDK。
