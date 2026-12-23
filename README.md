# WordDrizzle

一款在浏览器本地运行的英文 EPUB 阅读器。阅读时可以点词查义、标记熟悉度、给短语加高亮，也可以带着自己的词书换一本书继续读。

[系统架构文档](docs/ARCHITECTURE.md) · [跨端数据规范](docs/specs/cross-platform-schema-v1.md) · [原生制库、传书与同步指南](docs/guides/ios9-native-build-and-sync.md)

| 分支 | 使用场景 |
| --- | --- |
| [main](https://github.com/fuchenw/WordDrizzle/tree/main) | 现代浏览器，完整的 EPUB 阅读、独立生词本与离线 SRS 复习、统计页、Web Speech 朗读与 JSON v2 同步（PC Web 主干） |
| [ipad-ios9](https://github.com/fuchenw/WordDrizzle/tree/ipad-ios9) | 面向 iOS 9.0 Safari / 离线查看器的轻量文字版，生成单文件 HTML |
| [ios9-native](https://github.com/fuchenw/WordDrizzle/tree/ios9-native) | 面向越狱 iPad iOS 9.0 的 Objective-C / UIKit / TextKit / SQLite 原生 App（当前 **v0.8.2**），支持多格式直导图文、独立词频表、多词典双轨、任意短语划词、离线 SRS、矢量学习统计与局域网传书 |

## iOS 9.0 原生 App（`ios9-native` · v0.8.2）

面向越狱 iPad（iOS 9.0+ / arm64）的零第三方依赖原生 Objective-C 应用（UIKit / TextKit / CoreGraphics / ImageIO / AVFoundation / QuartzCore / SQLite / libz），离线运行，数据完全本地化。

### 核心功能（v0.8.2）

- **Web 风格网格书架与实机文件夹同步**：响应式 `UICollectionView` 卡片网格（横屏 4 列 / 竖屏 3 列，纸色/纯白/夜间自适应并同步导航栏/状态栏主题），支持封面缩略图、阅读进度与预估生词率徽标、书架文件夹与 `books/` 子目录双向同步及删书（保留已学生词）。
- **独立完整设置页**：对齐 PC Web 版设置体系，支持词频门槛（`全部 / 3k+ / 6k+ / 10k+ / 20k+`，对应非线性 0–4 档且未收录直落 4 档）、译/频/词三开关、按评级隐藏行间译文（`仅 w/i`、`5/w/i`、`3–5/w/i`）、译文与查词卡字号/颜色、词频与生词 `1–5/w/i` 双调色板（含自定义 Hex 编辑）、点击翻页/连续滚动双模式与沉浸全屏。
- **原生直导 EPUB（含图文）/ HTML / MD**：支持系统「用 WordDrizzle 打开」、收件箱自动扫描与后台分章流式入库；兼容 `<svg><image>` 封面插图与常见 HTML4 命名实体；正文插图采用 `ImageIO` 降采样 + LRU 缓存防 OOM，支持点击大图缩放预览。
- **独立词频解耦、统一词形与多词典双轨**：支持独立 `frequency.json`（兼容 Web 版 `coca20000.json`，与词典彻底解耦）；内置与 Web 端逐项一致的 336 项不规则词表规则词形引擎；电脑端 `scripts/prepare-native-db.mjs`（Node 24 内置 `node:sqlite`，零原生编译依赖）可将 EPUB、StarDict 或 MDX 转为标准 `.sqlite`；iPad 端支持「行间极简词典（单选保 60fps）」与「点击详查词典（多选排序切换，异步详查缓存）」双轨分离。
- **阅读与学习闭环增强**：长按 0.35s 自由划选任意长度短语（上限 512 UTF-16 代码单元）高亮并自动复制原文、最多 3 条去重多例句与来源书名保留、离线单词/原句朗读（`AVSpeechSynthesizer`，支持美/英口音与语速）、查词频次与顽固词排序、轻量无表结构改动的离线 SRS 间隔复习与抽认卡自测、书内全文检索与书签、单书预估生词率体检。
- **学习进度可视化**：纯 `CoreGraphics` + `CAShapeLayer` 矢量自绘统计页（KPI 概览、7/30/90 天词汇掌握变化堆叠面积图、评级分布环形图、12 周阅读活跃热力图）。
- **局域网 Wi-Fi 传书与严格 JSON v2 同步**：设置页一键开启局域网 HTTP 传书服务（4 位数字 PIN 或可选局域网免口令），浏览器拖拽上传 `.epub` / `.html` / `.md` / `.sqlite` / `frequency.json` / `coca20000.json` / `wordbook.yaml` / `import.json` 自动归类入库；支持严格跨端同步协议 **JSON v2**（含 `book_title`，已移除 v1）、Web 兼容 `wordbook.yaml` 导入与导出、以及 7 列过滤/增量 Anki CSV 导出（导入前强制自动备份）。

### 电脑端预处理与打包

```sh
# 预处理 EPUB / 词典 / MDX 为原生 SQLite（需 Node.js 24+）
node scripts/prepare-native-db.mjs --help

# 源码与元信息静态审计
node scripts/smoke-guard.mjs
node scripts/audit-ios9-deb.mjs --source-only --report build-audit.md
```

云端 `.github/workflows/ios9-native.yml` 使用固定版本 Theos + iPhoneOS 9.3 SDK 自动交叉编译 arm64 `.deb` 并执行五项二进制静态审计。

## iOS 9.0 轻量版

此分支保留现代版，并额外提供面向旧 iPad Safari 的单文件文字阅读器。使用 Node.js 22.12+ 或 24 在电脑上构建，不需要在 iPad 上安装 Node 或修改系统。

```sh
git clone --branch ipad-ios9 https://github.com/fuchenw/WordDrizzle.git
cd WordDrizzle
npm ci
npm run build:ipad
npm run preview:ipad -- --lan
```

在同一可信 Wi-Fi 下，用 iPad Safari 打开终端打印的电脑局域网地址，端口默认为 9090。预览服务只提供构建出的 HTML，按 Ctrl+C 停止。省略 `--lan` 时仅本机可访问。也可以把 `dist-ipad/index.html` 放到 iPad 已有的本地 HTTP 服务器，通过固定地址打开。文件预览器可能不执行脚本。

### 带上自己的书

默认构建包含两节原创短文，不带词典。若旧系统的文件选择器不能选择 EPUB，可以在电脑上将书打进同一个 HTML。以下命令会覆盖上次的构建文件。

```sh
npm run build:ipad -- "data/book.epub"
npm run build:ipad -- --with-dictionary "data/book.epub"
```

第二条命令需要自备 `public/data/coca20000.json`，格式见下文。生成的文件含所选书籍及启用的词典，任何能访问预览地址的人都能取得这些内容。请仅在可信网络中使用，勿公开上传。旧设备内存有限，建议一次打包一本。

### 阅读与备份

- 点击单词查义并评级。设置中可改字号、词频门槛和行间释义。英文词形使用简单规则，不载入大型 StarDict。
- 按 EPUB 阅读顺序逐节解析 XHTML，只显示文字。长章节按约 1,300 个字符分段，支持上下页和跳节。忽略插图、复杂版式及书内脚本，不支持 DRM 或桌面版 CFI 短语标注。
- 进度以文件名和字节数识别，保存在当前站点的 localStorage。临时打开的书只在内存中，下次需重选文件。浏览器无法持久保存时会提示。轻量版与现代版不会自动同步。
- 在“阅读设置 · 词书”复制 JSON 备份，或粘贴简单 YAML / JSON 后合并。合并会更新同名词条。文件换名、切换地址、清除站点数据可能导致进度不可见。

### 兼容性验证

构建时用 Acorn 以 ES5 语法检查完整脚本，包括 JSZip。测试需电脑已安装 Chrome，并运行 `npx playwright install webkit` 后执行 `npm run test:ipad`。测试使用现代 Chromium、WebKit 及触控模拟，禁用部分新 API，检查打开书籍、翻页、重载、词书和错误恢复。

已在 iPad Air 2 的 iFile 网页查看器中打开轻量版并完成首轮按钮触控对照。iOS 9.0 Safari 兼容性和真机查词、评级、翻页的响应时间仍待单独验证。

## 现代版开始阅读

安装 Node.js 22.12+ 或 24，然后运行以下命令。

```sh
git clone https://github.com/fuchenw/WordDrizzle.git
cd WordDrizzle
npm ci
npm run dev
```

打开终端显示的地址。在 **Library** 选择 **Import EPUB**，导入一本无 DRM 的英文电子书。点开书籍，选中单词或短语后标记熟悉度。在 **Data** 中调整阅读等级、颜色、快捷键和词书。

- 默认快捷键 `A` 开关注音，`S` 开关词频高亮，`D` 开关词书高亮。
- 鼠标悬停于单词时，按 `1` 到 `5` 评级，`W` 标为已掌握，`I` 忽略。后两种状态隐藏注音。
- 支持 JSON 与简易 YAML 词书。导入会替换原词书，建议先导出备份。无有效词条的文件不会覆盖已有记录。

## 本地词典

**仓库不附带词典、私人词书或电子书。** 无词典也能阅读和标词。需要行间释义、词频高亮或查词时，可自行准备有权使用的数据。

| 文件 | 用途 |
| --- | --- |
| `public/data/coca20000.json` | 以小写原形为键的 JSON 对象。每个值包含 `lemma`、从 0 到 4 的 `level` 和字符串 `definition` |
| `public/<folder>/<baseName>.idx` 和同名 `.dict` | 可选 StarDict 词典。目录与文件名在 `constants.ts` 的 `AVAILABLE_STARDICTS` 中配置 |

StarDict 需要按小写词头排序的 32 位索引和 UTF-8 纯文本释义。首次查询加载索引。支持 HTTP Range 的服务器只传输命中词条的释义，否则可能下载完整词典。添加文件后刷新页面。

`npm run build` 先检查 TypeScript，再把应用编译到 `dist/`。构建不会复制 `public/`。若在自己的服务器上使用词典，请在构建后单独放入 `dist/public/` 下的对应目录。请勿公开提供无权分发的数据。

## 数据与隐私

书籍、阅读位置、标注和词书存放在当前浏览器的 IndexedDB。为保留旧版用户的数据，数据库继续使用 `OpenDialectDB`。使用原有协议、主机、端口和浏览器配置即可读取原书架。更换设备或清除网站数据前，请另行保留原书并导出词书。词书导出不包含阅读进度和标注。

本项目不需要 API 密钥。开发服务默认只监听本机。不要将开发服务暴露到公网。请将本地资料放在已忽略的 `data/` 或 `public/` 下，提交前检查文件清单。

## 开发与验证

- `npm test` 覆盖设置事务、词书解析、词形处理和词典索引。
- `npm run test:browser` 需要已启动的开发服务和本机 Chrome。默认访问 `http://127.0.0.1:3000`，可用环境变量 `APP_URL` 和 `BROWSER_CHANNEL` 覆盖。测试会生成临时 EPUB 并使用隔离的浏览器会话。
- `npm run preview` 预览生产构建。

`components/` 包含书架、阅读器和设置界面。`services/` 将 IndexedDB 事务、设置归一化、选区、注音排版、词书和词典索引分开。React 按需加载阅读器与设置页面，Tailwind 样式在构建时生成。
