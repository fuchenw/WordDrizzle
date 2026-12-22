# N05 [P1]：废弃跨端同步 JSON v1 兼容，全仓仅保留 JSON v2

- **优先级**：P1（大幅简化跨端同步代码与设置页冗余选项，降低维护负担）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/WDExchange.h/.m`、`ios9-native/Sources/WDSettingsExchange.m`、`ios9-native/Sources/WDStorage.h/.m`、`services/nativeSync.ts`、`services/__tests__/nativeSync.test.ts`、`docs/specs/cross-platform-schema-v1.md`（及 `docs/ARCHITECTURE.md`）

## 1. 现状与清理范围

目前 iOS 9 原生端与 TypeScript 服务同时维护了 JSON v1 与 v2 两套逻辑：
- `WDSettingsExchange.m`：设置页保留了「导出旧版兼容副本 · JSON v1」按钮与确认框，导入文案也标注 `JSON v1 / v2`。
- `WDExchange.h/.m`：存在 `exportVersion:` 分支、`BOOL v2` 条件校验与 v1→v2 降级/升级分支。
- `WDStorage.h/.m`：同时保留了 `stateSnapshotWithError:`（v1 投影）与 `stateSnapshotV2WithError:`（v2 完整投影），以及 `WDStateTables(BOOL v2)` / `WDStateFields(..., BOOL v2)` / `applyState:` 里的 `BOOL v2` 双路径。
- `services/nativeSync.ts`：包含 `NativeSyncV1`、`convertNativeSync(doc, 1)`、`upgrade()` 及 v1+v1 合并分支。

> **重要边界**：本工单**仅移除 JSON 交换格式的 v1 兼容**；SQLite 文件头 `PRAGMA user_version = 1`、表名与 `book_id` 哈希前缀 `worddrizzle.epub-text.v1\n` **保持不变**，不影响现有书库、词典库与本地 `user_state.sqlite`。

## 2. 改造方案

1. **iOS 9 原生 UI（`WDSettingsExchange.m`）**：
   - 移除 `WDSyncExportV1` 枚举与「导出旧版兼容副本 · JSON v1」按钮；
   - 按钮文案精简为：「导出学习记录 · JSON v2」、「导入学习记录 · JSON v2」、「导出生词 · CSV」、「导入词书 · wordbook.yaml」；
   - `chooseCSVScope` 改用单一快照接口（或直接调用 `vocabularyWithError:`，无需读全库快照）。
2. **iOS 9 交换与存储层（`WDExchange.h/.m`、`WDStorage.h/.m`）**：
   - `WDExchange` 仅保留 `exportWithError:`（固定输出 `format_version: 2`）；`importWithError:` 严格要求 `format_version == 2`，拒绝 `format_version == 1` 并给出清晰中文提示（`仅支持 WordDrizzle JSON v2 格式，不再兼容旧版 v1。`）；
   - `WDStorage` 合并 `stateSnapshotWithError:` 与 `stateSnapshotV2WithError:` 为单一完整快照实现，移除 `WDStateTables(BOOL v2)` / `WDStateFields(..., BOOL v2)` 中的 v1 投影死分支（仍保留首次打开旧本地 `user_state.sqlite` 时的自动补表迁移逻辑，避免本地旧设备升级 App 丢数据）。
3. **TypeScript 同步库与单测（`services/nativeSync.ts`、`services/__tests__/nativeSync.test.ts`）**：
   - 移除 `NativeSyncV1`、`convertNativeSync` 与 v1 合并/降级逻辑；`validateNativeSync` / `parseNativeSync` 仅接受 `format_version === 2`；
   - 更新 `services/__tests__/nativeSync.test.ts`，移除 v1 兼容用例并新增“明确拒绝 `format_version: 1`”断言用例。

## 3. 验收标准

- [ ] 设置页不再出现 JSON v1 导出选项；导入 `format_version: 1` 文件被明确拒绝且不改写本地数据库。
- [ ] 原生端本地已有 `user_state.sqlite` 升级打开完全无损。
- [ ] `npm run typecheck`、`npm test`、`npm run test:sqlite`、`smoke-guard.mjs`、`audit-ios9-deb.mjs --source-only` 全部通过。
