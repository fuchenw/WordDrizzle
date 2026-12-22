# WordDrizzle v0.9 新需求与体验升级工单总览

> 生成日期：2026-12-22  
> 基线分支：`ios9-native`（v0.8.0）  
> 说明：与 `../codebase_review_fix/` 独立分开管理，本目录聚焦本轮明确提出的新产品需求与极简学习闭环补齐项。

## 工单看板

| 工单 ID | 优先级 | 类别 | 标题 | 核心目标文件 | 状态 |
| --- | --- | --- | --- | --- | --- |
| [N01](./N01-P0-lookup-card-layout-theme-fontsize.md) | **P0** | 明确需求 | 查词弹出卡重构：浅色高区分度/阴影、大面积释义区、展开模式与字号调整 | `WDReaderViewController.m`, `WDDictionaryUI.h/.m`, `WDSettingsViewController.m` | `OPEN` |
| [N02](./N02-P0-night-mode-navbar-sync.md) | **P0** | 明确需求 | 修复夜间模式顶部导航栏与状态栏未变深色 | `AppDelegate.m`, `WDBookshelfViewController.m`, `WDReaderViewController.m`, `WDSettingsViewController.m`, `WDVocabViewController.m`, `WDStatsViewController.m` | `OPEN` |
| [N03](./N03-P0-decouple-frequency-json.md) | **P0** | 明确需求 | 词频与词典彻底解耦：iOS 原生端支持独立词频 JSON 文件 | `WDStorage.h/.m`, `WDReaderViewController.m`, `WDSettingsViewController.m`, `WDWiFiTransferServer.m`, `WDWiFiTransferInbox.m` | `OPEN` |
| [N04](./N04-P0-real-folder-sync.md) | **P0** | 明确需求 | 书架文件夹与实机 `books/` 子目录双向同步 | `WDStorage.h/.m`, `WDBookshelfViewController.m`, `WDBookImporter.m` | `OPEN` |
| [N05](./N05-P1-json-v2-only-cleanup.md) | **P1** | 明确需求 | 废弃跨端 JSON v1 兼容，全仓仅保留 JSON v2 | `WDExchange.h/.m`, `WDSettingsExchange.m`, `WDStorage.h/.m`, `services/nativeSync.ts`, `services/__tests__/nativeSync.test.ts` | `DONE` |
| [N06](./N06-P1-wifi-transfer-simple-auth.md) | **P1** | 明确需求 | Wi-Fi 传书口令极简化（4 位数字 PIN 或可选局域网免口令） | `WDWiFiTransferServer.h/.m`, `WDSettingsViewController.m` | `OPEN` |
| [N07](./N07-P1-learning-loop-essentials.md) | **P1** | 学习补齐 | 极简语言学习补齐：按评级撤译文、多例句保留与增量导出（对接 Anki） | `WDReaderViewController.m`, `WDStorage.h/.m`, `WDExchange.h/.m`, `WDSettingsViewController.m` | `OPEN` |

## 全局开发约束

1. **iOS 9.0 兼容**：严禁使用 iOS 10+ API（含 `safeAreaLayoutGuide`、`UINavigationBarAppearance`、`UISheetPresentationController` 等），改动后必须通过 `node scripts/smoke-guard.mjs` 与 `node scripts/audit-ios9-deb.mjs --source-only`。
2. **联动登记**：若任何工单新增/删除 `.h/.m` 源码文件，必须同步更新 `ios9-native/Makefile`、`scripts/smoke-guard.mjs` 和 `scripts/audit-ios9-deb.mjs`。
3. **安全底线**：物理目录同步与新文件上传仍须保持 `lstat` / `O_NOFOLLOW` / 防路径穿越（`..`、绝对路径、符号链接拦截）机制。
