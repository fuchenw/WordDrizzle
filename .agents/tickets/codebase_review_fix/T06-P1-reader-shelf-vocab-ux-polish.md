# T06 [P1]：阅读器、书架、生词本高频体验与健壮性打磨

- **优先级**：P1（高频日常阅读与书库管理体验修复）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDBookshelfViewController.m`、`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDGlossLayoutManager.m`、`ios9-native/Sources/WDDictionaryUI.m`、`ios9-native/Sources/WDBookInbox.m`、`ios9-native/Sources/WDBookMedia.m`、`ios9-native/Sources/WDVocabViewController.m`、`ios9-native/Sources/WDReaderNavigator.m`

## 1. 问题描述与源码依据

1. **书架缺少「删除书籍」入口**（`WDBookshelfViewController.m`）：
   - 目前支持新建/重命名/删除文件夹和移动书籍，但没有在 App 内删除外部导入书籍（`books/*.sqlite`）的 UI 操作；长期使用后只能依赖越狱文件管理器手动删文件。
2. **点击翻页模式下，点边缘关闭查词卡会连带误翻页**（`WDReaderViewController.m` L1616–1622）：
   - 查词卡打开时点左右 15% 边缘区域，执行 `[self hideLookup]` 后未判断 `if (!hadLookup)`，直接触发 `[self turnPageForward:...]`。
3. **生词率体检在词频门槛为「全部 (0)」时虚高近 99%**（`WDStorage.m` L1182, L1202–1205）：
   - `level == 0` 时跳过词典查频，把 `the / a / is` 等全部未评高频词都计作候选生词，徽标极易误导用户。
4. **收件箱批处理游标按数组下标持久化易漂移**（`WDBookInbox.m` L113, L143）：
   - `wd.inbox.pendingOffset` 存的是目录枚举下标（且有符号 `NSInteger` 转 `NSUInteger`），文件增删会导致跳过新书或卡死在坏文件上。
5. **行间译文行首短词被误跳过 + 重复测量字体**（`WDGlossLayoutManager.m` L106–109）：
   - 行首短词（如 `I`、`a`）译文略宽时 `x < nextX`（`x < minX`）会被直接丢弃，而不是向右夹紧对齐到 `minX`；每次 `drawGlyphs` 重复调用 `sizeWithAttributes:`。
6. **详查词典 HTML 渲染细节缺陷**（`WDDictionaryUI.m` L118, L153–156）：
   - `<b><i>...</i></b>` 嵌套仅生效粗体、丢失斜体；跳过 `<style>`/`<script>` 时硬匹配 `</style>`，遇到 `</style >` 会截断剩余释义。
7. **多处边界与 UI 细节**：
   - `WDVocabViewController.m` L199：`tableHeaderView` 高度写死 `136`，大字体或竖屏窄宽下提示文字可能被裁切；
   - `WDBookMedia.m` L103–106, L142：内存警告 `clearThumbnails:` 未同步清理 `WDRecency`；`completion(image)`、`WDBookInbox.m` L120 `progress(...)`、`WDReaderNavigator.m` L255 `choose(...)` 缺少 block 判空保护。

## 2. 改造方案

1. **书架支持安全删除外部书籍**：
   - 在长按/「移动」菜单中为非内置示例书（`book[@