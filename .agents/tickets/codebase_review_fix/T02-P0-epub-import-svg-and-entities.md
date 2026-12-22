# T02 [P0]：修复 EPUB / HTML / MD 导入解析缺陷（SVG 封面、HTML4 实体与边界问题）

- **优先级**：P0（直接影响市面真实 EPUB 2/3 书籍导入成功率与图文完整性）
- **状态**：DONE
- **目标文件**：`ios9-native/Sources/WDBookImportContent.m`、`ios9-native/Sources/WDBookImporter.m`

## 1. 问题描述与源码依据

1. **`<svg><image>` 封面与插图解析为不可达死代码**（`WDBookImportContent.m` L257–268）：
   - 第 260 行将 `@"svg"` 列入隐藏标签直接 `_hidden = _depth; return;`，导致第 268 行 `if ([name isEqual:@"image"]) [self image:...]` 永远不会执行，所有用 SVG 包裹封面/插图的标准 EPUB 均丢图。
2. **EPUB 2 常见 HTML4 命名实体导致 XML 导入失败**（`WDBookImportContent.m` L77–93）：
   - `WDParse` 剥离 `<!DOCTYPE ...>` 后仅替换了 `&nbsp;`。常见英文排版实体（`&mdash;`、`&ndash;`、`&rsquo;`、`&lsquo;`、`&ldquo;`、`&rdquo;`、`&hellip;`、`&copy;`、`&reg;`、`&trade;`、`&deg;`、`&eacute;` 等）会触发 `NSXMLParserUndeclaredEntityError`，整书导入失败。
   - 同时第 86–87 行对整篇文档扫描 `<!DOCTYPE`/`<!ENTITY`，会误拒绝正文或 `<![CDATA[...]]>` 内讨论 XML/HTML 语法的技术书；第 93 行也会误替换 CDATA 内的 `&nbsp;`。
3. **纯 HTML 导入无法提取 `<title>` 且 `</script`/`</style` 匹配过松**（`WDBookImportContent.m` L254–260, L341, L414–415）：
   - `WDHTML` 初始将 `events.body = YES`，而 `<head>` 又被视为隐藏标签，导致 `<head><title>` 永远提取不到。
   - 跳过 `<script>`/`<style>` 时仅查找 `</script`，未验证后续字符是否为 `>` 或空白。
4. **Markdown 章节拆分未排除围栏代码块**（`WDBookImportContent.m` L528–540）且 `WDReadPlain` 未处理 `EINTR`（L18）。
5. **Base64 内嵌图片解码拒绝换行符**（`WDBookImporter.m` L189）且 **`unlink(from)` 失败误报导入失败**（L357–362）：
   - `initWithBase64EncodedString:options:0` 会导致含换行的标准 Base64 `data:image/...` 静默解码失败。
   - `link(from, to) == 0` 成功后若 `unlink(from)` 失败，`ok` 变为 `NO` 报错，但后续 `removeItemAtURL:temp` 仍会删掉 `from`，实际书籍已入库。

## 2. 改造方案

1. **SVG 内 `<image>` 提取**：
   - 在 `WDTextEvents` 中单独跟踪 `_svgDepth`（或允许进入 `<svg>` 时不阻断 `<image>` 元素的属性读取，仅抑制 SVG 内部文本与非 `<image>` 矢量元素），确保 `<svg><image xlink:href="..." / href="..."/></svg>` 正常调用 `[self image:...]`，同时严禁执行 `<svg><script>`。
2. **EPUB 2 HTML4 实体安全映射与 DTD 扫描范围收紧**：
   - 在 `WDParse` 中仅在根元素 `<` 出现前的序言区（prolog）检查并剥离简单外部 `<!DOCTYPE ...>`、拒绝内部 DTD 子集 `[` 与 `<!ENTITY`；避免误杀正文或 CDATA。
   - 对非 CDATA 区间将常见 HTML4 命名实体映射为对应数值字符引用（如 `&#8212;`、`&#8217;`、`&#8220;`、`&#8221;`、`&#8230;`、`&#169;` 等），保留 XML 5 个内置实体（`amp/lt/gt/quot/apos`）原样不动。
3. **纯 HTML `<title>` 与标签结束边界**：
   - `WDHTML` 在遇到 `<head>` 时暂设 `events.body = NO`、离开 `</head>` 或进入 `<body>` 恢复，或放开 `<head>` 仅屏蔽非 `<title>` 子标签，使 `_docTitle` 正确收集标题；
   - 匹配 `</script` / `</style` 后必须确认紧跟空白或 `>`。
4. **Markdown 围栏代码块与 `EINTR`**：
   - 分章扫描时跟踪三反引号 ```` ``` ```` / `~~~` 围栏状态，忽略围栏内的 `#` 注释行；
   - `WDReadPlain` 读循环增加 `bytes < 0 && errno == EINTR` 重试。
5. **Importer Base64 与原子落盘逻辑**：
   - Base64 解码前剔除合法 ASCII 空白（`\r\n\t `）或校验后使用 `NSDataBase64DecodingIgnoreUnknownCharacters`（同时仍校验解码后为有效栅格图片头）；
   - `link(from, to) == 0` 成功后，若 `unlink(from)` 失败仅记录/交由 `[fm removeItemAtURL:temp]` 清理，不再把已成功入库的书误报为失败。

## 3. 边界条件与约束

- **严禁破坏 `book_id` 算法**：纯文本段落提取规则与 `scripts/prepare-native-db.mjs` 的 `worddrizzle.epub-text.v1` 必须保持逐字符一致（已有不含 HTML4 实体的标准 EPUB 3 书籍生成的 `book_id` 不得变化）。
- 严禁重新开启 `shouldResolveExternalEntities`（防止 XXE）。

## 4. 验收标准

- [ ] 含 `<svg><image xlink:href="cover.jpg"/></svg>` 的 EPUB 可正确提取封面与插图。
- [ ] 含 `&mdash;`、`&rsquo;`、`&ldquo;`、`&hellip;` 的 EPUB 2 书籍可成功导入且标点还原正确。
- [ ] 正文或 CDATA 中含 `<!DOCTYPE` 字样的文档不被误拒；独立 HTML 文件能提取 `<title>`；Markdown 代码块内的 `# comment` 不触发错误分章。
- [ ] 带换行的 Base64 内嵌图片可正确入库。
- [ ] 通过 `smoke-guard.mjs`、`audit-ios9-deb.mjs --source-only` 与云端编译审计。
