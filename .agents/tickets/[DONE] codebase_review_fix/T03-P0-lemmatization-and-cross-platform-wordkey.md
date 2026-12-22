# T03 [P0]：补齐原生端词形还原并统一跨端词键匹配（消除同词多形态重复标记）

- **优先级**：P0（核心英语学习体验与 PC ↔ iPad 词书互通关键痛点）
- **状态**：DONE
- **目标文件**：`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDReaderViewController.m`、`ios9-native/Sources/WDVocabViewController.m`（可选同步评估 `scripts/prepare-native-db.mjs`）

## 1. 问题描述与源码依据

1. **原生端不规则词形覆盖极窄**（`WDStorage.m` L527–556）：
   - `WDHeadwords()` 仅硬编码了 12 个不规则词（`went/gone/was/were/had/did/children/mice/men/women/feet/teeth`），且仅处理 `-s/-es/-ies/-ed/-ing/'s` 后缀。
   - 大量高频不规则动词、复数与比较级/最高级（如 `bought/thought/brought/caught/taught/took/taken/wrote/written/knew/known/felt/held/kept/leaves→leaf/wolves→wolf/better/best/larger/largest`）无法还原查词或匹配词频。
2. **双端词书键策略割裂导致体验断层**：
   - **PC Web 端**（`services/textProcessor.ts`、`services/wordbook.ts`）：通过 `compromise` 将所有单词归一化为 **lemma 原形** 存储与匹配（如 `abandoned` 映射到 `abandon`）。
   - **iOS 9 原生端**（`WDReaderViewController.m`、`WDStorage.m` L1835）：`ratingForWord:` 仅按原文小写精确查 `vocab.word_key`，不回退原形/词元！
   - **直接后果**：
     - PC 端导入的 `wordbook.yaml`（存的是原形 `abandon: 5`）同步到 iPad 后，正文中的 `abandoned` / `abandoning` / `abandons` 既不会应用已掌握高亮，也不会隐藏行间释义；
     - 用户在 iPad 阅读时，同一个词的 4 种时态/单复数形态需要分别点开标记 4 次，生词本充斥重复形态。

## 2. 改造方案

### 方案要点（不破坏 JSON v1/v2 契约与现有已存数据）

1. **扩充静态离线词形还原表（零第三方依赖）**：
   - 在 `WDStorage.m`（或抽离到内部辅助逻辑，注意同步登记 `Makefile` / `smoke-guard.mjs` / `audit-ios9-deb.mjs` 如新增文件）内置完整的英文高频不规则动词（约 180 组常见过去式/过去分词）、不规则名词复数（约 50 组）、以及规则后缀推导（补齐 `-ves → -f/-fe`、`-er/-est` 形容词比较级/最高级与双写辅音还原）。
2. **读取与装饰支持“原文优先 + 词元回退”**：
   - `ratingForWord:` 查询顺序：优先精确命中 `word_key`（保留用户对特定形态或短语的显式覆盖）；若未命中且为单词（不含空格），依次尝试词典返回的 `lemma` 字段与 `WDHeadwords(key)` 候选原形；
   - `estimateBookID:` 抽样生词率计算复用同一回退逻辑，避免原形已标 `5/w/i` 的词仍把其变体计为生词。
3. **标记入库支持原形归并（可选偏好或默认对齐原形）**：
   - 点词查词卡展示 `原文 → 原形`（代码已在 `WDReaderViewController.m` 支持 `showLemma` 展示）；
   - 当词典给出规范 `lemma`（且为单词非短语）时，默认按 `lemma` 写入 `vocab.word_key`（或在查词卡/设置页提供“按原形保存 / 仅标记当前词形”开关，默认按原形以与 PC Web 端保持 100% 一致）；保留原文语境句与精确 `char_offset`。

## 3. 边界条件与约束

- **短语（包含空格）严禁做单词后缀剥离或词元回退**，保持原短语键精确匹配。
- **避免误还原**：对本身就是独立高频词的 `-ed/-ing/-er` 词（如 `building`、`morning`、`interesting`、`better`、`water`、`letter`），必须坚持**词典精确词头优先**，仅在精确词头未命中评级时再回退原形（且若词典记录了该词独立 `lemma`，优先信任词典 `lemma`）。
- 严禁修改 SQLite `vocab` 表结构或 JSON v1/v2 格式。
- 若新增 `.h/.m` 源码文件，必须同步更新 `ios9-native/Makefile`、`scripts/smoke-guard.mjs` 与 `scripts/audit-ios9-deb.mjs`。

## 4. 验收标准

- [ ] `WDHeadwords` 覆盖高频不规则动词、不规则复数与 `-ves/-er/-est` 规则变化。
- [ ] 在 `user_state.sqlite` 中仅存在 `abandon: 5` 时，原生端阅读正文中的 `abandoned`、`abandoning`、`abandons` 均正确识别为已掌握状态（隐藏译文、应用对应样式）。
- [ ] 短语高亮与短语评级不受单词词形回退影响。
- [ ] 通过 `smoke-guard.mjs`、`audit-ios9-deb.mjs --source-only` 与云端编译审计。
