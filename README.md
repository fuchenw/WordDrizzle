# WordDrizzle

一款在浏览器本地运行的英文 EPUB 阅读器。阅读时可以点词查义、标记熟悉度、给短语加高亮，也可以带着自己的词书换一本书继续读。

| 分支 | 使用场景 |
| --- | --- |
| [main](https://github.com/fuchenw/WordDrizzle/tree/main) | 现代浏览器，完整的 EPUB 阅读、进度、注音和词书管理 |
| [ipad-ios9](https://github.com/fuchenw/WordDrizzle/tree/ipad-ios9) | 面向 iOS 9.0 Safari 的轻量文字版，生成单文件 HTML |

## 开始阅读

安装 Node.js 22.12+ 或 24，然后运行以下命令。

```sh
git clone https://github.com/fuchenw/WordDrizzle.git
cd WordDrizzle
npm ci
npm run dev
```

打开终端显示的地址。在 **Library** 选择 **Import EPUB**，导入一本无 DRM 的英文电子书。点开书籍，选中单词或短语后标记熟悉度。在 **Data** 中调整阅读等级、颜色、快捷键和词书。

- 默认快捷键 `A` 开关注音，`S` 开关词频高亮，`D` 开关词书高亮。
- 鼠标悬停于单词时，按 `1` 到 `5` 评级，`W` 标为已掌握，`I` 忽略。后两种状态隐藏注音。
- 支持 JSON 与简易 YAML 词书。导入会替换原词书，建议先导出备份。无有效词条的文件不会覆盖已有记录。

## 本地词典

**仓库不附带词典、私人词书或电子书。** 无词典也能阅读和标词。需要行间释义、词频高亮或查词时，可自行准备有权使用的数据。

| 文件 | 用途 |
| --- | --- |
| `public/data/coca20000.json` | 以小写原形为键的 JSON 对象。每个值包含 `lemma`、从 0 到 4 的 `level` 和字符串 `definition` |
| `public/<folder>/<baseName>.idx` 和同名 `.dict` | 可选 StarDict 词典。目录与文件名在 `constants.ts` 的 `AVAILABLE_STARDICTS` 中配置 |

StarDict 需要按小写词头排序的 32 位索引和 UTF-8 纯文本释义。首次查询加载索引。支持 HTTP Range 的服务器只传输命中词条的释义，否则可能下载完整词典。添加文件后刷新页面。

`npm run build` 先检查 TypeScript，再把应用编译到 `dist/`。构建不会复制 `public/`。若在自己的服务器上使用词典，请在构建后单独放入 `dist/public/` 下的对应目录。请勿公开提供无权分发的数据。

## 数据与隐私

书籍、阅读位置、标注和词书存放在当前浏览器的 IndexedDB。为保留旧版用户的数据，数据库继续使用 `OpenDialectDB`。使用原有协议、主机、端口和浏览器配置即可读取原书架。更换设备或清除网站数据前，请另行保留原书并导出词书。词书导出不包含阅读进度和标注。

本项目不需要 API 密钥。开发服务默认只监听本机。不要将开发服务暴露到公网。请将本地资料放在已忽略的 `data/` 或 `public/` 下，提交前检查文件清单。

## 开发与验证

- `npm test` 覆盖设置事务、词书解析、词形处理和词典索引。
- `npm run test:browser` 需要已启动的开发服务和本机 Chrome。默认访问 `http://127.0.0.1:3000`，可用环境变量 `APP_URL` 和 `BROWSER_CHANNEL` 覆盖。测试会生成临时 EPUB 并使用隔离的浏览器会话。
- `npm run preview` 预览生产构建。

`components/` 包含书架、阅读器和设置界面。`services/` 将 IndexedDB 事务、设置归一化、选区、注音排版、词书和词典索引分开。React 按需加载阅读器与设置页面，Tailwind 样式在构建时生成。
