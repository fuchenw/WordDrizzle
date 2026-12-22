# W04 [P1]：PC Web 整体流畅度排查与 4 项热路径性能优化

- **优先级**：P1（系统性消除 Web 端开书、切章、悬停标词与大词书下的卡顿掉帧）
- **目标分支**：`main`
- **前置依赖**：`S03`、`W01`
- **状态**：TODO
- **目标文件**：`services/rubyLayout.ts`、`services/textProcessor.ts`、`services/db.ts`、`components/Reader.tsx`、`components/Settings.tsx`、`services/__tests__/core.test.ts`

## 1. 源码核查定位的 4 项核心瓶颈

1. **千级 DOM 事件监听器与高频全页 Layout Thrashing（`services/rubyLayout.ts`）**：
   - L65–107 为章节内每一个 `.dialect-word` 节点单独绑定 `mouseenter` 和 `mouseleave`（一章 3,000 词即 6,000 个闭包监听器）；
   - 每次标词都会在 `Reader.tsx` L587 重新触发整章 `scheduleRubyLayout`，全量调用 `getBoundingClientRect()` 造成强制同步回流，且 hover 时反复执行 `doc.querySelector('.dialect-rt[data-rt-id=...]')` 线性扫 DOM。
2. **单次标词触发整份大 `knownWords` 写入与多章全量重扫（`services/db.ts`、`components/Reader.tsx`）**：
   - `setWordStatus` 每次按 `1–5/w/i` 都会克隆整个 `knownWords` 对象（数千~数万键）重写进 IndexedDB `settings` 单行；
   - `useLiveQuery(getUserSettings)` 触发整个 `Reader` 重渲染，L564–590 遍历最多前后 15 章的所有 `.dialect-word` 节点；同时 L654 的 `useEffect([rendition, settings])` 在每次标词时都会重复给全部章节重跑 `applyDocumentSettings`。
3. **开书时主线程抢占式全书分页索引（`components/Reader.tsx` L180–204）**：
   - 进书渲染完成立刻调用 `locations.generate(1600)`，大部头 EPUB 会阻塞主线程数百毫秒至数秒，拖慢首屏查词与翻页响应。
4. **任意长度短语高亮与章节重绘开销（`components/Reader.tsx`、`services/textProcessor.ts`）**：
   - 切换章节、修改单条短语评级时，`applyPhraseAnnotations` 全量重算已挂载内容；切到 `S03` 轻量词形引擎后还需对大章文本替换做批处理防长任务（Long Task > 50ms）。

## 2. 优化方案

### 2.1 `rubyLayout.ts` 事件委托化与零查询重叠映射
- 移除逐词 `mouseenter`/`mouseleave` 绑定，改为在 `doc.body` 上绑定**单组 `mouseover`/`mouseout` 事件委托**（通过 `target.closest('.dialect-word')` 定位当前词）。
- 将 `overlapWith`/`overlapFrom` 关系保存在 `WeakMap<HTMLElement, HTMLElement[]>`（直接持有目标 `HTMLElement` 引用），hover 激活/静音时做到 **O(1)** 零 `querySelector`。
- 碰撞检测增加防抖/合帧令牌（`layoutGeneration`），同一帧内多次触发只执行最后一次；单次标词若未改变 `<rt>` 显示状态（或仅改颜色）跳过全页 `getBoundingClientRect()`。

### 2.2 标词热路径解耦与精确局部刷新
- 将 `Reader.tsx` 中 `applyDocumentSettings` 的 `useEffect` 依赖拆细：仅依赖外观字段（`showRuby`、`showHighlights`、`showKnownHighlights`、`translationFontSize`、`translationColor`、`highlightColors`、`knownHighlightColors`、`readerTheme`），**严禁把 `knownWords` / `knownWordsUpdatedAt` 变更混入样式重注入**。
- 标单个词（`updateKnownWordStatus`）时：
  - 先就地增量更新当前可见章节内 `doc.querySelectorAll('.dialect-word[data-word=