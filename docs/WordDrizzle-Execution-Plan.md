# WordDrizzle 演进方案、零 WSL 构建与无人值守实施文档

2026-12-15 · 基线文档：`WordDrizzle.md` · 公开仓库：[fuchenw/WordDrizzle](https://github.com/fuchenw/WordDrizzle)

## 1. 文档定位与约束边界

本文承接《WordDrizzle 项目现状、iPad 实测与原生开发方案》的实测结论，将后续演进细化为**可脱离人工真机测试、可分阶段自动执行与验收的工程方案**。

### 1.1 硬性前提

1. **Windows 零 WSL 增量**：不在开发机安装 WSL / WSL2、Hyper-V 虚拟机或废弃的 Cygwin 工具链，不产生 GB 级 `.vhdx` 虚拟磁盘占用，也不要求重启系统。
2. **用户暂不参与人工测试**：阶段一的轻量版优化、回归测试、性能模拟，以及阶段二的数据格式、预处理管线与原生包编译校验，全部通过本地 Node 脚本和云端 CI 无人值守完成。
3. **非破坏性与隐私红线**：
   - 保留现有 `dist-ipad/WordDrizzle.html`（1,616,301 字节）及所有用户本地学习记录，不覆盖原文件。
   - 不将包含私人数据历史的旧分支、旧标签、个人书库、大词典或 Apple SDK 推送至公开仓库。
   - 严禁在未经实机验证前宣称真机端到端提速或实机启动成功。

### 1.2 无人值守范围与人工门禁划分

| 事项 | 无人值守可完成（自动化） | 留待日后人工实机确认（延后） |
| --- | --- | --- |
| **轻量版触控与重绘优化** | 代码改造、ES5 与 iOS 9 API 静态检查、模拟 Touch/Ghost Click/手势取消/局部 DOM 刷新自动化测试、新文件名打包 | 真机 iFile / 旧版 Safari 上的点词、评级、翻页体感及 10 次对照采样 |
| **跨端数据与预处理** | 统一书签/词书 Schema、EPUB → SQLite 预处理脚本、数据迁移与冲突合并单元测试 | 用个人真实词书与长篇原版书做跨端导入实测 |
| **原生 iOS 9 样机** | Objective-C/UIKit/TextKit 源码编写、GitHub Actions（Ubuntu + Theos）云端编译 `.deb`、Mach-O 架构与最低系统版本（9.0）静态校验 | 传输 `.deb` 到越狱 iPad、`dpkg -i` 安装、冷启动/切后台/重启恢复、卸载与慢动作对比 |

---

## 2. 技术研判与双轨演进策略

### 2.1 轻量版延迟的底层补充结论

已有实测表明，在 iPad Air 2 的 iFile 查看器中：
- 普通 `click` 从抬手到下一动画回调中位数为 **390.4 ms**（其中抬手至处理开始占 **371.9 ms**）；
- `touchend` 直接响应仅需 **21.4 ms**（相差 **369.0 ms**）；
- 静置帧率 **59.9 次/秒**，自动查词与弹窗布局中位数仅 **1.4 ms**。

需要补充一个 iOS 9 兼容性事实：**WebKit 直到 iOS 9.3 才在 Safari 和 `WKWebView` 中引入 `touch-action: manipulation` 与 viewport 消除双击延迟的机制；iOS 9.0–9.2 以及老旧的 `UIWebView`（传统越狱环境下的 iFile 内置查看器通常属于此类）不会响应这些 CSS 开关。**

因此，在轻量版中**基于 `touchend` 实现自研轻量级轻点状态机**，是绕过容器差异、兼容 iOS 9.0 最确定的做法。

### 2.2 为什么依然并行准备原生样机

若轻量版修完点击等待和评级整页重建，常规阅读的流畅度大概率已经达标。此时，原生 App 的核心价值不再是“解决单次点击延迟”，而是解决轻量版 HTML 的结构性上限：

1. **大词典挂载**：突破单文件 HTML 体积与内存限制，用本地 SQLite 索引支持大型词典；
2. **可靠持久化**：摆脱 `localStorage`（约 5 MB 上限、易受容器清理或路径变动影响）的丢数据风险；
3. **独立应用形态**：桌面图标独立启动、离线书架管理与系统级手势控制。

### 2.3 双轨推进顺序（全程无需人工碰真机）

- **轨道 A（优先落地，纯 Windows Node 环境）**：在 `ipad-ios9` 基线（`6515cb4`）上完成触控改造、局部 DOM 更新、ES5/iOS 9 兼容性校验、无头浏览器自动化测试，并输出独立的待测 HTML 产物。
- **轨道 B（并行筹备，零 WSL 云端 CI）**：在 Windows 上建立 EPUB/词典 → SQLite 预处理协议，并搭建 `ios9-native/` 极简原生样机与 GitHub Actions（Ubuntu + Theos）自动构建校验流水线。

---

## 3. 轨道 A：轻量版（`ipad-ios9`）无人值守改造方案

### 3.1 触控状态机与防双触发设计（`ipad/reader.ts`）

将正文点词、评级按钮、翻页控制从单纯依赖 `onclick` 改造为统一的轻点绑定工具（例如 `bindFastTap(el, handler)`）：

1. **有效轻点判定状态机**
   - `touchstart`：仅当 `touches.length === 1` 时进入 `tracking` 状态，记录起点 `(startX, startY)`、目标节点与 `startTime`。若出现多指（`touches.length > 1`），立即取消本次追踪。
   - `touchmove`：计算偏移量 `Math.abs(dx)` 与 `Math.abs(dy)`。若任一方向超过 **`10 px`**（滚动或拖动意图），立即标记为取消态并退出，不阻止系统默认滚动。
   - `touchcancel`：立即清空追踪状态，不触发动作。
   - `touchend`：若仍处于有效 `tracking` 状态且按压时长在合理轻点范围（例如 `< 500 ms`，避开长按选词意图），立即同步执行 `handler(event)`。
2. **抑制 Ghost Click（合成点击穿透与双触发）**
   - 在 `UIWebView` 中，`touchend` 执行后系统仍可能在约 350 ms 后派发一次延迟 `click`。
   - 处理策略：
     - 仅在非原生表单控件（排除 `input`、`textarea`、`select`、`label`）且确认消费了轻点时，按需调用 `event.preventDefault()`；
     - 维护一个全局或容器级的 `lastTouchHandledAt` 时间戳（防重窗口 **`450 ms`**），在该窗口内到达的合成 `click` 事件直接忽略；
     - **保留桌面端兼容**：当用户使用鼠标点击（无前置 `touchstart`/`touchend`）或键盘快捷键时，直接走正常 `click` 与键盘路径。

### 3.2 局部 DOM 更新（消除评级后的整页重绘）

当前 `ipad/reader.ts` 在评级后会重建整页 DOM。改造方案如下：

1. **稳定词元标记**：渲染当前页段落时，为每个可点单词节点挂载标准化键属性，例如 `data-word="<normalized_key>"`；行间释义作为固定位置的子节点或相邻结构（如 `<span class="wd-gloss">`），保持 DOM 骨架稳定。
2. **评级局部增量刷新**：
   - 用户更改某个词的熟悉度/评级后，不再重建页面容器的 `innerHTML`；
   - 仅查询当前页容器内匹配该词的节点（避免使用 iOS 9 不支持的 `NodeList.prototype.forEach`，统一用经典 `for (var i = 0; i < nodes.length; i++)` 遍历）；
   - 仅更新这些节点的熟悉度样式类（`className`）以及对应的行间释义显示状态/文本；
   - 未受影响的段落、单词节点与当前滚动位置保持原样不动。
3. **全页重建边界**：仅在切章、翻页、改字号/行距或切换行间释义总开关时执行整页重排。

### 3.3 非破坏性构建产物与诊断埋点（`scripts/build-ipad.mjs`）

不修改、不覆盖已校验的 `dist-ipad/WordDrizzle.html`。新增独立输出目标：

| 产物文件（位于 `dist-ipad/`，已加入 `.gitignore`） | 用途 | 读写隔离规则 |
| --- | --- | --- |
| `WordDrizzle.html`（原件保持不动） | 已传到 iPad 的日常阅读基线 | 禁止脚本覆盖 |
| `WordDrizzle-TouchOpt.html` | 触控与局部刷新改进版 | 与日常版格式兼容，默认独立命名传输 |
| `WordDrizzle-TouchOpt-Bench.html` | 改进版独立诊断包（内置示例书与计时面板） | 独立 `localStorage` 前缀，不读写日常学习记录 |

诊断包内置无侵入计时采集（为日后人工验证做准备，同时也供自动化脚本读取）：
- 记录单次点词、评级、同章翻页、跨章翻页的 4 个时间戳：`touchend` / `handlerStart` / `handlerEnd` / `nextRAF`；
- 记录重复触发次数与被取消手势次数，暴露只读全局对象（如 `window.__WD_METRICS__`）供无头测试断言读取。

### 3.4 全自动测试验收矩阵（`scripts/test-ipad.mjs`）

以下测试全部在现有 Windows Node + 无头浏览器（Chromium 与 WebKit）环境中自动运行，作为轨道 A 的合入门禁：

| 测试编号 | 验证目标 | 自动化断言标准 |
| --- | --- | --- |
| **A1** | ES5 语法与 iOS 9 API 静态守卫 | 编译产物通过 ES5 解析器校验；静态扫描禁止出现未 polyfill 的 iOS 10+ 常见 API（如 `NodeList.prototype.forEach`、`Object.entries`、`Object.values`、`Array.prototype.includes`、`URLSearchParams`、`replaceChildren`） |
| **A2** | 轻点即时触发与防双触发 | 在模拟触屏环境按顺序派发 `touchstart` → `touchend` → 350 ms 后合成 `click`；断言点词/评级/翻页回调**严格只执行 1 次**，且在 `touchend` 同步周期内完成 |
| **A3** | 滑动、缩放与长按误触防护 | 分别模拟 `touchmove` 位移 20 px、双指 `touches.length === 2`、`touchcancel`、按住 600 ms；断言触发次数均为 **0** |
| **A4** | 桌面鼠标与键盘无回归 | 在无触控事件下派发鼠标 `click` 与翻页快捷键；断言查词、评级、翻页全部正常 |
| **A5** | 局部 DOM 刷新证明 | 评级前持有当前页某无关词节点引用 `refNode`；触发其他单词评级后，断言 `document.contains(refNode) === true`（未整页重建），且同页所有目标词节点样式与行间释义同步更新 |
| **A6** | 跨章、存储与诊断隔离 | 连续跨章翻页并刷新页面，断言阅读位置与词书合并逻辑正确；断言诊断包不会写入生产 `localStorage` 键 |
| **A7** | 自动化微基准归档 | 无头 WebKit 自动执行 30 次点词、30 次评级局部更新、10 次同章/跨章翻页，输出 JSON 报告（中位数、P95、最大值）用于回归对比 |

---

## 4. 轨道 B：零 WSL 的 iOS 9 原生方案与 CI 编译流水线

### 4.1 零 WSL 编译路线对比与选型

为彻底避免在 Windows 上安装 WSL 占用空间，原生编译方案按以下优先级选定：

| 路线 | Windows 磁盘增量 | 适配无人值守 | 选型定位 |
| --- | --- | --- | --- |
| **GitHub Actions（`ubuntu-latest` + Theos）** | **0 MB** | 极高（Push / 手动触发全自动出包与校验） | **主选方案**。Ubuntu Runner 搭配 Theos 与旧版 SDK 对 iOS 9.0 / `arm64` 兼容可控（现代 macOS Runner 的新版 Xcode 已不再支持 iOS 9 部署目标） |
| **越狱 iPad 本机 Theos + Windows 自带 OpenSSH** | **0 MB** | 中（需实机在线） | **备选方案**。仅在日后需要高频现场调 UI 时启用，通过 `ssh`/`scp` 同步源码并在 iPad（A8X / 2 GB）上直接 `make package install` |
| **GitHub Codespaces / 闲置 Linux 主机** | **0 MB** | 高 | **调试备选**。用于需要交互式 Linux 终端排查编译链接错误时临时启用，用完即销毁 |
| **Windows 原生 Cygwin + Theos** | ~500 MB–1.5 GB | 差 | **放弃**。Theos 官方已废弃 Cygwin 支持，旧工具链维护停滞、排错成本高 |

### 4.2 跨端数据契约与 Windows 预处理管线

将复杂的 EPUB 解析、HTML 清洗与大词典索引留在现有的 Windows TypeScript/Node 工具链中完成，原生 iPad 端只做**薄客户端（读 SQLite + 排版渲染 + 写状态）**，大幅缩减 Objective-C 代码量与旧系统兼容风险。

#### 双库分离设计（内容可替换，记录不丢失）

1. **只读内容库：`content.sqlite`**（由 Windows 端预处理生成，可随时重建覆盖）
   - `meta (key, value)`：包含 `schema_version`、`book_id`（基于规范化书源内容的稳定 SHA-256，不再仅依赖文件名和字节数）、书名、作者。
   - `chapters (chapter_index, title, char_count)`：章节目录。
   - `paragraphs (chapter_index, para_index, char_offset, text)`：纯文本段落与章内字符偏移量。
   - `dictionary (headword, lemma, freq_rank, brief_zh, detail_json)`：按 `headword` 建索引，支持大词典毫秒级离线查词。
2. **个人学习库：`user_state.sqlite`**（iPad 端持久化，仅增量更新与备份）
   - `vocab (word_key PRIMARY KEY, rating, context_sentence, book_id, chapter_index, char_offset, updated_at)`
   - `reading_progress (book_id PRIMARY KEY, chapter_index, para_index, char_offset, updated_at)`
   - **位置锚点原则**：严禁保存屏幕页码（会随字号、横竖屏变化），统一保存 `(book_id, chapter_index, char_offset)`。
3. **跨端交换格式（JSON v1）**
   - 显式携带 `format_version`、`exported_at`、`source_platform`；
   - 明确导入合并策略：词书默认按 `word_key` 对比 `updated_at` 取较新值（保留冲突日志），导入前自动生成只读备份快照，杜绝静默覆盖。

> 以上预处理脚本、Schema 生成与导入合并逻辑，**100% 可在 Windows Node 环境下通过单元测试完成自动验收**。

### 4.3 原生最小可行样机（MVP）架构（`ios9-native/`）

原生工程独立存放在仓库的 `ios9-native/` 目录，不干扰现有 Web 工程：

```text
ios9-native/
├── Makefile                  # Theos 构建配置（arm64 / iOS 9.0 / iphoneos-arm）
├── control                   # Debian 包元信息（rootful: iphoneos-arm）
├── Resources/
│   ├── Info.plist            # MinimumOSVersion = 9.0, 禁用无需权限
│   └── sample_content.sqlite # 合成原创示例书 + 迷你测试词表（无隐私数据）
└── Sources/
    ├── main.m
    ├── AppDelegate.h/.m      # 应用生命周期与启动入口
    ├── WDStorage.h/.m        # 直接调用系统内置 libsqlite3，零第三方依赖
    ├── WDTextLayout.h/.m     # TextKit 排版与触点反查单词边界
    ├── WDReaderViewController.h/.m  # 正文阅读、点词浮层、评级、翻页、位置恢复
    └── WDBenchLogger.h/.m    # 可选日志统计（冷启动、查词、翻页耗时）
```

**关键技术选型说明**：
- **零外部依赖**：直接使用 iOS 9 系统自带的 `UIKit`、`Foundation`、`CoreText`/`TextKit` 与 `libsqlite3`，不引入 CocoaPods/Carthage/Swift 运行时（避免 iOS 9 缺少系统 Swift ABI 带来的体积膨胀与兼容问题）。
- **排版引擎分步走**：
  - **MVP 第一步**：使用 **TextKit**（`UITextView` + `NSAttributedString` + `NSLayoutManager` 的 `characterIndexForPoint:`）实现正文渲染、生词着色高亮、零延迟点击查词和浮层释义。实现最简洁、可维护性高。
  - **后续增强评估**：若实机验收后确认强依赖“正文上方紧贴中文小字”的行间释义，再单独评估基于 **Core Text**（`CTRubyAnnotation` 或自定义行绘制）的渲染器替换 `WDTextLayout`。

### 4.4 GitHub Actions 零 WSL 自动构建与静态校验流水线

新增工作流 `.github/workflows/ios9-native.yml`，全部运行在 GitHub 托管的 `ubuntu-latest` 上：

#### 构建配置要点
- 目标架构：`ARCHS = arm64`
- 最低部署版本：iOS `9.0`（链接器标志 `-miphoneos-version-min=9.0`）
- Debian 包架构字段（传统 rootful 越狱）：`Architecture: iphoneos-arm`
- 安装目录：`/Applications/WordDrizzle.app/`

#### Apple SDK 合规与隔离机制
开源构建工具不会自动授予 Apple SDK 的使用或再分发权。流水线必须遵守以下规则：
1. **严禁将任何 Apple SDK 文件提交到公开仓库**；
2. 仅在确认所用 SDK 来源符合适用的 Apple Xcode 与 SDK 协议后，通过受控私有渠道（例如私有 GitHub Secret / 私有 Artifact / 自托管受控地址）在 CI 运行时注入 SDK；
3. 若工作流未检测到 SDK 配置，则自动降级为**仅执行源码格式/语法静态检查并优雅退出**，不影响主仓库 CI 状态。

#### 无人值守产物自动校验门禁（无需真机即可在 Ubuntu 上完成）

每次编译生成 `.deb` 后，CI 自动执行 5 项二进制与打包审计，全部通过才上传为待验收 Artifact：

1. **Debian 包结构校验**（`dpkg-deb --info` / `dpkg-deb --contents`）：
   - 校验 `Architecture` 为 `iphoneos-arm`；
   - 校验包内路径为 `/Applications/WordDrizzle.app/`，且不含 `.DS_Store`、测试残留或私人文件。
2. **Plist 校验**：
   - 校验 `Info.plist` 中 `MinimumOSVersion` 为 `9.0`，`CFBundleExecutable` 与实际可执行文件名一致。
3. **Mach-O 二进制架构与系统下限校验**（`llvm-objdump` / `macho` 脚本）：
   - 校验可执行文件为合法 `arm64` Mach-O；
   - 校验加载命令 `LC_VERSION_MIN_IPHONEOS` 的 `version` 为 `9.0`。
4. **iOS 9.0 符号兼容性黑名单检查**：
   - 解析未定义外部符号与 Objective-C Selector，拦截明显属于 iOS 10+ 才引入的常见 API（如 `safeAreaLayoutGuide`、`safeAreaInsets`、`UIImpactFeedbackGenerator`、`UIGraphicsImageRenderer`、未加 `respondsToSelector:` 防护的新接口），从编译期堵住旧系统启动闪退。
5. **代码签名与产物归档**：
   - 确认已通过 `ldid` 完成越狱环境所需的伪签名（pseudo-sign）与基础 entitlements 写入；
   - 输出 `.deb`、SHA-256 校验值与自动审计报告（`build-audit.md`）至 GitHub Actions Artifact。

---

## 5. 安全、隐私与仓库治理补充规则

1. **分支与推送防线**
   - 仅从干净分支向公开仓库推送，严禁推送含私人数据历史的本地旧分支或旧标签。
   - CI 增加提交前/构建期密钥与私人文件守卫，检测 `.epub`、大型词典、个人词书导出文件及 SDK 目录误入暂存区。
2. **`.gitignore` 扩展项**
   在现有规则基础上，补充原生构建与预处理产物忽略项：
   ```gitignore
   # Native iOS 9 build artifacts & SDKs
   ios9-native/.theos/
   ios9-native/packages/
   ios9-native/obj/
   *.deb
   *.ipa
   *.sdk/
   sdks/
   # Generated local databases & private backups
   *.sqlite
   *.sqlite-shm
   *.sqlite-wal
   !ios9-native/Resources/sample_content.sqlite
   ```
3. **对外许可表述**
   - 在正式 `LICENSE` 文件定稿前，所有公开文档与包描述（`control` 文件等）统一表述为“源码公开，拟采用非商业许可”，避免使用与限制商业用途冲突的“OSI 开源”措辞。

---

## 6. 无人值守执行路线图（里程碑）

以下 **M1 至 M5 全部可由脚本/开发代理无人值守完成**，不需要你介入真机操作：

| 里程碑 | 交付内容 | 自动化验收标准 | 依赖人工？ |
| --- | --- | --- | --- |
| **M1：轻量版触控与局部刷新** | 改造 `ipad/reader.ts` 轻点状态机、Ghost Click 防护与 `data-word` 局部刷新 | 测试矩阵 A1–A6 全绿；原有现代版 `test-browser.mjs` 无回归 | 否 |
| **M2：独立待测 HTML 与基准报告** | 更新 `scripts/build-ipad.mjs` 生成 `WordDrizzle-TouchOpt.html` 与 `-Bench.html` | 确认 `WordDrizzle.html` 字节与哈希未变动；产出 A7 无头基准 JSON/MD 报告 | 否 |
| **M3：跨端 SQLite 协议与预处理** | 新增 Windows 端 EPUB/词典 → `content.sqlite` 预处理工具与 `user_state.sqlite` 迁移模块 | 合成示例书转换、查词索引查询、进度读写与词书冲突合并单元测试全绿 | 否 |
| **M4：原生 iOS 9 MVP 源码** | 落地 `ios9-native/`（Objective-C + UIKit + TextKit + `libsqlite3` + 合成样本） | 代码无 iOS 10+ 裸调用，无硬编码隐私路径，Makefile/control/Info.plist 规范完整 | 否 |
| **M5：零 WSL CI 编译与二进制审计** | 上线 `.github/workflows/ios9-native.yml`（Ubuntu + Theos） | Actions 绿色通过；自动输出 `.deb` + SHA-256 + Mach-O/iOS 9.0 审计报告（Windows 0 空间增量） | 否（仅需一次合规 SDK 秘钥配置） |

---

## 7. 延期的人工实机验收清单（M6 · 等你有空再做）

当你未来有空拿起 iPad Air 2 时，无需再排查环境或搭建工具链，只需按以下两步直接验收最终产物：

### 验收包 1：轻量版触控优化验证
1. 将新文件名 `WordDrizzle-TouchOpt.html` 与 `WordDrizzle-TouchOpt-Bench.html` 经局域网传至 `/var/mobile/Documents/`（保留旧版 `WordDrizzle.html` 不动），传完即关闭文件服务器。
2. 在诊断版上分别做 10 次点词、评级、同章翻页、跨章翻页，核对内置面板数据是否达到中位数 `< 50 ms` 且无漏触/双触发。
3. 核对滑动翻阅、长按、切回旧版查看原记录是否完好。

### 验收包 2：原生样机可行性验证（仅在需要大词典/独立 App 时执行）
1. 从 GitHub Actions Artifact 下载已通过静态审计的 `com.fuchenw.worddrizzle_*.deb` 并核对 SHA-256。
2. 在越狱 iPad 上安装后依次验证：**冷启动 → 展示示例章 → 点词看义 → 评级一次 → 翻页 → 彻底杀进程重启后恢复位置与评级 → 干净卸载**。
3. 基于两份实机体验做最终决策：保留改进后的轻量版，或以原生样机为基础继续扩展完整书架与大词典。

---

