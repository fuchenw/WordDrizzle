# 11 Web V3 学习交换验收

## 唯一入口 / 隔离边界

Data / Learning Records 使用浏览器版 `learningWire.mjs`（从 shared reference 移植同一严格 token 解析、结构/语义校验、合并顺序；使用09的浏览器同步 UTF-8 SHA256）。文件先按 16 MiB 限制与 fatal UTF-8 解码；不使用普通 JSON.parse 容错整个文档，拒绝重复字段、额外字段、未知版本、非整数数字 token、危险大整数、递归位置字段和不一致日期/hash。版本错误提示明确 V3 only。导出的 canonical JSON 排序、字段、UTF-8 字节与 shared reference 一致。旧 V2 解析/写入及 V2 正向验收用例已移除，旧 IndexedDB 本地历史行形状仍用于升级和局部兼容视图。独立 YAML 评级导入导出、CSV 本地输出保留；不允许从评级 YAML 的入口传 JSON 绕过 V3。真实数据、私有词典、原书位置等不进入 wire。

## 本地完整备份与确认

- 文件选择只构建预览：各表新增、更新、跳过、已按规则解决冲突、被 tombstone 删除的本地记录数量。不可解决的同 ID 不同 payload 冲突直接报错，拒绝或取消无写入。
- 确认事务重新检查 canonical 本地快照与原预览完全相同，再计算一次 merge。若此期间有学习记录变化，须重新选择文件；纯重复无变化不写入。
- Dexie v6 新增 `exchangeBackupHeaders` / `exchangeBackupRows`。同一个读写事务先按批复制全部应用数据表（包括 book bytes、位置/书签、设备偏好、独立原句位置、旧迁移快照），对每个存储键及值读回比较，核对表数量。此后原子写8个学习表、移除 tombstone 对应的本机句定位、刷新旧 UI 投影，并再次核对 canonical bytes。备份和合并一起提交；空间不足、未知不可验证数据类型、读写失败或故障均整体回滚，不删除旧备份或用户数据。
- “Local full backups” 是本地独立恢复入口，不是 JSON。用户必须明确选择并二次确认；先给当前完整状态建可用 undo，再原子恢复旧快照并验证。历史备份表本身保留而不递归拷贝（否则备份指数增长）。IDB 自动分配下一个本地对象编号可能不回退；原有记录键和值均精确恢复。恢复会覆盖当前本机书架和设备偏好，普通交换不会。旧版本或未来不同数据库结构的备份恢复遇到缺失表时失败关闭。
- 备份存于当前浏览器的 IndexedDB，删除浏览器配置或清站点数据也会删除备份；要防整机/磁盘故障必须另有设备备份。没有网络同步、自动恢复或外部真实数据写入。Stats 读取 V3 的评级与阅读历史，未知日时长计入总计但不伪造今天的活跃度。

## 复现（仅合成样本）

```sh
cd web
npm ci
npm run typecheck
npm test
npm run build
npm run dev -- --host 127.0.0.1 --port 3000
# 第二个终端，已安装 Chromium:
BROWSER_CHANNEL=bundled node scripts/test-v3-exchange-browser.mjs
BROWSER_CHANNEL=bundled npm run test:browser
BROWSER_CHANNEL=bundled node scripts/test-learning-browser.mjs
```

- Node 113/113；shared valid 全量 canonical bytes / 全9 invalid 样本 / duplicate-key、unsafe integer、非法 UTF-8 等，真实 FakeIndexedDB 完整备份、恢复、已合并不写、冲突拒绝、陈旧预览、交换中途与恢复中途故障、模拟备份 quota 失败都通过。YAML 七级评级、短语及注释仍通过。
- Chromium 实际 Settings 选择 A+B / B+A 文件、拒绝与取消、确认、重开、重复导入、真实下载后 canonical bytes 与 reference 一致；本机合成书二进制、书签和设置保持不变。原完整浏览器流程（包括 YAML/CSV、书签、阅读、短语、Stats）替换 V2 合并流程后通过；09 浏览器迁移与阅读回归再通过。
- 13 可直接复用实际 Settings harness（不是纯 helper）。启动开发服务器后，`V3_EXPORT_PATH=/path/to/new-file.json BROWSER_CHANNEL=bundled node scripts/test-v3-exchange-browser.mjs /path/to/synthetic-input1.json /path/to/synthetic-input2.json`；它从 UI 导入真实文件并下载实际导出字节，正反顺序对照且 output 使用独占新文件写入，不覆盖已有产物。默认使用 shared synthetic fixtures，无需文件参数。
- 仅现代 Chromium / 云端模拟获证；未作本机真实用户库、旧 iPad 或物理设备验收。
