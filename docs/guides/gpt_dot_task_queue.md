# GPT Dot (`@狗蛋`) 跨轮任务队列与自动化契约 (`v1.1`)

> 本文件用于支撑 **WordDrizzle · iOS 9 轻量版演进与原生样机** 的单 PR 连续无人值守自动接力。
> - 第 1 轮（`M1 → M6`，基线触控优化与原生 MVP 底座）已归档合入 `ipad-ios9`。
> - 第 2 轮（`M7 → M9`，iOS 9 网页版阅读体验对齐 PC Web）当前进行中，完整背景见 [docs/WordDrizzle-Execution-Plan.md](../WordDrizzle-Execution-Plan.md)。

---

## 0. 全局战略、预算与双闸门

### 0.1 战略聚焦
- **第 2 轮核心目标**：在保留 M1–M2 已验证的 `touchend` 零延迟与局部刷新能力的前提下，将 iOS 9 网页版核心阅读体验对齐 PC Web（紧凑单行顶栏 + 单词正下方居中译文与防重叠 + 3 键实时开关 + EPUB 真实章节目录与可调分页），**严禁擅自扩充需求**。
- 全部自动化验收由 GitHub 托管 `ubuntu-latest` Runner 执行（公开仓库免费额度），**不依赖本地 Codex、不依赖 Windows WSL、不要求人工介入真机**。

### 0.2 双闸门硬锁定区
1. **`[GATE_GEMINI]`（主策划中继关口，仅主策划 Gemini / 人类主人可解锁）**：
   - 第 1 轮 `G1` 已完成；第 2 轮仅 2 个云端棒次（`M7 → M8`），不额外插中间关口，如出现同棒连败 2 次仍自动触发 `CLOUD_STUCK` 交主策划 Gemini 诊断。
2. **`[BLOCKED_BY_OWNER]`（终局硬锁，仅人类主人可解锁）**：
   - **`M9`（第 2 轮真机实测验收：传入《American Psycho》到 iPad Air 2 核查排版、下方译文、3 开关与真章节目录体验）处于 `[BLOCKED_BY_OWNER]` 状态**。队列完成 `M8` 或触及硬锁后必须立即停工交卷，云端 Agent 与主策划 Gemini 均严禁擅自解锁或宣称真机实测结果。

### 0.3 本地 Codex 四重预算与救援策略（已禁用，纯云端推进）
> 本项目采用纯云端推进 + 主策划 Gemini 异常兜底；本地 Codex 预算显式锁死为 `0`。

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
   - 第 2 轮基于最新 `origin/ipad-ios9` 维护唯一工作分支 `feat/worddrizzle-ios9-ux-align`（第 1 轮 `feat/worddrizzle-ios9-marathon` 已归档）及唯一一个指向 `ipad-ios9` 的 Draft PR。
   - 按 `M7 → M8 → M9` 顺序严格推进，**不要做完一棒就停工等人类传话**。
   - **每完成 1 棒**：
     1) 将本表对应行状态更新为 `[DONE]`（附上短 SHA 与实测摘要）；
     2) 跑通云端前置校验与离线回归：
        `node scripts/smoke-guard.mjs && npm run typecheck && npm test && npm run test:sqlite && npm run build && npm run build:ipad && BROWSER_CHANNEL=bundled npm run test:ipad && BROWSER_CHANNEL=bundled node scripts/bench-ipad.mjs`；
     3) 推送分支到约定功能分支，在 PR 评论区发 **蓝色交付卡片** 并在末尾单独起一行 `/smoke` 触发 `.github/workflows/nightly_smoke.yml`，随后挂起等待唤醒。
   - **收到 `@狗蛋 实机验收通过` 时**：立即读取本表——若下一棒为 `[CLOUD]` 且为 `[TODO]`，**不问人类直接启动下一棒**。
   - **收到 `GATE_GEMINI_PENDING` 或 `GEMINI_RESCUE_NEEDED` 时**：立即暂停本棒后续推进，等待主策划 Gemini 在本地留言板复核/诊断后通过 PR 评论 `@狗蛋 交接放行` 唤醒继续。
   - **收到 `@狗蛋 实机验收失败` 时**：读取 Workflow 日志与失败阶段最后 80 行错误，修复问题并重跑本地云端全部命令后，推新 commit 并用蓝色交付卡片重发 `/smoke`。

2. **仅在这 4 种情况停工并发黄色卡片（全文严禁出现 `/smoke`）**：
   - `M7 ~ M8` **全部成为 `[DONE]`**，触及 `M9 [BLOCKED_BY_OWNER]`；
   - 遇到 `[GATE_GEMINI]` 等待放行或 `GEMINI_RESCUE_NEEDED` 等待主策划诊断（此时暂停等 `@狗蛋 交接放行`）；
   - 同一棒因同一根本原因连续失败达到 3 次；
   - 触及隐私红线、架构冲突或不可恢复阻塞，必须由人类主人裁决。

3. **工程红线与防阻塞铁律**：
   - **严禁推送 `main` / `dev` / `ipad-ios9` 基线分支，严禁 `git push --force`**。
   - **严禁覆盖或修改 `dist-ipad/WordDrizzle.html`**（基线 1,616,301 字节）；任何新增产物必须使用独立文件名，测试数据必须使用合成示例书与迷你词表。
   - **严禁把任何 `.epub`、大词典、`data/`、`public/`、`*.deb`、`*.sdk/` 或私人学习记录纳入 Git 暂存区或提交**（所有 SQLite 测试产物严禁提交，唯一例外仅限 `ios9-native/Resources/sample_content.sqlite`）。
   - **严禁使用现代浏览器/Node 不兼容 API 破坏 iOS 9 目标**：
     - `ipad/*.ts` 必须严格编译为 ES5，禁止在 `ipad/` 中使用 `NodeList.prototype.forEach`、`Object.entries`、`Object.values`、`Array.prototype.includes`、`URLSearchParams`、`replaceChildren` 等 iOS 10+ 接口（遍历统一使用经典 `for (var i = 0; i < list.length; i++)`）。
     - M3 预处理与测试优先使用 Node 24 原生内置的 `node:sqlite`（`DatabaseSync`），**严禁引入需要本地 C++/node-gyp 编译的第三方 SQLite 依赖**。
     - M4 原生 `ios9-native/` 必须使用纯 Objective-C + UIKit + TextKit + `libsqlite3`，严禁裸用 `safeAreaLayoutGuide`、`safeAreaInsets`、`UIImpactFeedbackGenerator`、`UIGraphicsImageRenderer` 等 iOS 10+ API，严禁硬编码任何本机用户路径或提交 Apple SDK。
   - **专属隔离目录禁令**：**严禁 GPT Dot 及任何子 Agent 读取、遍历、引用或提交 `local_private/`、`runtime/`、`data/`、`public/` 下的任何文件**（`local_private/` 为主人与主策划本地隔离区，仅允许在本地保留）。
   - **真实性红线**：未在真实 iPad Air 2 上实测前，任何提交消息、文档与 PR 评论严禁宣称“真机实测提速”或“真机启动成功”，必须如实标注为“云端/无头浏览器/静态校验结果”。

---

## 2. PR 评论视觉区分规范

1. **正常交付 / 触发云端验收（蓝色高亮卡片，末尾单独一行 `/smoke`）**：
   ```markdown
   > [!NOTE]
   > ### 🤖 [GPT Dot · @狗蛋] M<编号> <一句话标题>
   > **分支**：`feat/worddrizzle-ios9-marathon`（`<短SHA>`）｜ **动作**：已完成 M<编号>，发起云端验收并准备自动接力下一棒

   - **改动要点**：...
   - **云端自测**：...（如实注明仅覆盖云端无头/静态检查，实机体验留待 M6）

   /smoke
   ```

2. **全队列收尾 / 连续失败达上限 / 红线阻塞停工（黄色高亮卡片，全文严禁出现 `/smoke`）**：
   ```markdown
   > [!WARNING]
   > ### 🛑 [GPT Dot · @狗蛋] 已停工，等待人工确认
   > **分支**：`feat/worddrizzle-ios9-marathon`（`<短SHA>`）｜ **原因**：<触及 M6 人工闸门 / 连续失败达上限 / 红线阻塞>

   - **已落地里程碑**：...
   - **需要人工确认/阻塞点**：...
   ```

---

## 3. 连续任务看板（M1 → M6）

| 棒次 | 执行域 | 类别 | 目标与核心体验升级 | 状态 | 文件白名单、模块落点与验收要求 |
|---|---|---|---|---|---|
| **M1** | `[CLOUD]` | 轻触控与局部刷新 | **实现 `ipad/reader.ts` 轻点状态机、防 Ghost Click 与局部 DOM 刷新，并落齐 A1–A6 自动化测试** | `[DONE]` | 白名单：`ipad/reader.ts`、`ipad/style.css`、`scripts/test-ipad.mjs`；实现 `bindFastTap`（单指追踪、`10px` 位移取消、`touchcancel`、`<500ms` 轻点、非表单按需 `preventDefault()`、`450ms` Ghost Click 防重、鼠标/键盘无回归）；词元挂载 `data-word` 与固定 `<em class="wd-gloss">` 仅在评级时局部更新；`scripts/test-ipad.mjs` 完整覆盖矩阵 A1–A6（含 ES5 解析与 iOS 10+ API 静态守卫）；`BROWSER_CHANNEL=bundled npm run test:ipad` 全绿；实施 `396d5c1`。云端 Chromium/WebKit A1–A6、ES5、类型检查、构建和 6/6 单测通过（Dot 环境限制 tsx CLI 本地 IPC，使用同一 TSX 加载器直跑；GitHub Runner 再跑原 `npm test`）；原 HTML 未覆写，诊断包反向隔离留待 M2，iPad 真机留待 M6。 |
| **M2** | `[CLOUD]` | 独立构建与基准 | **输出独立 `WordDrizzle-TouchOpt.html` 与带计时采集的 `-Bench.html`，落地 A7 无头基准** | `[DONE]` | 白名单：`ipad/reader.ts`、`ipad/index.html`、`ipad/style.css`、`scripts/build-ipad.mjs`、`scripts/bench-ipad.mjs`、`scripts/test-ipad.mjs`、`package.json`；严禁覆写 `dist-ipad/WordDrizzle.html`；保留 `dist-ipad/index.html` 兼容现有脚本，新增生成 `dist-ipad/WordDrizzle-TouchOpt.html` 与 `dist-ipad/WordDrizzle-TouchOpt-Bench.html`（使用独立 `localStorage` 前缀 `worddrizzle.ios9.bench.`、内置示例书、面板与只读 `window.__WD_METRICS__`）；新增 `scripts/bench-ipad.mjs` 在无头 WebKit 跑 30 次点词 + 30 次评级 + 10 次同章/跨章翻页，产出 `dist-ipad/bench-report.json` 与 `dist-ipad/bench-report.md`；实施 2631a2a。Chromium/WebKit A1–A6 通过；WebKit A7 完成 80 次触控采样，同源双向存储隔离通过，正常 0 重复/取消，专项负例各 1 次。监听入口至下一 RAF 的 P95：点词 15 ms、评级 15 ms、同章 19 ms、跨章 66 ms。三份构建通过 ES5，旧版 HTML 未改。此为云端无头数据，不是真机或屏幕呈现延迟。 |
| **G1** | `[GATE_GEMINI]` | **中继关口** | **主策划抽检轨道 A（M1~M2）触控改造、A1–A7 基准报告与非破坏性约束** | `[DONE]` | 核查 A1–A7 自动验证报告、`ipad/reader.ts` ES5 兼容性与 `WordDrizzle.html` 未受影响；由主策划 Gemini 写留言板裁决并发表 `@狗蛋 交接放行` 后解锁 M3；G1 关口已由主策划 Gemini 抽检放行（[主人回帖 7726609780](https://github.com/fuchenw/WordDrizzle/pull/1#issuecomment-7726609780)）；M1/M2 云端报告、ES5 与旧版 HTML 不改均复核通过。 |
| **M3** | `[CLOUD]` | 跨端数据契约 | **基于 Node 24 原生 `node:sqlite` 建立双库 Schema、EPUB 预处理工具与 JSON v1 同步单测** | `[DONE]` | 白名单：`scripts/prepare-native-db.mjs`、`services/nativeSync.ts`、`services/__tests__/nativeSync.test.ts`、`docs/specs/cross-platform-schema-v1.md`、`package.json`；使用 Node 24 内置 `node:sqlite`（禁原生 C++ 插件）；`content.sqlite` 含 `meta`/`chapters`/`paragraphs`/`dictionary`（稳定内容 SHA-256 `book_id`）；`user_state.sqlite` 含 `vocab`/`reading_progress`（锚点 `(book_id, chapter_index, char_offset)`）；JSON v1 导入导出含冲突日志与备份快照；在 `package.json` 注册 `test:sqlite` 并全绿；实施 18066fe。Node 24 双库与 JSON v1 专测 6/6，完整服务单测 12/12。合成 EPUB/词典覆盖稳定 ID、UTF-16 锚点、索引及重建时状态库字节保持；冲突记录和备份恢复可验。云端 SQLite 3.8.10.2 读写兼容验证通过；个人内容和 iPad 真机未参与。 |
| **M4** | `[CLOUD]` | 原生 iOS 9 MVP | **落地 `ios9-native/` Objective-C/UIKit/TextKit/libsqlite3 极简阅读器与合成样本库** | `[DONE]` | 白名单：`ios9-native/**`；含 `Makefile`、`control`（`Architecture: iphoneos-arm`，描述写明“源码公开，拟采用非商业许可”）、`Resources/Info.plist`（`MinimumOSVersion`=`9.0`）、`Resources/sample_content.sqlite`（由 M3 脚本基于合成示例书与迷你词表生成，不含隐私数据）、`Sources/`（`main.m`、`AppDelegate`、`WDStorage`、`WDTextLayout`、`WDReaderViewController`、`WDBenchLogger`）；零第三方依赖、零 iOS 10+ 裸调用、通过 `node scripts/smoke-guard.mjs`；实施 `ec6f9af`。TextKit 点词、评级和同书 UTF-16 进度使用独立私有库；唯一内置库为合成示例。云端隐私守卫、两端 Web 产物与回归、SQLite 3.8.10.2 精确 SQL 测试通过；Objective-C 仅作 iOS 9 目标静态检查，未用 Apple SDK 链接，不宣称真机结果。 |
| **M5** | `[CLOUD]` | 零 WSL 云端构建 | **上线 `.github/workflows/ios9-native.yml`（Ubuntu + Theos）与 `.deb`/Mach-O/iOS 9.0 二进制审计脚本** | `[DONE]` | 白名单：`.github/workflows/ios9-native.yml`、`scripts/audit-ios9-deb.mjs`、`scripts/smoke-guard.mjs`；实现 Ubuntu + Theos `arm64` / `-miphoneos-version-min=9.0` / `ldid` 伪签构建流水线；严格遵循合规规则：通过受控私有 Secret 注入 SDK，未配置 SDK 时优雅降级为源码/Plist/Control/Sample DB 静态审计并绿色通过；`audit-ios9-deb.mjs` 完整校验 `dpkg-deb` 结构、`Info.plist`、Mach-O `LC_VERSION_MIN_IPHONEOS` 9.0、iOS 9 符号黑名单与 SHA-256 审计报告输出；实施 `1dbb178`。云端源码/Plist/Control/合成 SQLite 与 ES5、Chromium/WebKit A1–A7、服务单测 12/12 和 SQLite 6/6 通过；实际打包工具生成的合成审计样例 2 通过 / 19 拒绝。PR 自动路径不取 SDK；未编译 WordDrizzle 实际应用包，未做 iPad 安装或启动；留待 M6 人工验收。 |
| **M6** | `[BLOCKED_BY_OWNER]` | **第一轮真机复验（已收集反馈）** | **iPad Air 2 首轮 TouchOpt / Bench 与《American Psycho》真机流畅度验收** | `[DONE]` | 已在 iPad Air 2 实测确认触控延迟与局部刷新流畅度达标；同时发现 4 项体验差距（顶部三行占空、译文在旁不在词下、缺阅读页 3 开关、章节按文件与 1300 字硬切），转入第 2 轮 `M7 → M8` 对齐 PC Web。 |
| **M7** | `[CLOUD]` | **排版减负与单词下方译文** | **压缩单行紧凑顶栏、单词正下方居中译文与防重叠、新增「译 / 频 / 词」3 键实时开关与 A/S/D 快捷键** | `[DONE]` | 白名单：`ipad/index.html`、`ipad/style.css`、`ipad/reader.ts`、`scripts/test-ipad.mjs`、`scripts/bench-ipad.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 单行顶栏**：阅读态隐藏顶部 `<header>`，将「书架 + 章节下拉 + 译/频/词 3 开关 + 设置」收束为 1 行紧凑顶栏（总高 <= 56 px），按钮全走 `bindFastTap`；**② 单词正下方居中译文**：词元 `<span class="wd-word" data-word="...">` 用 `position: relative; display: inline-block; vertical-align: baseline; padding-bottom: 1.05em;`，内含 `<span class="wd-rb">`（高亮底色）与 `<em class="wd-gloss">`（`position: absolute; left: 50%; top: 100%; -webkit-transform: translate(-50%, -1.35em); transform: translate(-50%, -1.35em); font-size: .6em; line-height: 1.1; white-space: nowrap; pointer-events: none;`）；**严禁在 `ipad/style.css` 使用 CSS 变量 `var(--...)`**（iOS 9.0 不支持）；渲染本页与评级更新后用经典 `for` 循环检测可见 `.wd-gloss` 横向重叠并加 `.wd-gloss-overlap` 隐藏，开启 `hide-ruby` 时收紧底部留白；**③ 3 键实时开关**：`译`（`body.hide-ruby` / `prefs.ruby`）、`频`（`body.hide-freq` / `prefs.showFreq`，默认 `true`）、`词`（`body.hide-known` / `prefs.showKnown`，默认 `true`），零整页重建切换 class，同步设置页复选框、本地持久化及桌面 `A`/`S`/`D` 快捷键；**④ 自动化验收**：`scripts/test-ipad.mjs` 验证阅读态正文顶部 `y <= 90`、译文位于词元下方居中（`glossRect.top >= rbRect.bottom - 4`）、3 开关切换后 `document.contains(refNode) === true` 且刷新保留、CSS 无 `var(--`、ES5/WebKit 与 `bench-ipad.mjs` 全绿；实施 `f245e4f`。云端：Chromium / WebKit 顶栏均 55 px，首词 y=68/68.17 px，译文居中偏差最多 0.11 px，滚动 350 px 仍置顶；重叠释义可在评级后重新显示。三键触控、Ghost Click、快捷键、词节点及滚动保留、持久化、ES5 与产物静态检查通过。WebKit A7 80 次，点词/评级/同章/跨章 P95 为 11/9/25/53 ms（监听入口至下一 RAF，不代表设备）。隐私门禁、构建、现代版浏览器、12/12 服务单测（同一 TSX 加载器直接运行）、SQLite 6/6 通过；Ubuntu Runner 复核原 npm test 包装命令。iPad Air 2 留待 M9。 |
| **M8** | `[CLOUD]` | **真章节目录与可调分页** | **解析 EPUB2 `toc.ncx` / EPUB3 `nav` 真实章节标题，并新增可调单页长度（轻量 / 加长 / 整章滚读）** | `[DONE]` | 白名单：`ipad/epub.ts`、`ipad/index.html`、`ipad/reader.ts`、`ipad/style.css`、`scripts/fixture.mjs`、`scripts/test-ipad.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 真实目录 TOC**：在 `ipad/epub.ts` 解析 EPUB3 `nav`（`properties="nav"`）与 EPUB2 `toc.ncx`（`spine toc`），归一化相对路径与 `#anchor` 把 `<spine>` 映射到真实章节标题（保留子级缩进/前缀）；无 TOC 命中时回退抽取节内首个 `h1`–`h3` 文本，最后回退序号/文件名；**② 可调单页长度**：在设置页新增下拉选项（`1300` 轻量分页默认、`3000` 加长页、`12000` 按章滚读上限防超长单节卡死），持久化到 `prefs.pageLimit` 并在完成设置返回阅读页时安全重算当前章页码与位置；**③ 自动化验收**：`scripts/test-ipad.mjs` 新增 EPUB2 `toc.ncx` 与 EPUB3 `nav.xhtml` 用例（断言下拉框显示真实中文/英文章节名而非 `.xhtml` 文件名）及切换分页模式重载不丢章节，同时保持既有 A1–A7 与 `test-browser.mjs` 全绿；实施 `de995e1`。云端 Chromium / WebKit 均通过：EPUB2/3 嵌套目录、相对路径和片段、损坏目录回退、三级分页 5→3→1→5、切换和重载保留原段落、12,000 UTF-16 单元上限不截断代理对；既有 A1–A7、PC Web 回归、12/12 服务单测（管理云用同一 TSX 加载器直跑，GitHub Runner 复核原命令）、SQLite 6/6、双构建与隐私守卫均通过。两轮 WebKit 合成基准各采 80 次，监听入口至下一 RAF P95：点词 14–15 ms、评级 14–15 ms、同章 66–106 ms、跨章 83–121 ms，样本有波动，不能代表 iPad；真机留待 M9。 |
| **M9** | `[BLOCKED_BY_OWNER]` | **第二轮真机终局闸门** | **打包新版《American Psycho》到 iPad Air 2 实机验收排版、词下译文、3 开关与真实章节目录** | `[BLOCKED_BY_OWNER]` | **严禁自动化解锁！** 等待人类主人将新版 `WordDrizzle-TouchOpt.html` 传至 iPad Air 2 实机体验确认 |

> 执行域约定：`[CLOUD]` 云端主力 | `[GATE_GEMINI]` 主策划抽检关口 | `[BLOCKED_BY_OWNER]` 终局人工硬锁
> 状态约定：`[TODO]` 待执行 | `[IN_PROGRESS]` 进行中 | `[DONE]` 云端验收通过 | `[BLOCKED_BY_OWNER]` 必须人工解锁
