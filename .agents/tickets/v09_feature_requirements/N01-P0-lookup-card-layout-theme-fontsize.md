# N01 [P0]：查词弹出卡片全面重构（浅色高区分度、大视野释义布局与字体大小调整）

- **优先级**：P0（最高频交互界面直接痛点）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDDictionaryUI.h/.m`、`ios9-native/Sources/WDSettingsViewController.m`

## 1. 现状根因分析（源码核实）

1. **浅色模式视觉融为一体、可读性差**（`WDReaderViewController.m` L816–830）：
   - 纸色主题（`theme == 0`）：正文背景 `(0.97, 0.96, 0.92)`，查词卡 `(0.99, 0.98, 0.94)`，几乎同色且无阴影、无顶部分割线。
   - 纯白主题（`theme == 1`）：正文背景 `whiteColor`，查词卡也是 `whiteColor`，与正文文字完全混在一起，毫无层级边界。
2. **详细释义可视区被严重挤压，滑动极累**（`WDReaderViewController.m` L955–1025）：
   - 查词卡总高度仅为 `reader.height * 0.42`（最小 `380pt`），但卡片内垂直堆叠了 **6 层固定控件**：
     1. 词头 + 词频 + 关闭（`~48pt`）
     2. 3 行原句 `excerpt`（`~60pt`）
     3. 独占一整行的 3 个朗读按钮 `speech`（`44pt`）
     4. 词典切换标签栏 `lookupTabs`（`44pt`）
     5. 评级文字 + `+前词/+后词` 独占一整行（`44pt`）
     6. `1 2 3 4 5 w i` 评级条（`52pt`）
   - 壳子总计占去 **~292pt**，留给核心 `lookupDefinition`（详细释义）的高度仅剩 **~80pt（3–4 行）**。
3. **缺少查词卡字体大小调节**：
   - `WDDictionaryUI.m` L82/90/91 与 `WDReaderViewController.m` L910 全部将详查字体写死为 `17pt`。

## 2. 改造方案

### 2.1 浅色模式强区分与层级阴影（参考夜间模式高对比度）
- **卡片外观（`lookupCard`）**：
  - 顶部双圆角或独立边框 + 清晰顶部 1px 分割线；
  - 添加向上的柔和投影：`layer.shadowColor = [UIColor blackColor].CGColor`、`layer.shadowOffset = CGSizeMake(0, -3)`、`layer.shadowRadius = 10`、`layer.shadowOpacity = night ? 0.45 : 0.18`（禁用 `masksToBounds` 以便投影可见，确保无离屏卡顿可设 `shadowPath`）；
  - **浅色/纸色差异化底色**：
    - 纯白主题（`theme == 1`）：卡片改用柔和冷灰白 `#F3F5F8`（或卡片纯白 + 正文区域叠加半透明淡遮罩 `black 0.08` + 顶边 `#CBD5E1`），使卡片与正文一眼分离；
    - 纸色主题（`theme == 0`）：卡片改用更清晰区分的浅象牙/暖白 `#FFFFFF` + 顶边 `#D6CFC2` + 明显投影；
    - 同步提升 `lookupTabs` 选中态底色、`lookupWord` 标题色、词典内粗体强调色（`accent`）和按钮边框对比度。
- **同步检查 Popover 弹出菜单**（`showAppearance`、`WDReaderNavigator`）：浅色模式下统一明确背景色与边框对比度，保证文字和选中项清晰可辨。

### 2.2 布局瘦身与两段式高度（释放 3–4 倍释义阅读空间）
将原本 6 层垂直控件压缩为 **3 层紧凑壳 + 超大释义滚动区**：
1. **顶部标题工具栏（单行 `44pt`）**：
   - 左侧：`单词（→原形）` + `[词频徽章]`
   - 右侧紧凑按钮组：`[朗读词]`、`[朗读句]`（图标或极简短字，不再占独立一整行）、`[A-]`、`[A+]`（实时调节释义字号）、`[展开/收起]`（切换半屏/大屏）、`[关闭]`。
2. **词典标签 + 折叠原句区（紧凑）**：
   - `lookupTabs` 压缩为 `34–36pt`（仅命中多本词典时显示，单本词典可将词典名直接作为小标签放在右上角，再省 `36pt`！）；
   - `lookupExcerpt` 原句默认折叠为 **单行精简展示**（点按原句可切换展开完整 3 行或隐藏），再省 `~40pt`。
3. **核心详细释义区（`lookupDefinition`）**：
   - 占据卡片中间所有弹性空间，默认高度从 `~80pt` 提升至 **`240–320pt`**；
   - 展开模式下卡片高度切换至 `reader.height * 0.78`（最小 `560pt`），长词典释义（牛津/朗文/柯林斯）一屏看全，几乎无需频繁滑动。
4. **底部操作栏（合并为单行 `44pt`）**：
   - iPad 宽度宽裕（>= 768pt），直接横向合并为：`[←前词]` | `[1] [2] [3] [4] [5] [w] [i]` | `[后词→]`，取消多余的“当前熟悉度”文字占位行（当前已选评级直接通过按钮高亮+`✓` 表达，再省 `44pt`）。

### 2.3 查词字体大小独立调节
- 新增 `NSUserDefaults` 键 `wd.lookup.fontSize`（范围 `14–26 pt`，默认 `17 pt`，步进 `1–2 pt`）。
- 改造 `WDStyledDefinition(NSString *text, BOOL markup, CGFloat fontSize, UIColor *ink, UIColor *accent)`（向后保留或统一调用点）：按 `fontSize` 动态构造 `normal` / `bold` / `italic` / `boldItalic` 字体。
- 点击卡片顶部 `A-` / `A+` 立即持久化并重绘当前词典释义（同时在设置页「阅读偏好」卡片中同步提供“查词字号”控制）。

## 3. 边界条件与约束

- 兼容 iPad 竖屏（768pt）、横屏（1024pt）及 iOS 9 分屏窄宽（Compact 320–438pt）：窄宽下底部操作栏需优雅降级（如紧凑间距或自动换行），严禁按钮文字截断或溢出屏幕。
- 旋转屏幕时同步更新 `lookupCard.layer.shadowPath`。
- 严禁引入 iOS 10+ API。

## 4. 验收标准

- [ ] 纸色与纯白模式下，查词卡片与正文边界清晰锐利（具明显色差、顶边线与阴影）。
- [ ] 查词卡默认状态下，详细释义区可视高度 `>= 220pt`；点击「展开」后扩展至近全屏，支持一键收起。
- [ ] 点击 `A-` / `A+` 可在 `14–26pt` 之间即时调节详细释义字号并持久化生效。
- [ ] 朗读、前/后扩选短语、多词典切换、`1–5/w/i` 评级与 VoiceOver 无障碍标识全部保持正常。
- [ ] 通过 `smoke-guard.mjs` 与 `audit-ios9-deb.mjs --source-only`。
