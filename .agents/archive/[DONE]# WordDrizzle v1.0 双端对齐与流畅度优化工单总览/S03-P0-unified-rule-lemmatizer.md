# S03 [P0]：双端统一轻量规则词形还原引擎（修 `based→bas` & Web 移除 `compromise`）

- **优先级**：P0（统一双端 `word_key` 并同步消除 Web 端最大分词性能瓶颈）
- **目标分支**：`ios9-native`（修复候选顺序与词频优选）+ `main`（落地同源 TS 引擎并移除 `compromise`）
- **前置依赖**：`S01`
- **状态**：TODO
- **目标文件**：
  - iOS 9 (`ios9-native`)：`ios9-native/Sources/WDStorage.m`
  - PC Web (`main`)：`services/lemmatizer.ts`（新）、`services/textProcessor.ts`、`services/selection.ts`、`package.json`、`services/__tests__/lemmatizer.test.ts`（新）、`services/__tests__/core.test.ts`

## 1. 根因分析与设计目标

1. **iOS 9 现有缺陷（`WDStorage.m` L1091–1103 `WDAddSuffixStemCandidates`）**：
   - 对 `-ed` / `-ing` / `-er` / `-est` 派生词，代码按 `[stem, stem + "e", dedup]` 顺序追加候选词。当大词典收录了 `.bas`（BASIC 扩展名）、`us`（we 的宾格）、`car`、`hat`、`hop`、`not`、`rat` 等冷门或无关短词时，首命中即停导致严重误还原：
     - `based` → 截 `-ed` 得 `bas` → 命中 `.bas` 而非 `base`；
     - `using` → 截 `-ing` 得 `us` → 命中 `us` 而非 `use`；
     - `caring` → `car`（应为 `care`）、`hated` → `hat`（应为 `hate`）、`noted` → `not`（应为 `note`）、`rated` → `rat`（应为 `rate`）、`hoping` → `hop`（应为 `hope`）。
2. **PC Web 现有缺陷（`services/textProcessor.ts`）**：
   - 依赖重量级 `compromise` NLP 库，开书/切章全量分词慢，且无上下文猜测结果与 iOS 9 词典回退落库的 `word_key` 经常不一致。
3. **统一目标**：双端使用**完全一致的不规则变化表 + 规则后缀生成 + 词频/词典优选策略**，使同一英文屈折词在 PC Web 与 iOS 9 产出 100% 相同的 `word_key`。

## 2. 改造方案

### 2.1 修复后缀候选顺序与消歧策略（双端严格同步）
1. **双写辅音先判**：若去后缀后的 `stem` 以双写辅音结尾（如 `stopped` → `stopp`、`running` → `runn`、`bigger` → `bigg`），优先生成去重后的单辅音 `stop`/`run`/`big` 排在 `stem` 之前（跳过 `-ss`/`-ll`/`-ff`/`-zz` 这类常见合法双写尾，如 `passed→pass`、`called→call`、`stuffed→stuff`）。
2. **开音节去 `e` 还原优先于非成词裸干**：
   - 对于 `-ed` / `-ing` / `-er` / `-est`，若 `stem` 属于“单辅音结尾且倒数第二位为单元音”的短开音节形态（例如 `bas`、`us`、`car`、`hat`、`not`、`rat`、`hop`、`mak`、`tak`、`liv`、`lov`、`mov`、`sav`、`shar`、`bak`、`fak`、`lin`、`tim`、`nam`、`plac`、`fac`、`forc` 等，满足 `stem.length >= 2`、末尾单辅音且不以 `w/x/y` 结尾、前一位为单元音 `a/e/i/o/u`），将 `stem + "e"` 排在裸 `stem` **之前**（因为真正闭音节短元音词加 `-ed/-ing` 英语正字法必双写末尾辅音，如 `hopped/hopping`、`hated` vs `hatted`、`caring` vs `carring`、`rated` vs `ratted`）。
   - **边界特例保护**（防止误补 `e`）：对以 `-c`/`-g`/`-v`/`-z` 等必须补 `e` 的直接优先 `stem + "e"`；对已知闭音节非双写例外（如多音节非重读结尾 `visited/visiting`、`opened/opening`、`listened/listening`、`happened`、`offered`、`entered`、`covered`、`developed`、`limited`、`focused`、`benefited`、`edited`），由于 `visite`/`opene`/`listene`/`limite` 不在词典/词频表中，查词典/词频验证会自动跳过 `stem + "e"` 并准确落到 `visit`/`open`/`listen`/`limit`！
   - **词频加权消歧**（可选增强）：在多个后缀候选均命中词典时，若两者都不在精确词头，优先选择**有词频排名且更常用（`freq_rank` 更小）**的候选，避免冷门缩写（如 `bas`、`us` 以外的生僻词）抢占常用词根。
3. **保留原词精确命中优先**：若词典/词书里原词本身就有独立词条（如 `building`、`interesting`、`united`、`limited`、`morning`、`feeling`），查词优先精确命中；保存 `word_key` 时沿用既有规则（优先取词典 `lemma` 或校验通过的规范原形）。

### 2.2 PC Web 落地 `services/lemmatizer.ts` 并移除 `compromise`
- 将 `WDStorage.m` 的约 230 条不规则动词/复数/比较级表与上述修正后的后缀候选生成器完整移植为纯 TypeScript 模块 `services/lemmatizer.ts`（零第三方依赖，导出 `generateHeadwordCandidates(word)` 与 `resolveLemma(word, dictionary, knownWords)`）。
- 在 `services/textProcessor.ts` 中：
  - `getLemma(text, dictionary?, knownWords?)` 改走 `lemmatizer.ts`（保留 20,000 条上限 LRU 缓存）；
  - 若 `knownWords` 已有原词或候选词，直接命中；否则按 `dictionary`（COCA 词频表）校验候选，命中高频词根后返回，未命中则返回原词小写。
- 在 `package.json` 中移除 `compromise` 依赖（执行 `npm install` 同步更新 `package-lock.json`）。

### 2.3 双端共用黄金词表测试集
- 新增 `services/__tests__/lemmatizer.test.ts`，覆盖不少于 60 组高危测试词（包括 `based→base`、`using→use`、`caring→care`、`hated→hate`、`noted→note`、`rated→rate`、`hoping→hope`、`hopped→hop`、`limited→limit`、`visited→visit`、`opened→open`、`passed→pass`、`called→call`、`studies→study`、`dying→die`、`leaves→leaf`、`children→child`、`went→go`、`better→good`、`analyses→analysis`、`boxes→box` 等）。
- 在 `ios9-native` 的测试校验中核对同一批高危词在 `WDHeadwords` 下的候选顺序。

## 3. 验收标准

- [ ] iOS 9 端 `based` 稳定命中 `base`（不再误存 `bas`），`using→use`、`caring→care`、`hated→hate`、`limited→limit`、`hopped→hop`、`passed→pass` 全部正确。
- [ ] PC Web 彻底移除 `compromise`，`package.json` 不再包含 `compromise`，构建产物体积显著下降。
- [ ] 60+ 黄金词表单元测试 100% 通过，双端候选顺序与落库 `word_key` 一致。
- [ ] 双端回归全绿（Web: `typecheck`/`test`/`build`/`test:browser`；iOS 9: `smoke-guard.mjs`/`audit-ios9-deb.mjs --source-only`）。
