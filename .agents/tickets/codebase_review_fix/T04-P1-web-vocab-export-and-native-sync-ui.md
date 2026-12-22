# T04 [P1]：PC Web 端生词导出修复、词书/StarDict 边界加固与 JSON v2 同步 UI 接入

- **优先级**：P1（修复 Web 端功能断链并打通 PC ↔ iPad 图形化同步闭环）
- **状态**：OPEN
- **目标文件**：`components/Reader.tsx`、`components/Settings.tsx`、`services/db.ts`、`services/wordbook.ts`、`services/stardict.ts`、`services/__tests__/core.test.ts`

## 1. 问题描述与源码依据

1. **Web 端阅读器「导出本书生词」功能实际为空转**（`components/Reader.tsx` L306–309, L695–716）：
   - 用户点词或按 `1–5/w/i` 评级时仅调用 `setWordStatus(word, status)` 写入 `settings.knownWords`，**从未向 `db.vocab` 写入词条与原句上下文**。
   - 点击顶部导出按钮触发 `handleExportBookVocab` → `getLearningWordsByBook(book.id)` 查询 `db.vocab`，结果始终为空数组，永远弹出 `No words to export for this book.`。
2. **PC Web 端尚未提供 JSON v1/v2 同步 UI 入口**（`components/Settings.tsx`、`services/nativeSync.ts`）：
   - `services/nativeSync.ts` 已完整实现并单测通过，但 `Settings.tsx` 只有 YAML/JSON 词书导入导出，用户目前不得不手写 PowerShell/Node 合并脚本。
3. **`services/wordbook.ts` 存在原型键冲突与 YAML 语法边界缺陷**（L24, L92, L120, L158）：
   - 解析容器使用 `{}` 而非 `Object.create(null)`，遇到英文常见词 `constructor`、`toString`、`valueOf` 时可能与 `Object.prototype` 冲突。
   - L120 `trimmed.startsWith('words:')` 会将顶层词条 `words: 3` 误识别为 `words:` 块头并丢弃该词条。
   - `formatWordbookYaml` 未对含 `:`、`#` 或首尾空白的词条键加引号，导出后再导入会截断。
4. **`services/stardict.ts` 缺少全量缓存边界检查**（L136）：
   - `new Uint8Array(cache.fullDictionary, offset, size)` 未提前校验 `offset + size <= cache.fullDictionary.byteLength`，损坏索引会抛出未归一化 `RangeError`。

## 2. 改造方案

1. **打通 Web 端生词上下文记录与导出**：
   - 在 `Reader.tsx` 的 `updateKnownWordStatus` / `handleSetKnownStatus` 中，对评级 `1–4`（学习中）同步调用 `addWordToLearning` 写入 `db.vocab`（记录 `bookId`、`contextSentence`、词典简释与等级）；标为 `5/w/i` 时更新对应 `db.vocab` 状态（如 `Known`/`Ignored`），确保「导出本书生词」真实可用。
2. **在 `Settings.tsx` 接入 `nativeSync.ts` 图形化同步**：
   - 在 Settings 页面新增 **Cross-Device Sync (JSON v2)** 卡片：
     - **Export Sync JSON (v2)**：将 Web 端 `knownWords` + `db.vocab` 上下文组装为规范 `NativeSyncV2`（`source_platform: 'web'`）并下载 `worddrizzle-web-sync-YYYY-MM-DD.json`；
     - **Merge Import JSON (v1/v2)**：上传 iPad 导出的 `export-*.json`，调用 `parseNativeSync` + `mergeNativeSync` 预览新增/冲突统计，先触发本地自动下载只读备份快照，再将合并后的 `vocab` 同步回 `settings.knownWords` 与 `db.vocab`。
3. **加固 `services/wordbook.ts` 与 `services/stardict.ts`**：
   - `wordbook.ts` 全部中间 map 改用 `Object.create(null)`；判断 `words:` 块头改为严格匹配 `trimmed === 'words:'`（或后跟注释）；`formatWordbookYaml` 对含特殊字符的键进行安全引号包裹；
   - `stardict.ts` 在切片 `fullDictionary` 前校验 `offset >= 0 && size >= 0 && offset + size <= cache.fullDictionary.byteLength`。
4. **补充单元测试**：
   - 在 `services/__tests__/core.test.ts` 覆盖 `constructor` / `toString` / 顶层 `words: 3` / 含冒号短语 YAML 往返测试，以及 StarDict 越界偏移防御测试。

## 3. 验收标准

- [ ] Web 端在阅读器中标记 `1–4` 级生词后，点击「Export this book's vocabulary」可正确下载包含单词、释义、原句语境的 CSV。
- [ ] `Settings.tsx` 支持一键导出/备份合并导入 JSON v1/v2 同步文件，并与 `services/nativeSync.ts` 校验规则完全一致。
- [ ] `npm run typecheck`、`npm test`、`npm run test:sqlite`、`npm run build` 全部通过。
