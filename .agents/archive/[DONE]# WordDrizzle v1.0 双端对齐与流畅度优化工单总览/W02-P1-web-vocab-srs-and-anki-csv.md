# W02 [P1]：PC Web 独立生词本、离线 SRS 复习与 7 列增量 Anki CSV

- **优先级**：P1（补齐 PC Web 核心复习与 Anki 导出闭环）
- **目标分支**：`main`
- **前置依赖**：`S02`
- **状态**：TODO
- **目标文件**：`App.tsx`、`components/Vocab.tsx`（新）、`services/srs.ts`（新）、`services/export.ts`、`services/db.ts`、`components/Reader.tsx`、`components/Settings.tsx`、`services/__tests__/srs.test.ts`（新）

## 1. 需求背景与源码现状

1. PC Web 目前没有独立的生词本与复习页面，仅在 `Settings.tsx` 显示词书总数。
2. `services/export.ts` 当前仅支持 4 列基础 CSV（`Word,Translation,Context,Date`），且存在两处缺陷：
   - 仅对 `contextSentence` 做了 `escapeCsv`，`word.word`（含逗号的任意长度短语）和 `word.translation` 含英文逗号时会导致 CSV 错列；
   - 缺少 UTF-8 BOM（`﻿`），Windows Excel 直接打开中文乱码；
   - 无筛选条件、无增量时间戳记忆、无来源书名列。

## 2. 改造方案

### 2.1 离线 SRS 调度纯函数模块（`services/srs.ts`，与 iOS 9 完全一致）
- 严格复刻 `WDStorage.m` L2513–2545 算法：
  - 基础间隔：`rating === '1'` → `12h`（43200s），`'2'` → `2d`（172800s），`'3'` → `6d`（518400s），`'4'` → `15d`（1296000s）；`'5' / 'w' / 'i'` 不参与复习（返回 `0`）；
  - 顽固词减半：当 `lookupCount >= 3` 时，`interval *= 0.5`；
  - 逾期判定：`overdueSec = nowSec - (updatedAtMs / 1000 + interval)`，`overdueSec >= 0` 即为「待复习」；按逾期时长降序优先展示。

### 2.2 独立生词本与复习页（`components/Vocab.tsx` + `App.tsx`）
- 在 `App.tsx` 顶栏新增 `Vocab` 标签页（使用 `React.lazy` 懒加载，显示当前待复习数量徽章）。
- **列表与筛选能力**：
  - 实时搜索（匹配 `word`、`translation`、`contextSentence`、`bookTitle`，单词搜索支持走 `S03` 词形候选匹配）；
  - 评级筛选（全部 / `1` / `2` / `3` / `4` / `5` / `w` / `i`）与快捷标签（`待复习`、`顽固词 (查词≥2)`、`短语`）；
  - 排序：按更新时间 / 查词次数 / 逾期程度（待复习模式默认逾期优先）；
  - 卡片信息：词条/短语、评级徽章、查词次数、来源书名（`bookTitle`）、简要释义、原句（多例句 ` | ` 折叠/展开）、SRS 状态文案（如「待复习」「已逾期 X 小时/天」）。
- **自测模式（Flashcard / 遮罩复习）**：
  - 一键切入「自测模式」，默认遮盖释义与例句，点击/按空格显示答案，直接点按或键盘 `1–5/w/i` 改评；
  - 改评后写入 `db.vocab`（更新 `rating`、`updatedAt`）、同步 `settings.knownWords` 并记录 `db.vocabEvents`，若在「待复习」视图下自动移出当前待复习队列。

### 2.3 7 列 Anki 友好 CSV 与增量导出（`services/export.ts` + `Vocab.tsx` / `Reader.tsx`）
- 统一对齐 iOS 9 `WDExchange.m` L737 格式：
  - 首字节带 UTF-8 BOM `﻿`，行尾 `
`；
  - 列头固定为：`Word,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt`；
  - **所有 7 列全部经过标准 RFC 4180 `escapeCsv` 转义**（含双引号翻倍、逗号/换行/CR 均包裹双引号），防任意长度短语或释义错列；
  - `UpdatedAt` 输出规范 ISO/本地可读时间戳；`BookTitle` 优先取 `vocab.bookTitle`，缺失时回退本地 `books` 表。
- **筛选与增量导出**：
  - 在生词本页提供导出面板，支持自由组合勾选：「仅学习中（1–4 级）」、「仅顽固词（查词 ≥ 2）」、「仅上次导出后新增/变动（增量）」；
  - 增量基准时间戳持久化至 `settings.lastCsvExportAt`（仅当用户触发增量或全量导出成功下载后更新）；
  - 阅读器内「导出本书生词」复用同一套 7 列规范格式。

## 3. 验收标准

- [ ] `services/srs.ts` 单元测试覆盖 1–4 级、5/w/i、`lookupCount = 2` vs `3` 减半、`updatedAt = 0` 与边界时间戳，与 iOS 9 `WDStorage` 数值完全一致。
- [ ] CSV 导出单测验证 UTF-8 BOM、7 列头、含逗号/引号/换行的任意长度短语与多例句零错列、筛选组合及增量导出时间戳推进。
- [ ] 生词本页支持搜索、按评级/待复习/顽固词筛选、自测模式改评实时更新统计并同步 `knownWords`。
- [ ] `typecheck`、`npm test`、`npm run build`、`npm run test:browser` 全绿。
