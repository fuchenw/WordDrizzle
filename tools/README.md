# 离线制库入口（05）

从仓库根操作。工具依赖独立于 `web/` 和 `ios9-native/`；不需要运行客户端、不需要账户或联网 API。首次安装依赖需要包缓存或网络。所有输入、输出均可用本机其他目录的完整路径，不提交实际词典、书、频率表或状态库。

## Web：词典和词频

Python 3.12；创建单独的虚拟环境（以下为 POSIX shell，Windows 使用该环境的 `Scripts/python.exe`）。`requirements.in` 限定工具直接依赖版本，原历史版本没有 Python 全传递依赖锁；不同环境全量重建词频时请保留实际 `pip freeze`。

```sh
python3 -m venv /tmp/wd-tools-venv
/tmp/wd-tools-venv/bin/python -m pip install -r tools/requirements.in
/tmp/wd-tools-venv/bin/python tools/build_coca_dictionary.py --source /path/to/coca-sheets --output /path/to/resources/coca20000.json
/tmp/wd-tools-venv/bin/python tools/build_frequency.py --top-lemmas 50000 --output /path/to/resources/frequency.json
```

- COCA 源目录包含按名称 `part数字_*.xlsx` 编号的三列（词、发音、释义）文件；产物为按词头映射的对象，保留原排名、词义、级别和去重规则。
- 词频输出是 `word -> positive integer rank`，保留屈折形式、英美拼写和原有排名算法。上述两种 JSON 不是学习数据交换文件。
- 这些资源可以由用户放入对应 Web 本地公共资源目录（迁移后优先 `web/public/data/`）；工具不自动搬运私有数据，也不拆分原始的 StarDict `.idx` 与 `.dict` 文件对。若未显式指定参数，保持旧行为：从当前工作目录的 `data/coca20000` 读取，输出到当前工作目录的 `public/data/`，可能覆盖旧资源。因此建议显式指定外部路径。

## 原生：电子书和词典 SQLite

Node 22.12+ 或 24（使用内置 `node:sqlite`）。`tools/package-lock.json` 从原生基线锁收缩至实际依赖 JSZip 3.10.1、`@xmldom/xmldom` 0.7.13 及其传递依赖。本次仅迁移，不升级 XML 解析器；0.7.13 已过时，迁移测试只使用合成 EPUB，后续独立升级并做解析/安全回归。只处理可信来源、无 DRM 的文件。

先准备外部空输出目录，避免误写现有资源或状态库：

```sh
npm ci --prefix tools
mkdir -p /path/to/new-output
node tools/prepare-native-db.mjs --epub /path/to/book.epub --content /path/to/new-output/content.sqlite --state /path/to/new-output/empty_state.sqlite
node tools/prepare-native-db.mjs --idx /path/to/words.idx --dict /path/to/words.dict --dictionary /path/to/new-output/dictionary.sqlite --frequency /path/to/frequency.json
# 或：未加密 MDX 1.2/2.0、无压缩或 zlib 块
node tools/prepare-native-db.mjs --mdx /path/to/words.mdx --dictionary /path/to/new-output/mdx.sqlite
```

- 电子书可用 `--sample` 替代 `--epub` 生成合成内容；可选 `--dict` 是原生小词典 JSON 数组（`headword, lemma, freq_rank, brief_zh, detail_json`），不同于 COCA Web 对象。StarDict/MDX 的 `--frequency` 接受上节的 rank-only JSON 或原生带 `freq_rank` 的数组，不要将 Web COCA 词义对象当作排名。
- 原命令在生成 WDCT 内容数据库时会初始化指定的空 WDST 状态库，已初始化的旧库不会重写。**始终将这里的 `--state` 指向新目录里专用的空样本路径；不要传真实用户库。** 词典转换只写 WDDI 资源，不要求状态库。输入输出角色、路径保护、别名检测、原子替换、book_id 身份算法均保留原版。没有引入 V3 或旧同步兼容层。
- 迁移期 `python scripts/build_coca_dictionary.py`、`python scripts/build_frequency.py`、`node scripts/prepare-native-db.mjs` 是旧命令转发入口。07 收口后以本页的新入口为准。

## 合成自测与源版本对照（根目录）

```sh
node tools/test-native-tools.mjs
python tools/test-python-tools.py
# 如另有干净的历史检出，可同时核对真正的旧实现：
node tools/test-native-tools.mjs /path/to/old-ios9-native-a11b5bb
python tools/test-python-tools.py /path/to/old-main-aaede6d
```

旧原生检出需先在旧目录执行 `npm ci`。测试自动生成临时目录和样本、验证 EPUB 身份/章节/UTF-16 段落偏移、StarDict 命中和词频/评级，验证合成状态库保持不变，清理只属于本轮的临时数据；Python 使用真实 Excel 依赖及合成词频库，避免引入个人资料。另可在相同 Python 依赖环境下对照旧、新 `build_frequency.py --top-lemmas 100 --output <不同临时路径>` 的真实公开语料库输出，用字节比较确认复现。
