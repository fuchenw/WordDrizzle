# S02 [P0]：JSON v2 扩展 `book_title` 与 PC Web Dexie v4 全量学习底座

- **优先级**：P0（跨端同步来源书名与 PC Web 生词本/统计/书签的统一数据底座）
- **目标分支**：`main`（Web 端）+ `ios9-native`（原生端协议与 SQLite 增量加列）
- **前置依赖**：`S01`
- **状态**：TODO
- **目标文件**：
  - PC Web (`main`)：`types.ts`、`services/db.ts`、`services/nativeSync.ts`、`components/Settings.tsx`、`services/__tests__/core.test.ts`、`services/__tests__/nativeSync.test.ts`
  - iOS 9 (`ios9-native`)：`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDExchange.m`、`docs/specs/cross-platform-schema-v1.md`、`services/nativeSync.ts`、`services/__tests__/nativeSync.test.ts`

## 1. 需求背景与源码现状

1. **跨端不同步书籍和阅读进度，只同步生词本和学习记录，且生词需要保留来源书名**：
   - 当前 JSON v2 的 `vocab` 行只有 `book_id`（64 位 SHA-256），没有 `book_title`。一旦生词导入到没有该书的另一端，书名会丢失或退化为 8 位哈希前缀（`WDExchange.m` L750）。
2. **PC Web 当前 Dexie v3 表结构无法承载完整 JSON v2 学习记录**：
   - `db.vocab` 缺少显式 `rating`（`5` 与 `w` 混用 `WordStatus.Known`）、`lookupCount`、`updatedAt`、`bookTitle`；
   - 缺少 `vocabEvents`、`readingSessions`、`bookmarks` 表；
   - `Settings.tsx` 导出时硬编码 `lookup_count: 0`、导入 `applyNativeSyncVocab` 时丢弃 `lookup_count`、`vocab_events`、`reading_sessions`。

## 2. 改造方案

### 2.1 JSON v2 协议向后兼容扩展（双端一致）
- 在 `vocab` 行中增加可选字段 `book_title?: string | null`（wire 上省略时校验归一化为 `null`；存在时须为合法无 NUL/无孤立代理对 Unicode 文本或 `null`，导出时按确定性字段顺序输出）。
- **合并规则**：
  - 按 `updated_at` 胜出逻辑走常规行合并；若胜出方 `book_title` 为 `null` 而另一方非空，保留非空 `book_title`（避免改评或旧版导出把已有书名刷空）；
  - `lookup_count` 仍保持 `max(local, incoming)` 单调取大；
  - 依然严格拒绝 JSON v1，仅保留 `format_version: 2`。
- **不强绑 `book_id`**：PC Web 导出时 `book_id`/`chapter_index`/`char_offset` 允许为 `null`（同时写入 `book_title`）；`reading_progress` 在 Web 端固定导出 `[]`，导入时不覆盖本地进度也不报错。

### 2.2 iOS 9 原生端增量加列（`WDStorage.m` / `WDExchange.m`）
- 在 `WDPrepareState` 中增量迁移 `ALTER TABLE vocab ADD COLUMN book_title TEXT;`（保持 `PRAGMA user_version = 1`，只读模式兼容未迁移旧库）。
- `WDEditRating` 在阅读器标词时写入当前书名（若已有非空 `book_title` 且本次传入为空，不覆盖清空）。
- `WDExchange.m`：
  - `vocab` 校验接受可选 `book_title`（7/8/9 字段按可选键校验）；
  - CSV 导出（L745–752）优先取 `row[@