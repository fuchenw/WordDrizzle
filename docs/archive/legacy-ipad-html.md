# 恢复旧 iPad 单文件阅读器

这是恢复旧 HTML 的入口，不是日常开发入口，也不是 iOS 9 原生 App。无需把旧版 Web、生成的 HTML 或书和词典再提交一份；V3 客户端不接入旧版词书交换。

## 锁定来源

| 用途 | 不随分支名移动的提交 |
| --- | --- |
| 封存 / 默认恢复：历史 `ipad-ios9` 分支，含旧使用说明和真机记录 | [c059b0c6db4b1286c6b0a253fae12644aa22b9db](https://github.com/fuchenw/WordDrizzle/tree/c059b0c6db4b1286c6b0a253fae12644aa22b9db) |
| 交叉核对：`ios9-native` 工单基线中保留的轻量版 | [a11b5bb12e4e072969c9051244d27a53be788a18](https://github.com/fuchenw/WordDrizzle/tree/a11b5bb12e4e072969c9051244d27a53be788a18) |

两份快照的 `ipad/` 树都是 `50c2b9773d84f59c23ab4b1b9de993b960997b3a`；构建、预览、测试、基准、合成素材脚本及完整 npm 锁文件也逐字节相同。根 `package.json` 唯一差异为产品版本 0.0.0 → 0.8.0，不是阅读器更新。原生分支已更换 README，并删去了历史版的 `docs/WordDrizzle.md`，故保留上表第一个引用作为操作说明来源。可在同时含有两份提交的仓库复核（POSIX shell）：

```sh
old=c059b0c6db4b1286c6b0a253fae12644aa22b9db
native=a11b5bb12e4e072969c9051244d27a53be788a18
git diff --exit-code "$old" "$native" -- ipad package-lock.json scripts/build-ipad.mjs scripts/serve-ipad.mjs scripts/test-ipad.mjs scripts/bench-ipad.mjs scripts/fixture.mjs
git diff "$old" "$native" -- package.json
```

**离线保管。** SHA 是校验指针，不是备份。迁移清理前保留含这两份历史的 Git 备份；如果还没有，可在独立的完整克隆（不要浅克隆）里执行以下操作，仅在该克隆创建本地引用。不推送或删除远端分支。

```sh
git branch archive/legacy-html-c059b0c "$old"
git branch archive/legacy-native-a11b5bb "$native"
git bundle create ../worddrizzle-legacy.bundle archive/legacy-html-c059b0c archive/legacy-native-a11b5bb
git bundle verify ../worddrizzle-legacy.bundle
```

## 在空目录恢复和验证

从上一步的 bundle 克隆到一个**不存在的新目录**。若从 GitHub 恢复，把克隆命令的来源改为 `https://github.com/fuchenw/WordDrizzle.git`（不要指定浅克隆或单分支）。Git 只还原受版本管理的代码，不能恢复设备学习数据。

```sh
git clone --no-checkout ../worddrizzle-legacy.bundle legacy-html-restore
cd legacy-html-restore
git checkout --detach c059b0c6db4b1286c6b0a253fae12644aa22b9db
git rev-parse HEAD
npm ci --ignore-scripts
npm run build:ipad
# 选择锁文件指定的 Playwright 浏览器。Linux 如缺少系统库，先按 Playwright 要求安装。
npx playwright install chromium webkit
BROWSER_CHANNEL=bundled npm run test:ipad
```

- 使用 Node.js 22.12+ 或 24（本次为 24.24.0）。专用源码为 `ipad/{reader.ts,epub.ts,index.html,style.css,tsconfig.json}` 和上述四个 `*-ipad.mjs`。共享工具 / 依赖包括 TypeScript 5.8.3、JSZip 3.10.1（也内联到 HTML）、合成 EPUB 生成器 `scripts/fixture.mjs`；Acorn 8.19.2 审核 ES5，Playwright 1.65.1 跑测试。按该提交锁文件安装即可；不需要构建现代 React/Vite、SQLite 或原生 App，不要迁移整套旧 npm 依赖到 V3。离线重建需预先保存 npm 包缓存、浏览器及其系统库，Git bundle 不包含它们。
- 不给构建传参，不启用 `--with-dictionary`：单文件内嵌原创合成书 *Morning Walk*，不读私人词典或 EPUB。发布式阅读器是 `dist-ipad/index.html`，`WordDrizzle-TouchOpt.html` 与它相同；`WordDrizzle-TouchOpt-Bench.html` 是独立的合成基准页。不要在存有旧产物的目录中重建，脚本会替换同名文件。
- 自动验收必须看到 **Chromium 和 WebKit 两组** 测试结束且命令返回 0：包括 ES5、快速触控、目录/翻页、评级和重载恢复、坏书及合成 EPUB 导入。浏览器在临时上下文以回环 HTTP 运行，不读取设备数据，也不代表 iOS 9 真机验收。

## Safari、iFile 与旧数据

- **Safari 局域网试读**：在恢复目录执行 `npm run preview:ipad -- --lan`，在可信 Wi-Fi 下用 iPad Safari 打开打印的固定地址（默认端口 9090），读完停止服务。预览服务在 LAN 上无需认证，故只使用合成样本。无 `--lan` 时仅本机可看。这个方案不同于文件管理器直接预览；云端桌面 WebKit 不是旧 Safari。
- **iFile 的历史证据**：[原始记录 §轻量版](https://github.com/fuchenw/WordDrizzle/blob/c059b0c6db4b1286c6b0a253fae12644aa22b9db/docs/WordDrizzle.md) 记录了 iPad Air 2 经 iFile 传输、打开单文件和首轮触控对照；没有据此认定 iOS 9 Safari 全部通过。本次仅重建并跑合成样本；未对实体 iPad、iFile 或 Safari 重新验收。
- **不要清理旧设备数据**：保留原 HTML、文件名、书籍及同一站点地址；阅读位置以书名和字节数识别并存在原环境的 localStorage，换端口、查看器或文件后可能不可见。若需在设备上试验，先在旧客户端导出词书并保留设备独立备份；另传一份新命名的合成 HTML（例如 `WordDrizzle-Archive-Demo.html`）或使用独立预览地址。不要向旧学习库合并测试样本、清除站点数据或用词书 JSON 替代整机备份。
