# WordDrizzle 工程改进工单总览

> 生成日期：2026-12-22  
> 来源：全仓代码独立 Review + `docs/review2026年12月22日.md` 交叉验证  
> 基线分支：`ios9-native`（v0.8.0）

## 工单看板

| 工单 ID | 优先级 | 标题 | 涉及端 / 模块 | 来源 | 状态 |
| --- | --- | --- | --- | --- | --- |
| [T01](./T01-P0-wifi-server-stability-and-fd-race.md) | **P0** | Wi-Fi 传书 Socket fd 竞态与大文件上传稳定性修复 | iOS 9 原生 (`WDWiFiTransferServer.m`) | 历史 Review 验证 | `DONE` |
| [T02](./T02-P0-epub-import-svg-and-entities.md) | **P0** | EPUB/HTML/MD 导入解析缺陷修复（SVG 封面、HTML4 实体等） | iOS 9 原生 (`WDBookImportContent.m`, `WDBookImporter.m`) | 历史 Review 验证 | `DONE` |
| [T03](./T03-P0-lemmatization-and-cross-platform-wordkey.md) | **P0** | 词形还原补齐与双端词键匹配统一（解决同词多形态重复标记） | iOS 9 原生 (`WDStorage.m`, `WDReaderViewController.m`) | 本次独立 Review 新增 | `OPEN` |
| [T04](./T04-P1-web-vocab-export-and-native-sync-ui.md) | **P1** | PC Web 生词导出修复、词书/StarDict 边界加固与 JSON v2 同步 UI 接入 | PC Web (`Reader.tsx`, `Settings.tsx`, `wordbook.ts`, `stardict.ts`) | 融合（历史+新增） | `DONE` |
| [T05](./T05-P1-storage-perf-and-queue-isolation.md) | **P1** | SQLite 查询热路径缓存优化、词典缓存刷新与后台队列解耦 | iOS 9 原生 (`WDStorage.m`, `WDBookshelfViewController.m`, `WDSettingsViewController.m`) | 历史 Review 验证 | `OPEN` |
| [T06](./T06-P1-reader-shelf-vocab-ux-polish.md) | **P1** | 阅读/书架/生词本高频体验与健壮性打磨（含书架删书与防误翻页） | iOS 9 原生 (Reader / Shelf / Gloss / DictUI / Vocab / Inbox / Media) | 融合（历史+新增） | `OPEN` |
| [T07](./T07-P2-srs-review-and-speech-enhancement.md) | **P2** | 离线间隔重复（SRS）复习调度与语音朗读增强 | iOS 9 原生 (`WDStorage.m`, `WDVocabViewController.m`, `WDOfflineSpeech.m`) | 本次独立 Review 新增 | `OPEN` |
| [T08](./T08-P2-ci-supply-chain-pinning.md) | **P2** | CI Workflow 第三方 Action 版本 SHA 固定对齐 | CI (`.github/workflows/ci.yml`, `nightly_smoke.yml`) | 历史 Review 验证 | `DONE` |

## 全局硬约束（所有工单必须遵守）

1. **iOS 9.0 兼容红线**：`ios9-native` 严禁引入任何 iOS 10+ API（需通过 `node scripts/smoke-guard.mjs` 与 `node scripts/audit-ios9-deb.mjs --source-only`）。
2. **零第三方依赖**：`ios9-native` 仅允许链接系统 `Foundation / UIKit / CoreGraphics / ImageIO / AVFoundation / QuartzCore` 与 `libsqlite3 / libz`。
3. **跨端协议向后兼容**：不得破坏 `WDCT` / `WDDI` / `WDST` 的 `user_version = 1` 与 JSON v1/v2 校验及合并契约。
4. **隐私与数据安全**：严禁修改或覆盖 `dist-ipad/WordDrizzle.html` 基线；严禁提交任何个人书库、词典或 SDK。
