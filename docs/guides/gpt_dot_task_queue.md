# GPT Dot (`@狗蛋`) 跨轮任务队列与自动化契约 · 原生 iOS 9 App 专线 (`v2.0`)

> 本文件仅用于 **`ios9-native` 分支（iOS 9.0 原生 Objective-C / UIKit / TextKit / SQLite App）** 的单 PR 连续无人值守自动接力。
> - **第一阶段（`N1–N5`、`C1–C2` 与 PR #5 外部书库/词典修复）已全部落地合入 `3e57fe4` 并经主人真机验证可用**；
> - **本轮开启第二阶段（v0.2：`U1 → U8` 全自动直通，终局实机闸门 `U_N6`）**，聚焦两大主线：**① 对齐 PC Web 核心学词体验**、**② 针对 iPad Air 2 的全方位阅读与交互升级**。
> - 背景与数据契约见 [docs/WordDrizzle-Execution-Plan.md](../WordDrizzle-Execution-Plan.md) 与 [docs/specs/cross-platform-schema-v1.md](../specs/cross-platform-schema-v1.md)。

---

## 0. 全局战略、预算与双闸门

### 0.1 战略聚焦（v0.2 双主题）
- **主题一 · 对齐 PC Web 核心学词体验**：
  1. **词频门槛过滤（`userLevel`）**：支持 `全部 / 2k+ / 5k+ / 9k+ / 15k+` 门槛设置，低于门槛的常见高频词隐藏行间译文与蓝色词频底色；
  2. **双调色板与译文字号**：提供词频调色板（经典蓝/翠绿/日落）与生词 `1–5` 调色板（清新绿/研读蓝/经典彩），支持译文字号调节；
  3. **短语选区查词与高亮**：支持扩选/组成 2–5 词短语并查义、评级与正文中高亮；
  4. **`wordbook.yaml` 与 CSV 互通**：支持导入 PC Web 版导出的 `wordbook.yaml` 及导出学习生词 CSV。
- **主题二 · iPad 全方位阅读升级**：
  1. **阅读入口止血**：初次打开自动跳过空字数封面章、增加上下章切换与章末「下一章」、纯中文/非拉丁分词跳过英文词库查询、书架优先展示外部书；
  2. **翻页模式与沉浸全屏**：新增「点击翻页（一屏一页、保留 1 行重叠）」与「连续滚动」双模式，支持左右边缘轻点翻页、轻点空白切换沉浸隐藏顶栏与章节百分比进度条；
  3. **查词浮层与生词本自测**：查词卡展示词频标签/词形原形/高亮原句；生词本支持实时搜索、评级数量统计与「原句遮罩自测」复习模式。
- 全部云端校验由 GitHub 托管 `ubuntu-latest` Runner 执行，**不依赖本地 Codex、不依赖 Windows WSL、不要求人工碰真机**。

### 0.2 闸门与直通策略
1. **过夜直通模式（本轮不设中途停工关口）**：
   - 原 `G_U1` 抽检合并至终局 **`U_N6`** 晨间一并验收，**`U1 → U8` 全程连续自动推进**；仅在同棒连续失败 2 次触发 `GEMINI_RESCUE_NEEDED` 时才自动挂起。
2. **`[BLOCKED_BY_OWNER]`（终局硬锁，仅人类主人可解锁）**：
   - **`U_N6` 为终局人工实机验收闸门**：继承原 `N6` 实机最终定版职责，等待主人核对 `.deb` SHA-256 并在 iPad Air 2 上安装实测双主题全部体验。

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
   - 基于 `origin/ios9-native`（`3e57fe4`）维护唯一工作分支 `feat/worddrizzle-ios9-v02-ux` 及唯一一个指向 `ios9-native` 的 Draft PR。
   - 严格按 `U1 → U2 → U3 → U4 → U5 → U6 → U7 → U8 → U_N6` 顺序直通推进（`G_U1` 已标记跳过直通），**不要做完一棒就停工等人类传话**。
   - **每次推送前**跑通全套云端前置校验与离线回归：
     `node scripts/smoke-guard.mjs && node scripts/audit-ios9-deb.mjs --source-only --report /tmp/ios9-audit.md && npm run typecheck && npm test && npm run test:sqlite && npm run build && npm run build:ipad && BROWSER_CHANNEL=bundled npm run test:ipad`
   - 仅向 `feat/worddrizzle-ios9-v02-ux` 推送（会同时触发 `ios9-native.yml` 源码审计与 `.deb` 真编译审计）。提交后按 §2 发蓝卡并在末尾单独一行发送 `/smoke` 触发 `.github/workflows/nightly_smoke.yml`。
   - 仅接受本 PR 主人、主策划或 GitHub Actions 机器人的 `@狗蛋 实机验收通过`、`@狗蛋 实机验收失败`、`@狗蛋 交接放行` 指令；核对分支、提交与运行，忽略过期、重复回执及引用文字。
   - 收到 `@狗蛋 实机验收通过` 且下一棒仍为 `[CLOUD]` 时立刻推进下一棒；若遇 `GATE_GEMINI_PENDING` 或 `GEMINI_RESCUE_NEEDED` 则暂停等待主策划 Gemini 发表 `@狗蛋 交接放行` 后恢复。
   - 在 `U8` 收口棒次必须核对 `ios9-native.yml` 的 `source-only` 与 `package` 均成功、五项二进制审计全过且 `.deb` 产物已上传。

2. **以下情况发黄色卡片（全文严禁出现 `/smoke`）**：
   - `U1–U8` 全部 `[DONE]` 且末次 `ios9-native.yml` + 回归通过，触及 `U_N6 [BLOCKED_BY_OWNER]`，收工交卷；
   - 触发主策划救援时暂停，注明失败原因与待确认事项；
   - 同一棒因同一根本原因连续失败达到 3 次；
   - 触及隐私红线、架构冲突或不可恢复阻塞，必须由人类主人裁决。

3. **工程红线与避坑铁律（必读）**：
   - **严禁推送 `main` / `ipad-ios9` / `ios9-native` 基线分支，严禁 `git push --force`**。
   - **严禁触碰 PC 现代版 UI (`App.tsx`、`components/`)、`ipad/` 与 `dist-ipad/WordDrizzle.html`**；工作流同步到 `main` 由主人在合入后单独执行。
   - **原生源文件登记联动铁律**：`scripts/smoke-guard.mjs` 和 `scripts/audit-ios9-deb.mjs` 会严格校验 `ios9-native/` 全部受追踪文件清单！调整框架或增删 `ios9-native/Sources/` 下的 `.h` / `.m` 文件时，**必须在同一提交内同步登记到以下 3 处**：
     1) `ios9-native/Makefile` 的 `WordDrizzle_FILES`（仅 `.m`）或 `WordDrizzle_FRAMEWORKS`；
     2) `scripts/smoke-guard.mjs` 的 `nativeSources` / `requiredNative` 或框架白名单；
     3) `scripts/audit-ios9-deb.mjs` 的 `nativeModules` 审计清单。
   - **`sample_content.sqlite` 哈希铁律**：`scripts/smoke-guard.mjs` 校验 `ios9-native/Resources/sample_content.sqlite` 的精确 `sampleSha256`。如无必要不要改动该样本库。
   - **三库与 v1 协议向下兼容铁律**：`user_state.sqlite` 表结构与 JSON v1 契约必须保持完全向下兼容，不得破坏已有生词、原句上下文与 UTF-16 阅读进度锚点（`WDWordKey` 天然支持含空格的规范化短语，不要破坏这一约定）。
   - **iOS 9.0 原生兼容与零外部依赖铁律**：仅使用系统内置 `Foundation`、`UIKit`、`CoreGraphics`、`libsqlite3`（ARC `-fobjc-arc`）；严禁引入第三方框架或 Swift；严禁裸用 `safeAreaLayoutGuide`、`safeAreaInsets`、`UIImpactFeedbackGenerator`、`UIGraphicsImageRenderer`、`UIWindowScene`、`UIScene`、`systemBackgroundColor`、`labelColor`、`NSISO8601DateFormatter` 等 iOS 10+ API（使用时间/样式需写 iOS 9 兼容实现，布局使用 `topLayoutGuide`/`bottomLayoutGuide`）。
   - **Node 24 零编译依赖铁律**：`scripts/prepare-native-db.mjs` 等预处理脚本继续使用 Node 24 原生内置 `node:sqlite`（`DatabaseSync`）。
   - **专属隔离目录与隐私铁律**：**严禁 GPT Dot 及任何子 Agent 读取、遍历、引用或提交 `local_private/`、`runtime/`、`data/`、`public/` 下的任何文件**；禁止提交任何 `.epub`、`*.dict`、`*.idx`、`*.deb`、`*.sdk/` 或除 `ios9-native/Resources/sample_content.sqlite` 外的任何 `.sqlite*`。
   - **真实性红线**：未在真机安装运行前，严禁宣称“真机安装成功”或“真机实测通过”，必须分别报告源码审计、Node 测试、云端编译/包审计与真机结果。

---

## 2. PR 评论视觉区分规范

1. **正常交付 / 触发云端验收（蓝色高亮卡片，末尾单独一行 `/smoke`）**：
   ```markdown
   > [!NOTE]
   > ### 🤖 [GPT Dot · @狗蛋] U<编号> <一句话标题>
   > **分支**：`feat/worddrizzle-ios9-v02-ux`（`<短SHA>`）｜ **动作**：提交 U<编号>，发起云端验收

   - **改动要点**：...
   - **云端自测**：...（注明源码审计、Node/Playwright 回归、以及 `ios9-native.yml` 编译与五项包审计状态；真机实测留待 U_N6）

   /smoke
   ```

2. **全队列收尾 / 救援暂停 / 连续失败达上限 / 红线阻塞停工（黄色高亮卡片，全文严禁出现 `/smoke`）**：
   ```markdown
   > [!WARNING]
   > ### 🛑 [GPT Dot · @狗蛋] 已停工，等待人工确认
   > **分支**：`feat/worddrizzle-ios9-v02-ux`（`<短SHA>`）｜ **原因**：<触及 U_N6 人工闸门 / 连续失败达上限 / 红线阻塞>

   - **已落地里程碑**：改动文件、通过的 Actions Run 链接、产物名称与审计结果（仅列已核实项）。
   - **需要人工确认/阻塞点**：交卷后由主人下载最新 `.deb` 核对 SHA-256 并装入 iPad Air 2 实测验收。
   ```

---

## 3. 第一阶段已归档基线（`N1–C2` + PR #5，`[DONE]`）

- **`N1` (`9e45c30`)**：扩展 `prepare-native-db.mjs` 支持 StarDict `.idx`/`.dict` 转 `dictionary.sqlite`、EPUB2/3 真 TOC 与三库目录契约 → `[DONE]`
- **`N2` (`6751320`)**：`WDStorage` 三库挂载与 `WDBookshelfViewController` 多书书架 → `[DONE]`
- **`N3` (`ead922b`)**：`WDGlossLayoutManager` 词下居中译文、防重叠与 `译/频/词` 三开关 → `[DONE]`
- **`G_N1`**：主策划 Gemini 抽检放行 → `[DONE]`
- **`N4` (`981d9fd`)**：`WDVocabViewController` 生词本与 `WDExchange` JSON v1 备份合并导入导出 → `[DONE]`
- **`N5` (`3d70910`)**：CI 审计加固与运维手册 → `[DONE]`
- **`C1` / `C2` (`bf55b58` / `61665ad`)**：零 Secret 公开 SDK 云端真编译与五项二进制审计 → `[DONE]`
- **PR #5 (`0309047` / `a040952` / `3e57fe4`)**：POSIX `realpath` 兼容 `/var` 与 `/private/var` 外部书架路径 + StarDict 短释义提取与内嵌 COCA/BNC 词频提取，真机实测通过 → `[DONE]`（原终局 `N6` 演进为第二阶段 `U_N6`）

---

## 4. 第二阶段连续任务看板（v0.2：`U1 → U8` → `U_N6`）

| 棒次 | 执行域 | 类别 | 目标与核心体验升级 | 状态 | 文件白名单、模块落点与验收要求 |
|---|---|---|---|---|---|
| **U1** | `[CLOUD]` | iPad 体验 | **阅读入口止血：自动跳过空封面章、快捷上下章切换与中文/非拉丁分词性能止血** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 跳过空封面**：首次打开无进度的书籍时，若第 0 章 `char_count == 0`（如纯图片封面），自动定位到首个 `char_count > 0` 的章节（若全书无正文再提示）；**② 快捷切章**：阅读器增加「上一章 / 下一章」快捷按钮及章节进度指示（`第 X/Y 章`），并在正文末尾提供「进入下一章」可点按钮（不污染 `WDTextLayout` 章节正文偏移，可通过 `tableFooter`/底部容器或独立控件实现）；**③ 非拉丁词跳过查库**：`decorateViewport` 与 `didTapReader` 若检测到分词不含 ASCII 英文字母（如纯中文词），直接跳过 `dictionary.sqlite` 英文词库查询（仍保留手动点击查无收录时提示）；**④ 书架排序优化**：存在外部书籍时，将内置示例书排到列表末尾并加轻提示。 **记录：** `4f57b37`；源码审计、Node 19/19、SQLite 13/13、双构建及 Chromium/WebKit 通过；真机留待 U_N6。 |
| **U2** | `[CLOUD]` | 对齐 Web | **对齐 Web 词频过滤门槛（`userLevel`）与行间译文字号设置** | `[DONE]` | 白名单：`ios9-native/**`、`docs/guides/gpt_dot_task_queue.md`；**① 词频门槛**：对齐 Web 版 `WordLevel`，在 `Aa` 设置（或独立阅读设置面板）新增「词频门槛」选择：`全部显示` / `2k+ (隐藏极高频)` / `5k+ (中等门槛)` / `9k+ (进阶门槛)` / `15k+ (仅罕见词)`，持久化至 `NSUserDefaults`；在 `decorateWord:range:` 中，对未标 `1–5` 且 `freq_rank > 0 && freq_rank <= 门槛` 的高频基础词自动隐藏行间译文与蓝色词频底色（点词仍可正常查详义）；**② 译文字号**：新增「译文字号」档位（`小 / 中 / 大`，动态调整 `glossFont` 与对应行距 `clearance`），切换门槛或字号后仅刷新当前视口并严密保持 `firstVisibleUTF16Index` 锚点不跳动。 **记录：** `3266f70`；源码审计、iOS 9.0 arm64 编译、Node 19/19、SQLite 13/13、双构建和 Chromium/WebKit 通过；真机留待 U_N6。 |
| **U3** | `[CLOUD]` | 对齐 Web | **对齐 Web 双配色方案（词频/生词调色板）与查词浮层全面升级** | `[DONE]` | 白名单：`ios9-native/**`、`docs/guides/gpt_dot_task_queue.md`；**① 双调色板**：对齐 Web 版 `constants.ts` 预设方案：词频配色支持 `经典蓝` / `翠绿 (Web Green)` / `日落 (Web Sunset)`；生词 `1–5` 配色支持 `经典彩` / `清新绿 (Web Fresh Green)` / `研读蓝 (Web Research Blue)`，均适配纸色/纯白/夜间主题透明度并持久化；**② 查词浮层升级**：在 `lookupCard` 头部显示词频等级标签（如 `COCA #819` 或 `2k–5k`）与词形还原提示（如 `walked → walk`）；正文释义上方展示带高亮当前词的英文原句摘要；底部 `1–5/w/i` 评级按钮高亮当前已选中评级（明确区分已选状态），按钮高度 `>= 44pt` 适配 iPad 触控；支持按 `w`/`i` 立即隐藏底色与行间译文。 **记录：** `afb6288`；源码审计、arm64 交叉编译、Node 19/19、SQLite 13/13、双构建、Chromium/WebKit 和配色/UTF-16 模型通过；真机留待 U_N6。 |
| **U4** | `[CLOUD]` | iPad 体验 | **iPad 双模式阅读（点击翻页 / 连续滚动）、边缘轻点翻页与沉浸全屏** | `[DONE]` | 白名单：`ios9-native/**`、`docs/guides/gpt_dot_task_queue.md`；**① 双模式切换**：在 `Aa` 阅读设置新增阅读方式切换「连续滚动」与「点击翻页」，持久化至 `NSUserDefaults`；**② 翻页算法**：点击翻页模式下按可视高度与行片段对齐计算上一页/下一页滚动位置（每页保留约 1 行上下文重叠防断行），翻页后自动触发 `decorateViewport` 与保存 UTF-16 进度；**③ 边缘热区与沉浸模式**：支持屏幕左缘 15% 轻点上一页、右缘 15% 轻点下一页（优先级不抢占直接点在有效单词上的查词，或点击左右非单词边距/翻页区触发）、轻点空白区域切换沉浸模式（显隐导航栏与状态栏），并在阅读器底部新增常驻极简进度条（显示章节名、当前页/百分比或总章数，夜间自适应）；**④ 横竖屏兼容**：确保 `viewWillTransitionToSize:` 与 `viewDidLayoutSubviews` 准确恢复翻页/滚动模式下的 UTF-16 锚点。 **记录：** `5cbcedd`；源码审计、arm64 iOS 9.0 交叉编译、Node 19/19、SQLite 13/13、双构建和 Chromium/WebKit 通过；翻页锚点、触控与几何模型通过，真机留待 U_N6。 |
| **G_U1** | `[GATE_GEMINI]` | **中继关口** | **主策划抽检 U1–U4 架构、翻页与 TextKit 性能、内存释放及 iOS 9.0 合规** | `[DONE]` | 已切换为过夜直通模式，本关口顺延至终局 `U_N6` 一并晨间验收，不阻塞 `U4 → U5` 自动接力。 |
| **U5** | `[CLOUD]` | 对齐 Web | **短语选词查义与多词高亮标注（对齐 Web 短语能力）** | `[DONE]` | 白名单：`ios9-native/**`、`services/__tests__/nativeSync.test.ts`、`docs/guides/gpt_dot_task_queue.md`；**① 短语组装交互**：保持单点单词零延迟查词不变，在查词卡片内增加「+ 前词 / + 后词」快捷扩选按钮（或支持长按触发相邻词组合成 2–5 词短语，避开 iOS 9 `UIWebView`/系统选择菜单冲突），实时显示拼接后短语在词典的精确匹配或原句语义；**② 复用 v1 持久化**：将短语以空格规范化键存入 `user_state.sqlite` `vocab` 表（完全兼容 `WDWordKey` 与 `nativeSync.ts` v1 契约，不改动表结构）；**③ 可见区短语高亮**：在 `WDReaderViewController` 缓存多词短语集合并在 `decorateViewport` 中对已标 `1–5` 的短语匹配渲染生词底色高亮；在 `nativeSync.test.ts` 补齐含空格短语往返校验（若有需要）。 **记录：** `ff44d03`；源码审计、arm64 交叉编译、Node 20/20、SQLite 14/14、双构建和 Chromium/WebKit 通过；验证短语 v1 轮转、查询索引及 UTF-16 原句锚点，真机留待 U_N6。 |
| **U6** | `[CLOUD]` | iPad 体验 | **生词本复习升级：实时搜索、评级统计栏与原句抽认卡自测** | `[DONE]` | 白名单：`ios9-native/**`、`docs/guides/gpt_dot_task_queue.md`；**① 搜索与统计**：升级 `WDVocabViewController`，顶部增加搜索栏（过滤单词与原句上下文）和各评级（`1–5 / w / i`）数量统计概览条，保留按评级筛选与跳回原书 UTF-16 锚点；**② 自测复习模式**：新增「自测模式」开关，开启后列表行默认仅展示单词、所属书名与英文原句（可切换隐藏中文释义），点击条目展开完整词典释义与上下文，支持直接在展开区点击 `1–5 / w / i` 一键改评并立即刷新统计计数。 **记录：** `b41fd73`；源码审计、iOS 9 arm64 编译、Node 20/20、SQLite 14/14、双构建和 Chromium/WebKit 通过；复核显隐与改评保留原句、UTF-16 锚点，iPad 留待 U_N6。 |
| **U7** | `[CLOUD]` | 对齐 Web | **PC `wordbook.yaml` 互通导入与单书/全库 CSV 导出** | `[DONE]` | 白名单：`ios9-native/**`、`services/__tests__/nativeSync.test.ts`、`docs/guides/gpt_dot_task_queue.md`；**① `wordbook.yaml` 导入**：扩展 `WDExchange` 支持从 `Documents/WordDrizzle/wordbook.yaml` 读取并解析 Web 版导出的 YAML 词书（兼容 `#` 注释、`words:` 缩进块与 `1–5/w/i` 状态），导入前强制写入只读 `exports/backup-*.json` 快照，再通过现有事务机制合并入 `user_state.sqlite`；书架「导入同步」弹窗同步提示已检测到的待导入文件（`import.json` / `wordbook.yaml`）；**② CSV 导出**：支持在书架导出或生词本右上角一键导出 `Documents/WordDrizzle/exports/vocab-*.csv`（UTF-8 带 BOM，含 `word_key,rating,context_sentence,book_id,updated_at` 规范转义，兼容 Excel）；**③ 单测**：在 `nativeSync.test.ts` 补充 Web YAML 与原生状态互通边界用例。 **记录：** `1a9c1a4`；云端源码审计、iOS 9 arm64 编译、Node 22/22、SQLite 16/16、双构建、Chromium/WebKit 通过；覆盖真实 Web YAML 互通与 v1 锚点保护，iPad 留待 U_N6。 **记录：** `ba27572`；保留原词书语义，移除优化后残留的 `_memchr` 依赖；在同款 iOS 9.3 SDK 复现失败并验证 arm64 整体链接通过；重跑全部离线回归。 |
| **U8** | `[CLOUD]` | 工程收口 | **三处清单登记审计、全量回归与云端出包五项审计收口** | `[DONE]` | 白名单：`ios9-native/**`、`scripts/smoke-guard.mjs`、`scripts/audit-ios9-deb.mjs`、`docs/guides/gpt_dot_task_queue.md`；**① 登记核对**：核查 `U1–U7` 所有新增/删除的 `.h`/`.m` 文件均已同步登记至 `ios9-native/Makefile`、`scripts/smoke-guard.mjs`（`nativeSources`）与 `scripts/audit-ios9-deb.mjs`（`nativeModules`）；**② 质量与无障碍收口**：检查新增控件均具备清晰中文 `accessibilityLabel`/`accessibilityIdentifier`、无循环引用、无 iOS 10+ API 裸调用、`Info.plist` 与 `control` 一致、`sample_content.sqlite` 哈希未变；**③ 全量验证**：确保全套本地/云端测试全绿，且 `ios9-native.yml` 的 `source-only` 与 `package` 真编译、签名与五项二进制审计全部通过并产出最新 `WordDrizzle-ios9-arm64.deb`。 **记录：** `bb7dad8`；核对三处源码清单、版本、样书 SHA-256；arm64 全量严格编译＋整包前链接、Node 22/22、SQLite 16/16、双构建与 Chromium/WebKit 通过。托管包审计与真机分别验证，U_N6 保持锁定。 |
| **U_N6** | `[BLOCKED_BY_OWNER]` | **原生真机终局闸门** | **下载最新 `.deb` 核对 SHA-256、iPad Air 2 安装与双主题全功能实机验收** | `[BLOCKED_BY_OWNER]` | **严禁自动化解锁！** 等待人类主人下载最新 `.deb`、核对 SHA-256 并装入越狱 iPad Air 2 实测：空封面跳过、快捷切章、词频门槛、双配色、点击翻页与沉浸全屏、短语选词、生词本自测以及 YAML/CSV 同步。 |

> 执行域约定：`[CLOUD]` 云端主力 | `[GATE_GEMINI]` 主策划抽检关口 | `[BLOCKED_BY_OWNER]` 终局人工硬锁
> 状态约定：`[TODO]` 待执行 | `[IN_PROGRESS]` 进行中 | `[DONE]` 云端验收通过 | `[BLOCKED_BY_OWNER]` 必须人工解锁
