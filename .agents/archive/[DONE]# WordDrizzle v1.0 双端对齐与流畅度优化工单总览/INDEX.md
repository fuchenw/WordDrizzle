# WordDrizzle v1.0 双端对齐与流畅度优化工单总览

> 生成日期：2026-12-22
> 协作原则：双分支彻底隔离并行（PC Web → `main`，iOS 9 原生 → `ios9-native`），仅统一跨端数据格式（JSON v2 + 7 列 CSV）与核心算法规范（词形还原 + SRS 调度）。
> 本轮显式不做：PC Web 书架增强（W05）、双端阅读进度与书籍 SHA-256 同步、iOS 9 取色器、iOS 9 蓝牙键鼠。

## 工单看板

2026-12-22 本地实施结果见 [测试清单与执行记录](./TEST-RESULTS.md)。待验项保留开放状态。

| 工单 ID | 优先级 | 目标分支 | 标题 | 核心模块 | 前置依赖 | 状态 |
| --- | --- | --- | --- | --- | --- | --- |
| [S01](./S01-P0-sync-web-changes-to-main.md) | **P0** | `main` | 纯 Web 增量改动精准回填 `main` 与双分支边界收敛 | `Reader.tsx`, `Settings.tsx`, `services/*` | 无 | 本地通过 |
| [S02](./S02-P0-json-v2-book-title-and-web-dexie-v4.md) | **P0** | `main` + `ios9-native` | JSON v2 扩展 `book_title` 与 PC Web Dexie v4 全量学习底座 | `nativeSync.ts`, `WDExchange.m`, `WDStorage.m`, `db.ts`, `Settings.tsx` | S01 | 待原生往返 |
| [S03](./S03-P0-unified-rule-lemmatizer.md) | **P0** | `ios9-native` + `main` | 双端统一轻量规则词形引擎（修 `based→bas` & Web 移除 `compromise`） | `WDStorage.m`, `services/lemmatizer.ts`, `textProcessor.ts` | S01 | 待 Foundation |
| [W01](./W01-P1-web-reader-ux-and-context-alignment.md) | **P1** | `main` | PC Web 阅读体验对齐（3 主题/查词字号/按评级撤译文/书签/例句与任意短语入库） | `Reader.tsx`, `readerStyles.ts`, `textProcessor.ts`, `selection.ts` | S02, S03 | 自动化通过 |
| [W02](./W02-P1-web-vocab-srs-and-anki-csv.md) | **P1** | `main` | PC Web 独立生词本、离线 SRS 复习与 7 列增量 Anki CSV | `App.tsx`, `Vocab.tsx`, `srs.ts`, `export.ts` | S02 | 自动化通过 |
| [W03](./W03-P2-web-offline-speech-and-stats.md) | **P2** | `main` | PC Web 离线朗读（Web Speech）与阅读统计页 | `App.tsx`, `speech.ts`, `stats.ts`, `Stats.tsx`, `Reader.tsx` | S02, W02 | 自动化通过 |
| [W04](./W04-P1-web-smoothness-and-perf-audit.md) | **P1** | `main` | PC Web 整体流畅度排查与 4 项热路径性能优化 | `rubyLayout.ts`, `Reader.tsx`, `db.ts` | S03, W01 | 大章回归通过 |
| [I01](./I01-P0-ios9-arbitrary-phrase-drag-highlight.md) | **P0** | `ios9-native` | iOS 9 长按自由划词任意长度短语高亮、自动复制与入生词本 | `WDReaderViewController.m`, `WDTextLayout.h/.m`, `WDStorage.h/.m` | S02 | 待真机 |
| [I02](./I02-P1-ios9-smoothness-and-perf-audit.md) | **P1** | `ios9-native` | iOS 9 整体流畅度排查与 3 项热路径性能优化 | `WDReaderViewController.m`, `WDVocabViewController.m`, `WDStorage.m` | S03, I01 | 待真机 |

## 推荐执行波次

1. **波次 1（地基）**：`S01` → 并行 `S02` + `S03`
2. **波次 2（核心体验）**：`main` 线推进 `W01` → `W02`；`ios9-native` 线并行推进 `I01`
3. **波次 3（闭环与流畅度）**：`main` 线推进 `W04` + `W03`；`ios9-native` 线推进 `I02`

## 全局红线（所有工单必须遵守）

1. **分支隔离**：`main` 严禁混入 `ios9-native/`、`ipad/` 或原生构建脚本；`ios9-native` 上仅改原生、跨端规范与共测脚本，不反向污染 `main` 专属前端 UI。
2. **iOS 9.0 兼容**：`ios9-native` 严禁引入任何 iOS 10+ API 与 `@try/@catch/@throw`（编译开启 `-fobjc-arc -fno-objc-exceptions`），每次改动必须通过 `node scripts/smoke-guard.mjs` 与 `node scripts/audit-ios9-deb.mjs --source-only`。
3. **零第三方依赖（原生端）**：`ios9-native` 仅链接系统 `Foundation / UIKit / CoreGraphics / ImageIO / AVFoundation / QuartzCore` 与 `libsqlite3 / libz`。
4. **跨端数据向后兼容**：JSON v2 新增 `book_title` 必须为**可选字段**（缺省视为 `null`），不得破坏已有 JSON v2 文件的解析、合并与备份快照机制；SQLite `WDST` 保持 `user_version = 1` 增量加列。
5. **受保护资产与安全**：严禁修改 `dist-ipad/WordDrizzle.html` 与 `ios9-native/Resources/sample_content.sqlite`；严禁提交个人书库、大词典、个人导出 JSON 或 Apple SDK；严禁未经用户确认执行 `git push`。
