# W03 [P2]：PC Web 离线朗读（Web Speech）与阅读统计页

- **优先级**：P2（补齐 PC Web 语音反馈与跨端聚合学习统计）
- **目标分支**：`main`
- **前置依赖**：`S02`、`W02`
- **状态**：TODO
- **目标文件**：`App.tsx`、`services/speech.ts`（新）、`services/stats.ts`（新）、`components/Stats.tsx`（新）、`components/Reader.tsx`、`components/Vocab.tsx`、`components/Settings.tsx`、`types.ts`、`constants.ts`、`services/settings.ts`、`services/__tests__/stats.test.ts`（新）

## 1. 需求背景

1. **离线朗读**：iOS 9 端已支持查词卡与生词本朗读单词/例句、切换美/英口音与语速；PC Web 端目前无朗读功能。
2. **阅读统计**：iOS 9 端已具备独立统计页（连续天数、阅读时长、90 天掌握趋势、评级分布、12 周活跃热力图）；`S02` 让 Web 端可完整导入并保存 iPad 的 `vocab_events` 与 `reading_sessions`，需要一个统计页把双端学习记录统一可视化呈现。

## 2. 改造方案

### 2.1 Web 离线朗读服务（`services/speech.ts`）
- 封装浏览器原生 `window.speechSynthesis`（零外部依赖、完全离线）：
  - 文本清洗：过滤控制字符与多余空白，对长例句（如多例句 ` | ` 拼接）默认仅朗读首条或限制 ≤ 240 字符，避免长文本卡住队列；
  - 口音与语速偏好持久化到 `UserSettings`：`speechAccent: 'en-US' | 'en-GB'`、`speechRate: number`（0.7–1.3，默认 1.0）；
  - 自动从 `speechSynthesis.getVoices()` 择优匹配本地英文语音（处理 Chrome 异步 `voiceschanged` 事件）；每次朗读前先 `cancel()` 防队列积压；
  - 浏览器不支持或无可用语音时静默隐藏/置灰按钮并给出温和提示，绝不抛未捕获异常。
- 接入入口：`Reader.tsx` 查词弹窗（读词/短语 + 读原句）、`Vocab.tsx` 生词卡片（读词/短语 + 读原句）、`Settings.tsx` 朗读偏好配置。

### 2.2 阅读会话采集（`components/Reader.tsx`）
- 在阅读器打开期间统计有效活跃阅读时长（页面 `visibilitychange` 切后台或超过 2 分钟无翻页/点词交互自动暂停计时，避免挂机虚增时长）；
- 翻页/切章估算阅读字符数；退出阅读器或每 60 秒节流落盘写入 `db.readingSessions`（按本地自然日 `YYYY-MM-DD` 聚合）。

### 2.3 统计聚合与可视化页（`services/stats.ts` + `components/Stats.tsx` + `App.tsx`）
- 在 `App.tsx` 顶栏新增 `Stats` 标签页（`React.lazy` 懒加载）。
- 纯函数统计引擎 `services/stats.ts`（独立单测覆盖）：
  - KPI 概览：连续阅读天数（Streak，按 `readingSessions` 与 `vocabEvents` 合并活跃日计算）、累计阅读时长、总词条数、已掌握数（`5/w`）、待复习数；
  - 评级分布图（`1–5 / w / i` 占比与条形/环形展示）；
  - 7 / 30 / 90 天词汇掌握与新增趋势图（纯 SVG 绘制，零重型图表库依赖）；
  - 12 周每日学习活跃热力图（纯 CSS Grid / SVG，支持 hover 显示当日时长与新学词数）。
- 跨端聚合：从 iPad 导入的 JSON v2 中的 `reading_sessions` 与 `vocab_events` 自动参与全部指标聚合。

## 3. 验收标准

- [ ] `services/stats.ts` 单元测试覆盖跨月/跨年连续天数、空数据、90 天窗口边界、双端合并会话去重后的准确汇总。
- [ ] `services/speech.ts` 单元测试覆盖 `speechSynthesis` 缺失降级、美/英语音选择、长例句截断与连续点击取消前一次朗读。
- [ ] 阅读器与生词本可一键朗读单词/短语和例句；切后台暂停计时不虚增阅读时长。
- [ ] `Stats` 页无第三方图表库膨胀，在亮色/暗色下清晰可读。
- [ ] `typecheck`、`npm test`、`npm run build`、`npm run test:browser` 全绿。
