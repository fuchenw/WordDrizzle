# WordDrizzle V3 学习交换协议（08）
唯一 wire 是 UTF-8 的 JSON 对象（16 MiB 上限；每表最多 100,000 行；数字只能用十进制整数 token，禁止小数/指数、超安全精度、重复键、非合法 UTF-8/孤立代理项）。字段全部必填；数组不允许重复行标识。仅 V3；历史 V2/未知版本拒绝。没有设备设置、书籍 ID、章节、书架、书签、位置、文件路径或 App/数据库 ID。书名只允许例句的可选值 `source_title`，不是定位键。也不会同步设备标识、原书正文、原书二进制或完整词典。未知字段（包括任意嵌套）一律拒绝。传输由调用者备份和确认，禁止自动联网。

## 字段与边界

| 表 | 每行 JSON 字段（所有列均必填） | 规则 |
| --- | --- | --- |
| terms | id, kind, text | `kind=word\|phrase`，规范化名称作身份/展示；没有 rating snapshot 的词仍存在 |
| sentences | id, term_id, text, source_title, created_at_ms | 独立原句；来源可为 null；创建时间未知为 null |
| rating_events | id, term_id, at_ms, rating, kind | `rating=1\|2\|3\|4\|5\|w\|i` **字符串**；kind=rating/review/snapshot（snapshot 仅迁移状态快照，用 64hex 历史 ID），提交一次仅一条；跳过/揭晓不写事件 |
| lookup_baselines | term_id, count | 迁移前累计查词数（包含过去的所有查词），每词每个交换库一行，由合并取 max；不能当增量 |
| lookup_events | id, term_id, at_ms, count | 迁移后查词增量，正整数；新操作建议 count=1；同一个 ID 永不重新分配 |
| reading_events | id, at_ms, day, utc_offset_min, duration_ms, chars_read | 不含 book_id；一天一段、同一时段的多个分段分别有独立 ID；duration_ms 0..86,400,000；chars_read 非负整数；两者不能同时为0（旧原生允许0秒但有读字符） |
| favorite_events | id, sentence_id, at_ms, favorite | 布尔收藏命令；不收藏不是删除 |
| sentence_deletions | sentence_id | 永久删除 tombstone（不包含正文）；跨设备并发或重复的旧原句/收藏不能复活 |

顶层只有 `format_version:3` 和以上 8 个命名数组。空库即 8 个空数组。ID 使用小写 ASCII 十六进制；实体 SHA-256 为 64 字符，新事件随机128bit（32 小写 hex），历史事件 SHA-256 为64字符。所有事件 ID 在四种事件表间全局唯一；同名事件不同 payload 拒绝，不能默默丢其中一条。所有 term 引用必须存在；收藏需有句或对应 tombstone。文本禁止 NUL、未配对代理项、除 TAB/LF/CR 以外的 C0 控制字符、DEL，非空；最大 UTF-16 code units：词1024、原句32768、书名1024。计数及汇总必须在安全整数范围（2^53−1）。输出数组按 ASCII ID 升序，行字段顺序以 reference 为准，不依赖 JSON 输入顺序。

### 字符与身份（iOS9 与 Web 必须一致）

词采用 NFC（预组合 Unicode）、固定 ASCII 与 Latin-1 大写字母 A–Z、U+00C0–00D6、U+00D8–00DE 各加32，**不**调用可能受系统 locale 或 Unicode 大小写表版本影响的其余大小写转换。这里用于英文词/短语；重音如 CAFÉ/café 融合，非 Latin-1 字母保留原大小写（不做全语言折叠，也不作词干/词形还原）。将 U+0009–000D、0020、0085、00A0、1680、2000–200A、2028、2029、202F、205F、3000 连串空白折叠为一个 U+0020，再去首尾 U+0020；字段的输入控制符限制仍适用。含空格为 phrase，否则 word。句子/书名仅 NFC，**不**删首尾或压缩原句内部空白；同一句不同来源分开。同名异版若正文和词完全一致，wire 无法区分（故不能用书名/句子猜回跳；本机可靠定位单独存）。

SHA256 每个参数为 UTF-8 字节长度的无前导零 ASCII 十进制、冒号 0x3A、再跟原始 UTF-8 字节；多个参数直接拼接。不是 UTF-16 长度、JSON 字符串化、locale compare 或 UTF-8 NUL 分隔。用小写 hex 编码 digest。
- term ID：参数 `["wd3/term",kind,text]`。
- sentence ID：`["wd3/sentence",term_id,text,source_title===null?"0":"1",source_title??""]`。创建时间不参加 ID。
- 新事件 ID：CSPRNG 16 bytes，生成与实际事件写入须同一事务；保留已生成 ID，重试/重导不可重新生成。
- 旧同源历史事件：见迁移下方。对于未知来源，同一 ID 内容冲突拒绝。客户端需用 golden 里的 CAFÉ、中文、emoji、空格等核对 NFC 与精确 UTF-8 编码。

### 时间、合并及显示

时间是 UTC Unix ms，0..253402300799999（9999年末），可为 null 表示未知；绝不将 0 当 null。客户端把实际时间转换一次，不用导入时刻或秒值代替。评级/收藏依 (at_ms, priority, id) 最大者胜出：null 排在所有已知时间之前；同毫秒 priority 为新随机 32hex 事件=2、历史 snapshot=1、普通历史 64hex=0；同优先级用 ASCII ID 升序最后一个，不用本地 ID、到达顺序；所有事件保留用于复习历史。复习结果与手动评级用同一 winner；本机 SRS due 可由其历史重算而非交换设备状态。

阅读活动新记录按事件开始的 **实测当地** UTC offset（分钟，−840..840）计算 civil day，区间为 [start,start+duration)，跨午夜必须拆分；若时区 offset 改变（DST/旅行），也需在变化点拆分。每段保存其 start ms、offset、YYYY-MM-DD；日统计按该原始 day，不因导入设备时区改变。给每段分配实际读字符数；仅有总数且不得不线性拆分时，按时长分配向下取整，最后一段得余数，保证总和。旧记录可能只有 date_key；保留已知 day，at_ms 与 offset=null；未知 date 用 null（单独未知组，不随便归入今天）。日期必须真实且合法。

合并：按 ID 做集合并集；legacy lookup baseline 取 max，新事件按 ID 去重求和；同句 ID 并发创建时间取最早**已知**的时间，否则 null。删除 tombstone 并集优先，移除被删句正文及其收藏事件，保留 ID；只要 tombstone 仍在，就不能重建完全相同的身份（包括用户显式重复收录，提示“已删除”；不自动删 tombstone）。有独立新句 ID 的句子不受影响。其余同 ID 不同内容拒绝（整次导入都不写）。先校验两份并生成独立合并对象，合并顺序不影响合法数据集的规范化结果，重复合并不增加计数；不使用基于最后同步时间的过滤。导入 UI 预览可按表 ID 计算新增、跳过、合并及冲突数；用户确认前创建可恢复本机备份并验证，单次事务提交，失败回滚。备份须包括整机原库及本机定位数据；wire V3 不是完整备份。

### 客户端数据迁移（09/10，不在 08 实现）

- Web：保留 OpenDialectDB、books/annotations/bookmarks/settings 及本地位置；通过事务添加学习表；从旧 vocab、ratings、knownWords、vocabEvents、readingSessions 转换。原生：保留 Documents/WordDrizzle/user_state.sqlite、book metadata、progress/bookmark/本地偏好；SQLite事务增加独立学习表；保留可恢复旧文件。旧书名仅从明确对应的本地原书元数据或已有 book_title 字段取得；不知就 null。历史拼接句分隔明确才拆，否则保留整段原文本，不能凭空添书名或日期。V2 文档不得作为本轮导入入口；若用户仅有旧交换文件，要求在原版本先恢复到本地库并做备份，再迁移。
- 对旧已有明确 1..5/w/i评级原样保留；Web 旧 Known/Ignored 状态按现存 v4 映射：Ignored→i，Known 且level=5→5，其他 Known→w，其余有效level→对应字符串。无明确评级或有效 level 时仅词，不捏造评级。旧历史评级带真实 timestamp 时才沿用；未知为 null。若历史事件与当前实际评级不同或无历史，需要转换当前评级为快照事件（kind=snapshot），用已有更新时刻；其同毫秒优先级高于旧历史、低于新事件，不造新时间。如果已有历史时间更晚却与当前记录不一致，应显式标记迁移异常，不篡改时间。已有相同当前评级事件则不再添加快照。
- 旧事件没有跨设备永久 ID。对真实可识别同源事件保存原始共享 ID；对 V2/本机历史中无该 ID 的旧数据，用 `legacyEventId(table, parts, ordinal)`：hash 参数 `["wd3/legacy",table,...parts,String(ordinal)]`，ordinal 从0计算。同类型每个规范化内容分组后对等值事件编号（0..n-1），与原本地数字 ID 无关，持久化映射以保证回滚重跑稳定。rating parts 顺序 term_id, at_ms 的十进制或"null", rating, kind；reading parts 按 at_ms, day, utc_offset_min, duration_ms, chars_read 转字符串（null 为 "null"）。相同内容的两端同源历史合并为多重集合 max(次数A,次数B)，单端真实多次保留。**历史完全相同但独立、且无共同事件 ID时无法区分**，不虚构来源；保守不双算同源，容许下界少计。新事件禁止该启发式，直接随机ID避免同一秒/同本地数字ID丢事件。
- 旧 lookup_count（以及 Web 尚未写入 vocab 的 pending count）包含重叠历史，迁移 baseline 按 max 而非求和；后续每次新增独立事件，禁止再将增长后的总数写入 baseline。未知 count 不编造。rating/review 如旧数据不含类别，不猜测为 review，归为 rating，有真实证据才归为 review。
- 用户删除书籍不删除学习数据。每次原文跳转只能按设备本地可靠位置（且校验书身份，禁止仅书名匹配）。不把句定位字段从本地投射到 V3。库迁移必须先备份，重跑不重复，初始历史句不自动剪裁。

## 执行

Node 22+（推荐24），不安装依赖：
- `node --test shared/learning-v3.test.mjs`
- `node shared/learning-v3.mjs shared/fixtures/valid/device-a.json shared/fixtures/valid/device-b.json`
- `shared/schema/learning-v3.schema.json` 提供结构边界，实际语义（哈希、跨表引用、日期、重复 JSON 字段、合并）以 reference 为准；两端必须独立实测 golden。
