# GPT Dot (`@狗蛋`) 跨轮任务队列与自动化契约 · 原生 iOS 9 App 专线 (`v1.2`)

> 本文件仅用于 **`ios9-native` 分支（iOS 9.0 原生 Objective-C / UIKit / TextKit / SQLite App）** 的单 PR 连续无人值守自动接力（`N1–N5` 已合入，本轮 `C1 → C2`，`N6` 保持人工锁定）。
> - 三分支长期定位：`main`（PC Web） / `ipad-ios9`（iOS 9 单文件 HTML） / `ios9-native`（越狱 iPad iOS 9.0 原生 App）。
> - 背景与架构契约见 [docs/WordDrizzle-Execution-Plan.md](../WordDrizzle-Execution-Plan.md) 与 [docs/specs/cross-platform-schema-v1.md](../specs/cross-platform-schema-v1.md)。

---

## 0. 全局战略、预算与双闸门

### 0.1 战略聚焦
- 本专线专注将已有 MVP 原生样机升级为**可从纯粹学语言角度主力使用的 iOS 9.0 原生阅读器**：
  1. **离线挂载 StarDict 大词典**（`dictionary.sqlite` 独立只读索引，解决 HTML 体积天花板）；
  2. **多书书架与三库分离持久化**（`books/*.sqlite` + `dictionary.sqlite` + 全局 `user_state.sqlite` 跨书共享词书与原句上下文）；
  3. **阅读体验对齐 PC Web**（纯 TextKit 单词正下方居中译文与防重叠 + `译`/`频`/`词` 3 键实时开关 + 真实目录 + 主题字号）；
  4. **生词原句复习与跨端 JSON v1 同步**；
  5. **Windows 预处理工具链与云端 Theos 审计完备**。
- 全部云端校验由 GitHub 托管 `ubuntu-latest` Runner 执行（公开仓库免费额度），**不依赖本地 Codex、不依赖 Windows WSL、不要求人工碰真机**。

### 0.2 双闸门硬锁定区
1. **`[GATE_GEMINI]`（主策划中继关口，仅主策划 Gemini / 人类主人可解锁）**：
   - 位于 `N3` 之后的 **`G_N1`**：当 `N1 ~ N3`（大词典预处理、三库书架、TextKit 词下译文与 3 开关）落地并通过云端验收后，暂停推进 `N4`，由主策划 Gemini 审查原生内存管理、`WDGlossLayoutManager` 绘制安全性、iOS 9.0 API 兼容性及隐私合规后发表 `@狗蛋 交接放行`。
2. **`[BLOCKED_BY_OWNER]`（终局硬锁，仅人类主人可解锁）**：
   - **`N6` 仍为 `[BLOCKED_BY_OWNER]`**：本轮仅将 `.deb` 云端构建与静态二进制审计提前至 `C1 → C2`；N1–N5 历史记录及 N6 原始条目保留。SHA-256 人工核对、安装与真机实测仍由主人负责，不能以构建成功代替真机结果。

### 0.3 本地 Codex 四重预算与救援策略（已禁用，纯云端推进）
> 本专线采用纯云端 GPT Dot 推进 + 主策划 Gemini 双时机介入；本地 Codex 预算显式锁死为 `0`。

```yaml
track_mode: cloud_only            # 纯云端 GPT Dot 推进 + 主策划 Gemini 双时机介入
codex_budget:
  max_local_calls: 0              # 禁用高单价本地 Codex
  max_local_tokens: 0             # 累计 Token 上限为 0
  max_step_minutes: 0
  max_same_step_retries: 3        # 单棒云端失败最多自愈重试（第2次触发 Gemini 诊断）
rescue_policy: gemini_first       # 第2次连续失败由 CI 挂起请求主策划 Gemini 诊断并交接放行
allow_runner_push_feat: false     # 禁止 Runner 主动向功能分支推代码
```

---

## 1. 单 PR 连续自动接力与安全刹车铁律

1. **单 PR 连续滚动推进**：
   - 基于 `origin/ios9-native`（`7e2087a`）维护唯一工作分支 `feat/worddrizzle-ios9-cloud-build` 及唯一一个指向 `ios9-native` 的 Draft PR。
   - 按 `N1 → N2 → N3 → G_N1 → N4 → N5 → C1 → C2 → N6` 顺序严格推进，**不要做完一棒就停工等人类传话**。
   - **每次推送前**跑通全套云端前置校验与离线回归：
        `node scripts/smoke-guard.mjs && node scripts/audit-ios9-deb.mjs --source-only --report /tmp/ios9-audit.md && npm run typecheck && npm test && npm run test:sqlite && npm run build && npm run build:ipad && BROWSER_CHANNEL=bundled npm run test:ipad`；
   - 仅向 `feat/worddrizzle-ios9-cloud-build` 推送。C1 提交后按 §2 发蓝卡，分别跟踪 `.github/workflows/nightly_smoke.yml` 和 `iOS 9 native audit`。仅接受本 PR 主人或 GitHub Actions 机器人的 `@狗蛋 实机验收通过`、`@狗蛋 实机验收失败`、`@狗蛋 交接放行` 指令；核对分支、提交与运行，忽略过期、重复回执及引用文字。
   - C1 回归通过即进入 C2，不等待人工转述。核实 `source-only` 与 `package` 均成功、五项二进制审计全过且安装包产物已上传后，再将 C1、C2 标为 `[DONE]`，附短 SHA、Actions Run 链接与审计摘要。提交看板后发最后一次蓝卡；末次回归也须成功，不能把跳过构建或普通回归当成出包成功。
   - 验收失败或 `package` 报错时，按对应运行日志定位，修复后重跑全套校验、推送并重验。同一棒同因连续失败两次或出现 `GEMINI_RESCUE_NEEDED` 时暂停，待 Gemini 诊断且收到明确的 `@狗蛋 交接放行` 再继续；机器人提示中引用的口令不是放行。

2. **以下情况发黄色卡片（全文严禁出现 `/smoke`）**：
   - C1、C2 均为 `[DONE]`，最终回归通过，触及 `N6 [BLOCKED_BY_OWNER]`，收工交卷；
   - 触发主策划救援时暂停，注明失败原因与待确认事项；
   - 同一棒因同一根本原因连续失败达到 3 次；
   - 触及隐私红线、架构冲突或不可恢复阻塞，必须由人类主人裁决。

3. **工程红线与避坑铁律（必读）**：
   - **严禁推送 `main` / `ipad-ios9` / `ios9-native` 基线分支，严禁 `git push --force`**。
   - **严禁触碰现代版 UI (`App.tsx`、`components/`) 与 `dist-ipad/WordDrizzle.html`**；本轮也禁止改动 `ipad/`。工作流同步到 `main` 由主人在合入后单独执行。
   - **原生源文件登记联动铁律**：`scripts/smoke-guard.mjs` 会严格校验 `ios9-native/` 全部受追踪文件清单！调整框架或增删 `ios9-native/Sources/` 下的 `.h` / `.m` 文件时，**必须在同一提交内同步登记到以下 3 处**：
     1) `ios9-native/Makefile` 的 `WordDrizzle_FILES`（仅 `.m`）或 `WordDrizzle_FRAMEWORKS`；
     2) `scripts/smoke-guard.mjs` 的 `nativeSources` / `requiredNative` 或框架白名单；
     3) `scripts/audit-ios9-deb.mjs` 的源码扫描与审计清单（若其校验文件列表）。
   - **`sample_content.sqlite` 哈希铁律**：`scripts/smoke-guard.mjs` 校验 `ios9-native/Resources/sample_content.sqlite` 的精确 `sampleSha256`。如无必要不要改动该样本库；若因 schema 扩展必须重新生成合成样本库，**必须同步更新 `sampleSha256` 并确保只含合成示例内容（零隐私数据）**。
   - **iOS 9.0 原生兼容与零外部依赖铁律**：仅使用系统内置 `Foundation`、`UIKit`、`CoreText`、`CoreGraphics`、`libsqlite3`（ARC `-fobjc-arc`）；严禁引入第三方框架或 Swift；严禁裸用 `safeAreaLayoutGuide`、`safeAreaInsets`、`UIImpactFeedbackGenerator`、`UIGraphicsImageRenderer`、`UIWindowScene`、`UIScene`、`systemBackgroundColor`、`labelColor`、`NSISO8601DateFormatter` 等 iOS 10+ API（使用时间/样式需写 iOS 9 兼容实现如 `NSDateFormatter` + POSIX locale）。
   - **Node 24 零编译依赖铁律**：`scripts/prepare-native-db.mjs` 等预处理脚本继续使用 Node 24 原生内置 `node:sqlite`（`DatabaseSync`），严禁引入 `better-sqlite3` 或 `sqlite3` 等 C++ 原生包。
   - **专属隔离目录与隐私铁律**：**严禁 GPT Dot 及任何子 Agent 读取、遍历、引用或提交 `local_private/`、`runtime/`、`data/`、`public/` 下的任何文件**；禁止读取或提交仓库内的 `.deb`、`.sdk`、非样本 `.sqlite*`；SDK 与新产物仅限云端 Runner 临时目录内的构建和审计。严禁提交任何 `.epub`、`*.dict`、`*.idx`、`*.deb`、`*.sdk/` 或除 `ios9-native/Resources/sample_content.sqlite` 外的任何 `.sqlite*`。
   - **真实性红线**：未用合规 Apple SDK 编译且未在真机安装运行前，严禁宣称“真机安装成功”或“真机实测提速”，必须分别报告源码、Node SQLite、云端真编译、包审计与真机结果。

---

## 2. PR 评论视觉区分规范

1. **正常交付 / 触发云端验收（蓝色高亮卡片，末尾单独一行 `/smoke`）**：
   ```markdown
   > [!NOTE]
   > ### 🤖 [GPT Dot · @狗蛋] C<编号> <一句话标题>
   > **分支**：`feat/worddrizzle-ios9-cloud-build`（`<短SHA>`）｜ **动作**：提交 C<编号>，发起云端验收

   - **改动要点**：...
   - **云端自测**：...（分别注明源码检查、实际构建、二进制审计与产物状态；真机安装和实测留待 N6）

   /smoke
   ```

2. **全队列收尾 / 救援暂停 / 连续失败达上限 / 红线阻塞停工（黄色高亮卡片，全文严禁出现 `/smoke`）**：
   ```markdown
   > [!WARNING]
   > ### 🛑 [GPT Dot · @狗蛋] 已停工，等待人工确认
   > **分支**：`feat/worddrizzle-ios9-cloud-build`（`<短SHA>`）｜ **原因**：<触及 N6 人工闸门 / 连续失败达上限 / 红线阻塞>

   - **已落地里程碑**：改动文件、通过的 Actions Run 链接、产物名称与审计结果（仅列已核实项）。
   - **需要人工确认/阻塞点**：交卷后由主人同步工作流到 `main`，核验校验和后自行安装、实测。
   ```

---

## 3. 连续任务看板（N1–N5 → C1 → C2 → N6）

| 棒次 | 执行域 | 类别 | 目标与核心体验升级 | 状态 | 文件白名单、模块落点与验收要求 |
|---|---|---|---|---|---|
| **N1** | `[CLOUD]` | 大词典与多书预处理 | **扩展 `prepare-native-db.mjs` 支持 StarDict `.idx`/`.dict` → 独立 `dictionary.sqlite`、EPUB 真 TOC 解析与多书目录契约** | `[DONE]` | 白名单：`scripts/prepare-native-db.mjs`、`services/nativeSync.ts`、`services/__tests__/nativeSync.test.ts`、`docs/specs/cross-platform-schema-v1.md`、`docs/guides/gpt_dot_task_queue.md`；**① StarDict 入库**：支持 CLI 子命令/参数将 StarDict `.idx`+`.dict` 转为独立只读 `dictionary.sqlite`（`dictionary(headword PRIMARY KEY, lemma, freq_rank, brief_zh, detail_text)` + 索引，兼容可选 COCA 词频融合）；**② 真 TOC**：解析 EPUB2 `toc.ncx` 与 EPUB3 `nav` 将章节真实标题写入 `chapters.title`；**③ 多书与三库目录契约**：规范 iPad 沙盒目录布局（`Documents/WordDrizzle/books/*.sqlite`、`Documents/WordDrizzle/dictionary.sqlite`、`Documents/WordDrizzle/user_state.sqlite`），写入 `cross-platform-schema-v1.md`；**④ 单测**：在 `nativeSync.test.ts` 补合成 StarDict 转换、真 TOC 章节标题与多书共享 `user_state.sqlite` 用例，`npm run test:sqlite` 与 `npm test` 全绿；**实现 `9e45c30`**：云端源码审计、TypeScript、Node 测试 16/16、SQLite 10/10、ES5 构建及 Chromium/WebKit 无头回归通过。未使用 Apple SDK、未在 iPad 安装；N6 仍锁定。 |
| **N2** | `[CLOUD]` | 三库挂载与书架首页 | **扩展 `WDStorage` 支持扫描多书与挂载外部 `dictionary.sqlite`，新增 `WDBookshelfViewController` 书架首页** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 三库分离与热切换**：升级 `WDStorage` 支持扫描 `Documents/WordDrizzle/books/*.sqlite` 列出本地书籍元数据（含标题、作者、章节数、上次阅读进度，空目录时保留内置 `sample_content.sqlite` 兜底），支持按需只读挂载共享 `Documents/WordDrizzle/dictionary.sqlite`（优先查大词典、未命中回退当前书内 `dictionary` 表，并实现轻量英文词形还原查询），全局 `user_state.sqlite` 跨书复用生词、原句上下文与各自 `book_id` 进度；**② 多书书架**：新增 `WDBookshelfViewController.h/.m`（展示书架列表、最近阅读章节提示、下拉/按钮刷新书架、顶部「生词本」与「导入同步」入口），`AppDelegate` 挂载 `UINavigationController` 导航栈；**③ 合规登记**：同步更新 `ios9-native/Makefile` 与 `scripts/smoke-guard.mjs`（`nativeSources`），保证 `smoke-guard` 与 `audit-ios9-deb.mjs --source-only` 通过；**实现 `6751320`**：云端源码审计、Node 16/16、SQLite 10/10、ES5 构建及 Chromium/WebKit 无头检查通过；原生编译与安装留 N6。 |
| **N3** | `[CLOUD]` | 词下译文与阅读对齐 | **纯 TextKit `WDGlossLayoutManager` 实现词下居中译文与防重叠，升级阅读器单行顶栏、`译/频/词` 3 开关与主题字号** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 词下居中译文**：新增自定义 `NSLayoutManager` 子类 `WDGlossLayoutManager.h/.m`，利用 TextKit 字形排版信息在需显示译文的单词正下方居中绘制简明中文释义，并按词边界横向碰撞检测自动隐藏重叠译文，配合 `NSParagraphStyle` `lineSpacing` 预留行间空间，完全兼容 iOS 9.0 `CoreGraphics`/`UIKit`；**② 3 键开关与状态**：阅读器顶部紧凑栏支持返回书架、真实目录章节弹窗/列表切换、一键实时切换 **`译`（行间译文）/ `频`（词频底色）/ `词`（生词底色）**，切换仅重绘属性不丢当前 `firstVisibleUTF16Index` 锚点，偏好持久化至 `NSUserDefaults`；**③ 查词与主题**：支持纸色/纯白/夜间三种护眼配色与字号调节；点词底部浮层展示大词典详尽释义（可滚动）、自动提取当前完整英文原句并随 `1–5/w/i` 评级存入 `user_state.sqlite` 后即时刷新局部高亮与译文；同步登记至 `Makefile` 与 `scripts/smoke-guard.mjs`；**实现 `ead922b`**：源码审计、Node 16/16、SQLite 10/10、ES5 及 Chromium/WebKit 无头回归通过；合成排版模拟不是 UIKit 实测，原生编译、排版和滚动锚点留 N6。 |
| **G_N1** | `[GATE_GEMINI]` | **中继关口** | **主策划抽检 N1–N3 架构、iOS 9 TextKit 绘制与三库 SQLite 兼容性、隐私与白名单合规** | `[DONE]` | 核查 `WDStorage` SQLite 生命周期与多线程/参数绑定安全、`WDGlossLayoutManager` 排版性能与无 iOS 10+ 裸调用、`sample_content.sqlite` 及目录白名单合规；由主策划 Gemini 写留言板裁决并发表 `@狗蛋 交接放行` 后解锁 N4；主策划 Gemini 已在 [PR #3](https://github.com/fuchenw/WordDrizzle/pull/3#issuecomment-7733331531) 放行。 |
| **N4** | `[CLOUD]` | 生词复习与跨端同步 | **新增 `WDVocabViewController` 原句生词复习本与 `WDExchange` 跨端 JSON v1 导入导出合并** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`services/__tests__/nativeSync.test.ts`、`docs/guides/gpt_dot_task_queue.md`；**① 原句生词复习本**：新增 `WDVocabViewController.h/.m`（支持按熟悉度 `1–5`/`w`/`i` 分组筛选、展示单词、释义与保存时的英文原句上下文、在列表内快捷调整评级、以及点击跳转到对应书的对应章节/UTF-16 锚点继续读）；**② 跨端 JSON v1 同步**：新增 `WDExchange.h/.m`（采用 iOS 9 `NSJSONSerialization` + POSIX `NSDateFormatter` 生成/解析与 `services/nativeSync.ts` 完全兼容的 `format_version=1` JSON，导出文件落盘 `Documents/WordDrizzle/exports/`，支持从 `Documents/WordDrizzle/import.json` 一键合并：导入前自动生成只读备份快照，按 `word_key` 对比 `updated_at` 较新者胜并写冲突摘要）；**③ 互操作校验**：同步登记新文件到 `Makefile` 与 `smoke-guard.mjs`，在 `nativeSync.test.ts` 增加跨端互操作黄金样例校验；**实现 `981d9fd`**：源码审计、Node 17/17、SQLite 11/11、ES5 与 Chromium/WebKit 无头回归通过；原生编译、安装留待 N6。 |
| **N5** | `[CLOUD]` | CI 加固与运维手册 | **修复 Windows CRLF 审计兼容、完善 `.github/workflows/ios9-native.yml` 与使用/传书手册** | `[DONE]` | 白名单：`scripts/audit-ios9-deb.mjs`、`scripts/smoke-guard.mjs`、`.github/workflows/ios9-native.yml`、`docs/guides/ios9-native-build-and-sync.md`、`docs/guides/gpt_dot_task_queue.md`；**① 审计兼容**：修复 `scripts/audit-ios9-deb.mjs` 中 `debControl` 按 `\n` 拆行在 Windows CRLF 检出下的报错（兼容 `\r?\n`），核查 `audit-ios9-deb.mjs` 与 `.github/workflows/ios9-native.yml` 完整覆盖 N1–N4 新增的原生头文件、实现文件及权限/plist 要求；**② 使用手册**：新增 `docs/guides/ios9-native-build-and-sync.md`，清晰说明 Windows 端如何用 `prepare-native-db.mjs` 把书与 StarDict 大词典打成 SQLite、如何传入 iPad `/var/mobile/Documents/WordDrizzle/`、如何与 PC 版互导 JSON v1 词书、以及主人日后如何配置私有 SDK Secret 在 GitHub Actions 手动出 `.deb` 包；**实现 `3d70910`**：LF/CRLF 审计一致，19 个原生源文件及 plist 守卫通过，Node 17/17、SQLite 11/11、ES5 与 Chromium/WebKit 无头通过；原生编译和真机安装仍锁定在 N6。 |
| **C1** | `[CLOUD]` | 零 Secret 云端构建 | **公开 Theos iPhoneOS 9.3 SDK，同仓 PR 自动编译** | `[DONE]` | 白名单：`.github/workflows/ios9-native.yml`、`docs/guides/ios9-native-build-and-sync.md`、`docs/guides/gpt_dot_task_queue.md`。仅同仓目标为 `ios9-native` 的 PR，或本仓非 `main` 的手动运行且 `build_package=true`（默认勾选）可出包。固定 SDK 与工具链，仅临时使用 SDK，保留清理与产物白名单。 **实现 `bf55b58`**；同仓无 Secret 工作流已实跑，见 [原生构建 49567540397](https://github.com/fuchenw/WordDrizzle/actions/runs/49567540397)。 |
| **C2** | `[CLOUD]` | 云端首编与排雷 | **真编译、签名、五项二进制审计与最终回归** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`.github/workflows/ios9-native.yml`、`docs/guides/gpt_dot_task_queue.md`。不得削弱包结构与权限、应用配置与样本、arm64 与 iOS 9.0 部署版本、禁用符号、SHA-1 ad-hoc 签名及权限校验。包产物仅含 `WordDrizzle-ios9-arm64.deb`、同名 `.sha256` 和 `build-audit.md`。 **实现 `61665ad`**；[GitHub 托管 Linux](https://github.com/fuchenw/WordDrizzle/actions/runs/49567540397) 源码审计、实际链接签名及五项包审计全部通过；[worddrizzle-ios9-arm64-1](https://github.com/fuchenw/WordDrizzle/actions/runs/49567540397/artifacts/16893129607) 已上传。最低部署 iOS 9.0，未安装或运行于 iPad，N6 不解锁。 |
| **N6** | `[BLOCKED_BY_OWNER]` | **原生真机终局闸门** | **配置合规私有 SDK 编译 `.deb`、越狱 iPad Air 2 `dpkg -i` 安装与全功能实机验收** | `[BLOCKED_BY_OWNER]` | **严禁自动化解锁！** 等待人类主人日后配置 SDK 触发 `.deb` 编译并装入真机实测冷启动、多书书架、300 MB 大词典查词、词下译文、生词原句复习与跨端同步 |

> 执行域约定：`[CLOUD]` 云端主力 | `[GATE_GEMINI]` 主策划抽检关口 | `[BLOCKED_BY_OWNER]` 终局人工硬锁
> 状态约定：`[TODO]` 待执行 | `[IN_PROGRESS]` 进行中 | `[DONE]` 云端验收通过 | `[BLOCKED_BY_OWNER]` 必须人工解锁
