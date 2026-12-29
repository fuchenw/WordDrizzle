# 09 Web 学习库迁移与恢复

## 数据界限

仍使用 `OpenDialectDB`，Dexie v5 新增八个 V3 学习表，原 books、vocab、settings、annotations、bookmarks、ratings、pending、readingSessions、vocabEvents 的数据不迁移到 wire。独立句子可按词读取；本机可靠 CFI 仅保存于 sentenceLocations（含 book hash 校验材料），不把历史书名当定位。原有阅读位置及书签不会被改动。删除书不删除学习记录。原 V2 接口仅在 09 到 11 的短期实现过渡中留存；11 接手彻底关闭 V2 入口与重接 V3 交换。Vocab 的过渡投影显示 canonical 独立原句而不再重新拆分拼接字段。

### 旧库与恢复

1. v5 版本升级事务先备份所有旧表的键和完整值（包括 EPUB ArrayBuffer），再构建学习数据。备份与迁移都在同一 IndexedDB versionchange 事务，不以 V3 wire 替代设备备份。如果空间不足或任何步骤失败，事务取消，旧版本数据库保持原样，应用不得重建或清空。测试中的故障在构建完成后故意抛出，重新打开看到 v4 与原始记录。
2. 成功迁移后保留 `migrationBackup` 和旧表，避免丢原始字段或歧义原句。较早的 v3 库先经过既有 v4 转换再备份 v4 结构，整个失败回滚仍回到真正的旧版本。既有 v4 库保全原始表数据。
3. `readMigrationBackup()` 为本机内部备份读取接口。使用 `restoreMigrationBackup(new WordDrizzleDB('new-local-recovery-name'), sourceDb)` 可把快照恢复到另一个**不存在数据的本地库**，不会覆盖正常阅读库。不要把备份当作同步文件导出，不向外部发送真实书籍或本机定位。恢复成功后应人工选择如何保全后续产生的学习变化，禁止自动覆盖。更换浏览器配置/主机、删除整个站点或硬盘故障需要另有设备备份，此站内快照不能代替其用途。
4. 历史 ` | ` 为旧代码拼接分隔，明确非空片段拆分且保留整个原始字段在 legacyAmbiguities；多句无法确认各自书名时均为 null。无法明确分割则保留整段。未知创建时间 null；独立单句只有本机对应书或已有明确书名才记录来源。旧查词计数 max，旧重复评级/日记录确定性多重集合历史 ID；新操作随机事件 ID 及数据在同一事务写入。存在比当前评级更新时间更晚的不一致历史时标记在 legacyAmbiguities，不篡改真实时间。

## 新接口（不包含交换入口）

- `learning.ts`：V3 行类型 / 规范化 / UTF-8 长度前缀 SHA-256 / 比较事件 / CSPRNG ID；同步哈希不依赖 secure-context WebCrypto digest，不需要第三方依赖；实际浏览器及 Node 与 shared reference 对照。
- `db.ts`：`readLearningRows()` 返回八表；`recordLearningLookup`、`recordLearningRating`、`saveLearningSentence`、`setLearningFavorite`、`deleteLearningSentence`、`recordLearningReading`；删除句写永久 tombstone 并去除正文/收藏/本机回跳，重复收录同一身份拒绝。
- `readLearningVocab()` 读取现有 UI 可用投影；`projectLearningVocab(rows,old)` 纯函数。11 可在自己的事务中调用 `refreshLearningCompatibility(tx, rows)` 刷新旧 UI 投影（同一事务必须包含 vocab/settings/ratings）；11 自己需为交换另建提交前完整本机备份与验证，不应复用旧迁移快照。后续 14/16 直接读独立例句/复习事件，不把投影字符串当独立句数据。
- `reading.ts`：按已知起始实测时区和午夜/offset 变化分段，毫秒与字符总量守恒。浏览器 OS 在历史旅行时的时区变化不一定可追溯；按当前可观察 offset 划分，不虚构未知旧记录的 UTC 时间。

## 云端验收

清洁分支独立 synthetic fixture：
- `cd web && npm run typecheck && npm run build && npm test`（无个人数据）。
- 本地开发服务仅监听回环地址。另一独立命令环境：`cd web && BROWSER_CHANNEL=bundled APP_URL=http://127.0.0.1:3000 node scripts/test-learning-browser.mjs`；现代 Chromium 实际 IndexedDB 升级故障回滚、重试与独立恢复、GF Unicode、实际 Reader 点词/评级、删书并刷新仍显示词句。再 `npm run test:browser`；保持旧 EPUB、书签、输入、评级、短语、CSV 等回归（旧交换测试将在 11 替换）。
- 不宣称真实用户数据、iOS9、设备存储空间或系统时间穿越已验收。
