# WordDrizzle 跨端 SQLite / JSON v1

本规范只覆盖 M3 的离线数据契约。内容和学习记录分库存放：内容可以按书重新生成，个人状态不会随之覆盖。云端只使用合成 EPUB 和迷你词表；个人书籍、词典、状态库与导出 JSON 不进入仓库或公开验收附件。真机和真实书库互导留待人工验收。

## 预处理命令

整个工具链使用 Node.js 24 的 `node:sqlite` / `DatabaseSync`，无 SQLite 原生编译依赖。以下命令的路径均为示例；合成书和词表由仓库示例生成。

```sh
node scripts/prepare-native-db.mjs --sample --content ./content.sqlite --state ./user_state.sqlite
node scripts/prepare-native-db.mjs --epub ./book.epub --dict ./mini.json --content ./content.sqlite --state ./user_state.sqlite
npm run test:sqlite
```

`--sample` 与 `--epub` 互斥；`--dict` 可省略。词表是对象数组，字段对应内容库 `dictionary` 表。缩略释义和正文以纯文本消费，不作为 HTML 注入。两库使用 v1 `user_version`，并用独立的 SQLite `application_id` 区分内容（`WDCT`）和个人状态（`WDST`）。只可替换工具识别的内容库；已有个人状态库从不覆盖。遇到未知库文件请先备份，不要把它当成可替换的生成物。

## 内容库 `content.sqlite`

| 表 | 字段 | 用途 |
| --- | --- | --- |
| `meta` | `key, value` | 键为 `schema_version`（文本 `1`）、`book_id`、`title`、`author`；以 `key` 查找 |
| `chapters` | `chapter_index, title, char_count` | 按书的 spine 顺序，章节索引从 0 开始 |
| `paragraphs` | `chapter_index, para_index, char_offset, text` | 每章的纯文本段落；段落编号从 0 开始 |
| `dictionary` | `headword, lemma, freq_rank, brief_zh, detail_json` | 按规范化 `headword` 精确索引；详义为 JSON 文本；`freq_rank` 可空，`lemma` 也有索引 |

书籍 ID 是 UTF-8 编码的 `worddrizzle.epub-text.v1\n` 加规范化段落数组（按章嵌套的紧凑 JSON）的 SHA-256。文件名、压缩方式、书名/作者元数据或词表变化不改变锚点身份；正文或分章改变则应视作新版本。

定位用 `(book_id, chapter_index, char_offset)`，不用页码或像素。偏移按 UTF-16 代码单元计算，与 JavaScript 字符串索引及 TextKit 使用的 NSRange 一致。章内串联段落时以单个 LF 分隔，换行计入章内偏移；每章从 0 重算。

## 学习状态库 `user_state.sqlite`

| 表 | 字段 | 主键 |
| --- | --- | --- |
| `vocab` | `word_key, rating, context_sentence, book_id, chapter_index, char_offset, updated_at` | `word_key` |
| `reading_progress` | `book_id, chapter_index, para_index, char_offset, updated_at` | `book_id` |

`updated_at` 是非负整数 Unix 毫秒。词汇的句子可以为空，书籍、章节和字符偏移三个锚点必须全有或全无。进度另留从 0 开始的 `para_index`，供界面快速定位，不用来取代字符锚点。状态库不外键绑定可替换的内容库；若新内容库的书籍 ID 不匹配，不能误套旧书位置。

## 交换格式 JSON v1

顶层固定包含 `format_version: 1`、`exported_at`（UTC ISO 时间，末尾 Z）、`source_platform`（`web`、`ios9-native` 或 `ios9-html`）、`vocab` 和 `reading_progress`。两个数组沿用上表字段名；主键不可重复。书籍 ID 是 64 位小写十六进制。词汇键先 NFC 规范化，再去除首尾空白、转小写并再次 NFC；评级只用字符串 `1`–`5`、`w` 或 `i`。

`validateNativeSync`、`parseNativeSync` 和 `serializeNativeSync` 服务于格式检查、解析和规范导出。错误格式、无效时间、不成对的 UTF-16 代理单元或不完整的词汇锚点会拒绝导入；不会截断或强制改写输入。

`mergeNativeSync(local, incoming)` 返回 `merged`、`backup`、`conflicts`，不直接写库或改传入对象。合并规则：

1. 匹配主键，较新的 `updated_at` 胜出。时间相同但记录不同保留本地；完全相同不产生冲突。
2. 冲突包含表名、主键、原因、胜方和两侧记录。来源中缺失的记录不视为删除。
3. 导入前的只读快照可用 `restoreNativeSync` 取回校验后的独立副本。接入界面或原生端时，应先持久化备份，再以事务保存合并结果。合并保留本地导出元数据，下一次导出由调用方标记新时间。
