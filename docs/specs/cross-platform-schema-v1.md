# WordDrizzle 跨端 SQLite / JSON v1

N1 在单书内容库和个人状态库之外增加一份可选的共享词典，不改变单书表结构、书籍 ID 算法或 JSON v1。云端只用合成书和合成词条；个人书籍、词典、状态库与导出 JSON 不进入仓库或公开验收附件。以下是离线制库与原生端的接口约定，不代表已在 iPad 上安装或验证。

## 原生端目录与读写边界

路径相对于 App 沙盒，不能硬编码设备上的绝对路径。三类 SQLite 文件均为 `PRAGMA user_version = 1`，须按 `PRAGMA application_id` 区分用途，不能只看扩展名。

| 沙盒路径 | application_id | 读写与替换规则 |
| --- | --- | --- |
| `Documents/WordDrizzle/books/*.sqlite` | `WDCT`（`0x57444354`） | 每书一个只读内容库，单独增删、替换；文件名不是书籍身份 |
| `Documents/WordDrizzle/dictionary.sqlite` | `WDDI`（`0x57444449`） | 全部书共享的只读大词典，可缺省；没有词典或查无此词时回退到当前书内词表 |
| `Documents/WordDrizzle/user_state.sqlite` | `WDST`（`0x57445354`） | 唯一可写的学习库；按 `word_key` 跨书共享评级和原句，按 `book_id` 分开保存阅读位置 |

原生端以只读方式打开内容库和大词典，不在其中保存进度。换书时仍用同一个状态库；从电脑补书或换词典时，只传新内容库或词典，**不要用电脑新建的空状态库覆盖设备上的学习记录**。例如 A、B 两书都出现 `river`，只保留一条词汇记录（原句对应的书和位置随该记录保存），但可以同时保留 A、B 两条阅读进度。书籍缺失时不得把旧锚点移到同名新书。

## 预处理命令

使用 Node.js 24 内置的 `node:sqlite` / `DatabaseSync`，不需编译 SQLite 扩展。以下从仓库根目录执行；在仓库外先建好示例目录 `../wd-demo/books`，输入文件名仅作示例。只有 `--sample` 自带合成书和迷你词表。

```sh
node scripts/prepare-native-db.mjs --sample --content ../wd-demo/books/walk.sqlite --state ../wd-demo/user_state.sqlite
node scripts/prepare-native-db.mjs --epub ../wd-demo/coast.epub --dict ../wd-demo/mini.json --content ../wd-demo/books/coast.sqlite --state ../wd-demo/user_state.sqlite
node scripts/prepare-native-db.mjs --idx ../wd-demo/demo.idx --dict ../wd-demo/demo.dict --dictionary ../wd-demo/dictionary.sqlite --frequency ../wd-demo/coca.json
npm run test:sqlite
```

- **制书**：`--sample` 与 `--epub` 二选一；可选的 `--dict mini.json` 是对象数组，字段对应书内 `dictionary` 表。为每本书指定不同的 `--content`，重复传入相同的 `--state`。已初始化的 v1 状态库不重写。
- **制词典**：`--idx` 与 `--dict` 是配对的二进制索引和词条文件，`--dictionary` 指定独立数据库输出。此模式不制书、不初始化状态库。可省略 `--frequency`。

替换前先关闭正在使用的数据库。不要混用三类输出路径，也不要用未知库作为输出目标。

## 共享词典 `dictionary.sqlite`

支持未压缩的 StarDict 纯文本子集：每条 `.idx` 记录由 UTF-8 词头、一个零字节、两个大端无符号 32 位整数构成，依次给出对应 `.dict` 里的字节偏移和字节长度。释义按 UTF-8 纯文本解码，不执行 HTML。压缩包、64 位偏移或带音频等二进制字段的词典须先转换，不能仅改扩展名。

预处理器将索引（最多 128 MiB）读入内存，按字节范围分条读取释义文件（最多 4 GiB）。重复引用同一区间也计入累计读取量，上限同为 4 GiB。词头最多 1024 字节，单条释义和同词合并后的详义各限 8 MiB。允许释义末尾有一个零字节；空释义、内部零字节、越界或截断记录导致制库失败。工具在目标目录暂存新库，完成后才替换同类型的 v1 库。

| `dictionary` 列 | 含义 |
| --- | --- |
| `headword TEXT PRIMARY KEY` | NFC → 去首尾空白 → 小写 → NFC；规范化后同名词合并保留不同义项 |
| `lemma TEXT` | 词元索引键；本格式未提供独立词元时使用规范化词头 |
| `freq_rank INTEGER` | 词频排名，越小越常用；无排名为 SQL `NULL` |
| `brief_zh TEXT` | 首个非空释义行，最多 64 个 Unicode 码点；不会自动翻译 |
| `detail_text TEXT` | 完整纯文本释义，不是书内词表的 `detail_json` |

主键支持按词头精确查找，另为 `lemma` 与 `freq_rank` 建索引。同名词保留第一条简释，其他不同释义用 LF 追加到详义。`prepareStarDict({ idxPath, dictPath, dictionaryPath, frequencyPath })` 返回的 `entries` 是合并后的词头数。

可选 COCA 输入为 UTF-8 JSON（最多 16 MiB），只补已有词条。可用 `{"river":1450,"tea":123}` 指定排名，也可用 `[{"headword":"dogs","lemma":"dog","freq_rank":12}]` 同时指定词元。排名须为正安全整数；解析后不同记录的规范化词头不能重复。示例数值均为合成数据。

## 单书内容库 `books/*.sqlite`

| 表 | 字段 | 用途 |
| --- | --- | --- |
| `meta` | `key, value` | 键为 `schema_version`（文本 `1`）、`book_id`、`title`、`author`；以 `key` 查找 |
| `chapters` | `chapter_index, title, char_count` | 按书的 spine 顺序，章节索引从 0 开始 |
| `paragraphs` | `chapter_index, para_index, char_offset, text` | 每章的纯文本段落；段落编号从 0 开始 |
| `dictionary` | `headword, lemma, freq_rank, brief_zh, detail_json` | 按规范化 `headword` 精确索引；详义为 JSON 文本；`freq_rank` 可空，`lemma` 也有索引 |

**目录只提供标题，不重新切章。** EPUB3 从导航文档的 `nav epub:type="toc"` 取链接文字和 `href`，不把 `landmarks` 当成目录；EPUB2 从 NCX 的 `navPoint` 取标题和 `content src`。按目录文件所在位置解析包内相对路径，忽略查询串与片段标识。例如 `book/toc/nav.xhtml` 中的 `../text/part%202.xhtml#mist` 指向 `book/text/part 2.xhtml`，不会因 `#mist` 多生成一章。

写入 `chapters.title` 时，优先使用 EPUB3 目录中匹配该章节的首个有效标题，其次使用 NCX。两者都未命中时依次回退到正文中按文档顺序出现的第一个有效 `h1`–`h3`、文档 `title`、从 1 开始的 `Chapter N`。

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
