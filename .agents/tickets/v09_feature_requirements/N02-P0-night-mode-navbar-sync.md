# N02 [P0]：修复夜间模式顶部导航栏与状态栏未变深色

- **优先级**：P0（夜间阅读刺眼白条，高频视觉体验 Bug）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/AppDelegate.m`、`ios9-native/Sources/WDBookshelfViewController.m`、`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDSettingsViewController.m`、`ios9-native/Sources/WDVocabViewController.m`、`ios9-native/Sources/WDStatsViewController.m`

## 1. 现状根因分析（源码核实）

通过全局检索 `navigationBar` / `barStyle` 定位到明确 Bug：
1. `WDBookshelfViewController.m` L342 在 `viewWillAppear:` 设置了 `navigationBar.barStyle = self.night ? UIBarStyleBlack : UIBarStyleDefault`，**但在 L358 `viewWillDisappear:` 中硬编码重置为了 `UIBarStyleDefault` 和 `tintColor = nil`**！
2. `WDReaderViewController.m`、`WDSettingsViewController.m`、`WDVocabViewController.m`、`WDStatsViewController.m` 均未接管 `navigationBar` 样式。
3. 结果：一从书架推入阅读器、设置页、生词本或统计页，顶部 `UINavigationBar` 立即变回刺眼纯白色，且在阅读器内通过 `Aa` 面板实时切换夜间主题时，顶部导航栏完全不变深色。
4. 此外，夜间模式下 `WDReaderViewController` 的工具栏按钮底色（`updateLayerStyle:` 中写死的浅绿 `0.84, 0.94, 0.91`）和未选中灰字在深色导航栏上对比度偏低。

## 2. 改造方案

1. **在 `WDNavigationController`（`AppDelegate.m`）或共享工具函数中统一管控导航栏主题**：
   - 根据 `[[NSUserDefaults standardUserDefaults] integerForKey:@"wd.reader.theme"]` 实时应用导航栏外观：
     - **夜间（`theme == 2`）**：`barStyle = UIBarStyleBlack`、`barTintColor = #111827`（或 `#161B22`）、`tintColor = #93C5FD`、`titleTextAttributes = @{NSForegroundColorAttributeName: #F9FAFB}`、`translucent = NO`（防止 iOS 9 半透明毛玻璃泛灰白）；状态栏自动呈现浅色文字（`UIStatusBarStyleLightContent`）。
     - **纸色（`theme == 0`）**：`barStyle = UIBarStyleDefault`、`barTintColor = #F7F5EB`、`tintColor = #085954`（或主题强调色）、`titleTextAttributes = @{NSForegroundColorAttributeName: #1F2937}`。
     - **纯白（`theme == 1`）**：`barStyle = UIBarStyleDefault`、`barTintColor = #FFFFFF`、`tintColor = #2563EB`、`titleTextAttributes = @{NSForegroundColorAttributeName: #111827}`。
2. **移除 `WDBookshelfViewController.m` L358 `viewWillDisappear:` 中强行还原为 `UIBarStyleDefault` 的代码**。
3. **所有页面同步响应主题**：
   - `WDReaderViewController.m`：`viewWillAppear:` 与 `applyAppearance` 均触发导航栏主题同步；`updateLayerStyle:` 针对夜间模式适配深青选中底色与高对比前景字色；
   - `WDSettingsViewController.m`、`WDVocabViewController.m`、`WDStatsViewController.m`：在 `viewWillAppear:` 同步应用夜间导航栏及深色列表背景/文字（确保从书架进入全链路深色一致，无白闪）；
   - `WDNavigationController` 转发 `childViewControllerForStatusBarStyle` 或根据 `barStyle` 保证状态栏时间/电量在夜间模式下清晰可见。

## 3. 边界条件与约束

- 禁止使用 iOS 13+ 才有的 `UINavigationBarAppearance` / `standardAppearance` / `scrollEdgeAppearance`。
- 仅使用 iOS 9 原生支持的 `barStyle`、`barTintColor`、`tintColor`、`titleTextAttributes`、`translucent`。
- 验证沉浸全屏切换（隐藏/显示导航栏）后，导航栏深色样式不丢失、布局不跳动。

## 4. 验收标准

- [ ] 夜间模式下，书架、阅读器、设置页、生词本、学习统计页顶部导航栏与状态栏全链路保持深色。
- [ ] 阅读器 `Aa` 面板在「纸色 / 纯白 / 夜间」之间实时切换时，顶部导航栏与 `译/频/词` 按钮即时同步变色。
- [ ] 从沉浸全屏恢复导航栏时，深色主题保持一致。
- [ ] 通过 `smoke-guard.mjs` 与 `audit-ios9-deb.mjs --source-only`。
