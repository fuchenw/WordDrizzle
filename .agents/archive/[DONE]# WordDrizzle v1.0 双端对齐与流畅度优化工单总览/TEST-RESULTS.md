# v1.0 双端测试清单与执行记录

2026-12-22 · Windows / Node 24.11.0 / Chrome、Firefox · 本地提交 main 8d88e26、ios9-native af684e2。用户已推送 ios9-native，main 仍为本地提交。仅使用合成书籍、测试数据库和临时浏览器配置。

## 工单结果

| 工单 | 实现与验证范围 | 结果 |
| --- | --- | --- |
| S01 | main 独立安装、类型检查、单测、生产构建、Chrome 回归，未引入原生目录或制库工具 | 本地通过 |
| S02 | JSON v2 书名、缺省与冲突、快照、事件与会话，Dexie v3 → v4、WDST v1 增量 SQL | 本地通过，原生应用往返待验 |
| S03 | 336 项不规则表逐项一致，77 组黄金数据相同，Web 全通过，原生规则源码断言通过 | Apple Foundation 执行待验 |
| W01 | 阅读主题、释义字号、撤译文、跨块选区、例句、书签、短语 | 见下方浏览器覆盖范围 |
| W02 | 搜索、短语筛选、自测改评、SRS、全量和增量 CSV | 本地通过 |
| W03 | 朗读降级与本地语音选择、阅读会话、统计页与日期窗口 | 美式语音与语速通过，英式验证回退 |
| W04 | 事件委托、合帧、分批处理、单键评级、按需分页、短语重绘 | 大章节回归通过，无全机型帧率结论 |
| I01 | 拖选、跨屏滚动、原文复制、卡片、短语索引、来源书名 | 编译及静态审计通过，待真机验收 |
| I02 | 单词局部重绘、异步详义与缓存、离开设置页保留已接收的传书队列 | 编译及静态审计通过，待真机验收 |

S02 和 W04 原文末尾截断，按可见要求和 INDEX 的边界实施。Web 沿用 JSON v2 的追加式历史记录，按本地日聚合。匿名会话用 64 个零表示无书籍关联，不传书库、书签和本地进度。增量 CSV 以浏览器接受下载请求为时间点，网页无法确认用户最终落盘。长选区保护上限为 512 个 UTF-16 代码单元。

## 已执行的测试

### Web

在 F:/CODING/WordDrizzle/runtime/.web-main 运行。

- [x] npm ci --ignore-scripts 使用独立缓存安装锁定依赖。npm run typecheck、npm test、npm run build 通过，104 项通过，零失败、零跳过。构建的 Reader JS 约 392 kB，gzip 约 122 kB。
- [x] Vite preview 绑定 127.0.0.1:4173 且 strictPort 开启，APP_URL 指向该地址，npm run test:browser 在最终构建上连续两轮通过。
- [x] 导入 EPUB，点词、评级、本书 CSV 非空，校验查词次数、书名、原句。切换白色、纸张、夜间，按评级撤除与恢复译文。添加书签、保存备注、刷新后读取并删除。
- [x] 浏览器选中 8 词，校验剪贴板、CFI 高亮、按书名检索、短语筛选、空格揭晓、数字键改评、CSV 与增量空集、统计页。测试通过浏览器 Range 设置选区。
- [x] JSON v1 拒收，v2 导出、合并预览、备份、导入、再次导出事件和会话。复查历史去重、查词计数、非法 Unicode 拒收、旧库迁移。
- [x] 3,005 词节点 EPUB 跨标题与正文选词，验证空格。悬停后将 3 级改为 4 级，验证两帧内未对行间释义调用 getBoundingClientRect。
- [x] SRS 间隔与边界、7 列 CSV 的 BOM 和引号换行、例句合并上限、跨年连续天数、90 天窗口、午夜分段、后台暂停与 120 秒闲置截止。语音经模拟接口验证本地选择、口音、取消及长度限制。

### 原生分支

在 F:/CODING/WordDrizzle 运行。

- [x] npm run typecheck 通过。npm test 最终连续两轮各 34 通过、零失败、1 跳过。Windows 缺少 Apple Foundation，跳过执行实际 WDHeadwords 的 macOS 测试。
- [x] SQL 测试执行 WDStorage.m 中的迁移和写入语句，验证旧库二次升级、完整性、原评级及书名保持、user_version = 1。Web 与原生分支 services/nativeSync.ts 内容相同。
- [x] EPUB2/3 转库曾偶发报告路径重合。发现本机 NTFS 文件编号在 Number 下发生精度损失，已改用 BigInt 比较，重新验证同路径拒收、失败不改旧库及 EPUB2/3 转换。
- [x] node scripts/smoke-guard.mjs 和 node scripts/audit-ios9-deb.mjs --source-only --report runtime/v10-source-final.md 通过。审计脚本要求全新报告路径，Windows 需用 PYTHON 环境变量指定可用的 Python 3。两个受保护文件未改动。

## iOS 9 云构建和取回

- [x] [Actions 51058268602](https://github.com/fuchenw/WordDrizzle/actions/runs/51058268602) 以 ios9-native 的 af684e2 手动启动，源码检查、ARM64 编译、二进制静态审计均通过。最低系统 9.0，临时签名，包版本仍为 0.8.1。
- [x] [安装包](../../../build/WordDrizzle-ios9-af684e2-run51058268602-1/WordDrizzle-ios9-arm64.deb) 与 [审计报告](../../../build/WordDrizzle-ios9-af684e2-run51058268602-1/build-audit.md) 已取回。ZIP 对照 GitHub 摘要通过，deb 对照校验文件和审计报告通过，SHA-256 为 97804af7ff3a458067ecc5099cc0d98b339b316255c7f8cc421c93db609e8efd。

## Web 浏览器复验

- [x] 用 Trip.epub 在 Morning 加书签，进入 Evening 后刷新，从书签返回。当前 CFI 与保存值均为 `epubcfi(/6/2!/4/2/2/2/1:0)`。查词字号连续缩小和放大分别停在 12px、24px，刷新重开仍为 24px。
- [x] 修复夜间白边、译文对比度和窄屏导航。检查 [390px](../../../runtime/v10-web-acceptance/wdqa-screen390.png)、[768px](../../../runtime/v10-web-acceptance/wdqa-screen768.png)、[1366px](../../../runtime/v10-web-acceptance/wdqa-screen1366.png) 及统计页 [亮色](../../../runtime/v10-web-acceptance/wdqa-daystats.png)、[暗色](../../../runtime/v10-web-acceptance/wdqa-stats.png)。
- [x] Chrome 缺少英文语音时降级。Firefox 阅读器与生词本均用本机 Zira 完成 dog 和例句朗读。记录浏览器原生 start/end 事件，The dogs walk along the river. 在 0.7× 和 1.3× 分别耗时 3316 ms、1895 ms。未做音质听评。本机缺少 en-GB，真实浏览器验证选择英式后回退美式，英式音色匹配仅做模拟测试。

## 待验清单

- [ ] macOS 运行 npm test，核对实际 WDHeadwords 的 77 组输出。
- [ ] iOS 9 真机轻点、15% 边缘翻页、滚动互不干扰。长按 0.35 秒，正反向选择 2、6、15 词和整句，跨行、插图、标点、换行和上下 44pt 热区，检查 512 上限、取消恢复和剪贴板原文。
- [ ] 逐项评 1–5、w、i，检查例句、来源书名、扩词、精确短语释义、最长非重叠匹配。切章及杀进程后按评级配色恢复，核对 7 列 CSV 与 Web ↔ iPad 的 v2 交换。
- [ ] WD_NATIVE_BENCH=1 对同一本书连续标 10 词，对比 rating 耗时和滚动跳动。500+ 词、多本词典下快速连点、折叠和重开，检查无错行、缓存命中和内存警告恢复。
- [ ] Wi-Fi 连传两本 EPUB，接收完立即回书架，检查端口关闭、两本完整入库和失败提示。另测显式停止与未确认文件。

