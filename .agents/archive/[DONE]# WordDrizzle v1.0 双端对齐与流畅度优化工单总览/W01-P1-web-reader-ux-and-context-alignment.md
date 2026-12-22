# W01 [P1]：PC Web 阅读体验对齐（3 主题、查词字号、撤译文、书签与例句/任意短语入库）

- **优先级**：P1（将 iOS 9 已验证的高频阅读体验完整对齐到 PC Web）
- **目标分支**：`main`
- **前置依赖**：`S02`、`S03`
- **状态**：TODO
- **目标文件**：`types.ts`、`constants.ts`、`services/settings.ts`、`services/readerStyles.ts`、`services/textProcessor.ts`、`services/selection.ts`、`services/db.ts`、`components/Reader.tsx`、`components/Settings.tsx`、`services/__tests__/core.test.ts`

## 1. 需对齐的功能点与现有缺陷

1. **阅读主题（3 套）**：Web 端目前仅纯白背景，缺少 iPad 端的**护眼纸张（Paper）**、**纯白（Pure White）**、**夜间（Night）**三套主题，且 EPUB iframe 内部字体颜色与背景需与外壳、查词卡联动。
2. **查词卡字号调节**：对齐 iPad N01，查词弹出卡支持 `A-` / `A+` 调节释义字号并持久化至 `settings.lookupFontSize`（12–24px，默认 16px）。
3. **按评级自动撤译文（`glossHideMode`）**：对齐 iPad N07，当前 `textProcessor.ts` L91 写死仅 `w`/`i` 隐藏行间译文，需支持 3 档：`0`（仅 `w/i`）、`1`（`5/w/i`，默认推荐）、`2`（`3–5/w/i`），撤译文时保留底色与点击详查。
4. **本地书签**：对齐 iPad 书签能力，基于 `S02` 新增的 `db.bookmarks` 在阅读器顶栏提供一键加/删书签与书签抽屉跳转（记录 CFI、章节摘要、备注与时间）。
5. **例句提取跨块缺空格 Bug**：`services/textProcessor.ts` L41–60 与 `services/selection.ts` L21–39 直接拼接 `TreeWalker` 文本节点，跨越 `<h1>`/`<p>`/`<br>`/`<div>` 块边界时不补空格，偶发产生 `MorningThe dogs...`。
6. **多例句去重拼接（对齐 iPad N07）**：当前 `syncWordVocabStatus` 用新例句覆盖旧例句，需改为同词最多保留 **3 条**不重复例句，以 ` | ` 拼接（限制总长度 ≤ 600 字符），且仅改评级无新例句时不清空原例句。
7. **任意长度自由划词短语入生词本**：确认 Web 端拖选任意长度文本（不设 5 词硬上限，自动复制到剪贴板）在评级后：写入 `db.annotations`（本页 CFI 高亮）**同时**规范化写入 `db.vocab`（含 `rating`、`bookTitle`、`contextSentence`、`updatedAt`）与 `settings.knownWords`，从而自然出现在生词本、Anki CSV 与 JSON v2 同步中。

## 2. 改造方案

1. **设置项扩展（`types.ts` / `constants.ts` / `services/settings.ts`）**：
   - 新增 `readerTheme: 'paper' | 'white' | 'night'`（默认 `'white'` 或 `'paper'`）；
   - 新增 `lookupFontSize: number`（默认 `16`，夹紧在 `[12, 24]`）；
   - 新增 `glossHideMode: 0 | 1 | 2`（默认 `1`）；
   - 在 `Settings.tsx` 与 `Reader.tsx` 外观浮层同步提供即时切换。
2. **主题注入（`services/readerStyles.ts`）**：
   - 根据 `readerTheme` 注入 iframe 样式变量（Paper: 背景 `#F6F1E7` / 文字 `#2C261F`；White: `#FFFFFF` / `#111827`；Night: `#151B23` / `#E2E8F0`，同步适配链接色与夜间高亮透明度）；
   - `Reader.tsx` 外壳顶栏、底部页码、查词弹窗与书签抽屉同步应用主题色。
3. **撤译文逻辑（`services/textProcessor.ts`）**：
   - `applyWordDecoration` 新增 `glossHideMode` 参数：当 `glossHideMode === 1 && status === '5'` 或 `glossHideMode === 2 && (status === '3' || status === '4' || status === '5')` 时移除 `.dialect-rt`，但保持 `.known-*` 背景高亮类不变。
4. **例句提取与多例句拼接**：
   - 在 `extractSentenceContext` / `extractSelectionContext` 遍历 `TreeWalker` 时，检测相邻文本节点是否跨块级元素（`p, div, h1-h6, li, blockquote, br, tr`），跨块时自动补单空格，彻底消除 `MorningThe` 粘连；
   - 抽出纯函数 `mergeContextSentences(existing, incoming, maxCount = 3, maxLength = 600)`，按 ` | ` 拆分、大小写/空白归一化去重、新句置前或追加并截断超长。
5. **书签与任意短语入库**：
   - `Reader.tsx` 顶栏新增书签按钮与轻量侧边/弹出列表，支持添加当前 CFI 书签（默认摘取当前视口前 40 字作标题）、编辑备注、点击跳转与删除；
   - `Reader.tsx` 划词短语取消过严长度截断（仅清理首尾空白与控制字符，合理上限如 500 字符防止整章误拖），点击评级时写入 `db.vocab`（带 `book.title`）和 `db.vocabEvents`，并递增单次点击查词时的 `lookupCount`。

## 3. 验收标准

- [ ] 纸张 / 纯白 / 夜间 3 套主题在阅读器顶栏、EPUB 正文、查词卡间即时无缝切换且刷新持久化。
- [ ] 切换 `glossHideMode`（`w/i`、`5/w/i`、`3–5/w/i`）后，对应级别行间译文即时隐藏/恢复，底色与点击查词正常。
- [ ] 跨 `<h1>`+`<p>` 块提取例句单测无粘连；同词多次不同例句保存后按 ` | ` 去重拼接最多 3 条。
- [ ] 自由拖选任意长度短语自动复制、标级后同时高亮且进入 `db.vocab`（带来源书名），导出 JSON v2 可见。
- [ ] 书签可增删改备注并准确跳回原 CFI 位置。
- [ ] `typecheck`、`npm test`、`npm run build`、`npm run test:browser` 全部通过。
