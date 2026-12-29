# 16 · Web 原句优先复习

基线 e074ce2。生词本新增默认关闭的 Original sentence first 开关，仅在主动开启 Self-test 时使用；原有词卡/评级/过滤/搜索、语料卡片与导出入口保留。原句必须为对应规范 term 的活跃句，确认含目标词或合理英文原形（短语有边界）；收藏优先，再按时间、ID 确定顺序。显示真实原句与来源，源为空标 Not recorded；无符合条件的句或删除后仅显示词卡，绝不猜造原文。揭晓时用已存释义或可读的本地词典，未命中明确提示。无需原书或本机 CFI。

只在显式揭晓后显示该模式的评级控件，跳过/揭晓均不写数据库。一次评分调用已有原子 syncWordVocabStatus(kind=review, no context)，即使当前评级相同也产生一个新的真实事件；同步 ref 锁、单卡完成集和双击 detail 防止快速重复提交，完成后移入已复习集合，失败可重试。没有修改既有 V3 统计/评级存储、Reader、native 或协议。修复真实交互缺陷：加载原句元数据期间 Space 也禁止焦点 End quiz 按钮的默认退出；ready 后才揭晓。

## 云端结果

- Node 24.24.0；npm --prefix web test：116/116（新增 2 项目标/原形、短语边界、长句、收藏/最新/无源/错 term/tombstone 的选择测试）。类型检查、生产构建通过。
- 生产预览 + BROWSER_CHANNEL=bundled npm run test:review：实际 V3 文件导入无书数据库；旧模式默认、原句/真实来源/短语/词卡与无源，揭晓前按评分键无记录、真实本地词典释义、跳过与仅揭晓无事件；同评级真实鼠标双击产生恰好一个 review；删除句不复活。重开后 SRS 由 Due 变 Scheduled；通过真实 Settings 文件下载并解析 canonical V3，严格与导入文档对照，唯一差异是一条同评级 review（真实 ID/时间，别的全部一致）。
- Vite dev + WD_REVIEW_LOADING_PROBE=1 npm run test:review：利用实际 IndexedDB 元数据读取后延迟一次结果的方式制造 1.8 秒 loading，不替换实际数据，不绕过 UI；在真实 Loading 原句状态按 Space 不退出、不显示释义；ready 后主动揭晓、同评级双击/严格导出等完整专测也通过。Dev-only probe 不进入发布代码。
- 14 真实 Chromium corpus regression PASS；旧完整 test:browser PASS（EPUB/书签/短语/CSV/Stats/交换/备份/大书 hover）；11 test-v3-exchange-browser.mjs 使用其原 Vite dev 模式实际导入/取消/拒绝/重开/重复/逆序和下载 PASS；13 test-roundtrip13.mjs NEW_SYNTHETIC_OUTPUT_DIRECTORY 同样使用 dev，实际 Web 迁移/no-book review/Reader/活动/下载/备份失败重试/预期 iOS 文件进口 PASS。13 的 native 执行仍待真实设备，不冒充验收。测试均为合成隔离 Chromium，未触碰个人资料/本机额度/远端。

实际使用者最终验收：选择原句优先、跳过后再进入同词、对照原关口模式；核对语料与已有学习库不丢失。iPad 真机不属于本 Web 工单。
