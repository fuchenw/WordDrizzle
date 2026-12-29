# WordDrizzle

一个离线英文 EPUB 阅读器：查词、记录熟悉度、保存原句、书签与阅读位置。现代 Web 和 iOS 9 原生 App 在一个长期主干 `main` 独立维护；暂时的开发工作树按需创建，完成后安全释放。

| 目录 | 用途 |
| --- | --- |
| [web/](web/README.md) | React/Vite 现代浏览器 |
| [ios9-native/](ios9-native/tests/README.md) | iOS 9.0 原生 UIKit/TextKit/SQLite App（arm64、rootful） |
| [tools/](tools/README.md) | 合成样本、离线制库、词典及词频脚本 |
| [shared/](shared/README.md) | JSON V3 学习数据协议、参考实现和共用合成样本 |

## 0.9.0 升级说明

Web 和 iOS 9 原生版（build 11）支持独立例句、逐句收藏与原句复习。Web 在生词本自测中启用 Original sentence first，iPad 在生词本选择「原句复习（当前筛选）」。

两端通过 JSON V3 交换学习记录和原句，来源书名可随例句传递。原书、书架、阅读位置、书签和设备偏好留在本机。升级前请备份本地数据库和阅读资料。**新版无法导入 V1/V2 JSON**，如果只保留了旧 JSON，请先用旧客户端恢复到本地库。

## 开发与验证

使用 Node.js 22.12+ 或 24，原生静态检查/测试使用 Node 24。Web：

```sh
npm ci --prefix web
npm --prefix web run dev
npm --prefix web test
make web
npm --prefix web run preview
```

在浏览器 Library 导入无 DRM EPUB。点词/选短语后评级；默认 A/S/D 切换注音和高亮，数字 1–5、W/I 标记熟悉度。维持原协议、域名、端口和浏览器配置即可保留现有 IndexedDB（OpenDialectDB）；开发地址默认 http://127.0.0.1:3000。词典必须是自己有权使用的资源，可在 [Web 使用说明](web/README.md) 中查看路径及旧资源兼容方式。勿将开发服务器暴露到公网。

原生在单独的 iOS SDK/Theos 构建环境中：

```sh
npm ci --prefix tools
npm ci --prefix ios9-native/tests
npm --prefix ios9-native/tests test
node ios9-native/scripts/smoke-guard.mjs
node ios9-native/scripts/audit-ios9-deb.mjs --source-only --report /tmp/worddrizzle-native-audit.md
make native
```

`make native` 需要 iPhoneOS 9.3 SDK、兼容 arm64 工具链和 Theos；可通过原生 Makefile 传入 SDK、工具链、打包及签名配置。它不需要 Web npm 依赖。构建后的 .deb 保留 gzip 格式并使用独立静态审计入口（`--deb PATH`）；Linux 审计不等同于 iPad 真机安装或性能验收。原生测试只使用合成数据。

Web 版本由 `web/package.json` 管理，原生版本由 `ios9-native/control` 和 Info.plist 管理。两个客户端可独立构建和发布。Web 与原生路径分别触发 CI，公共工具、共享协议和根构建配置变动由两端验证。

## 数据与协作

实际个人词书、EPUB、词典、学习库、SDK、输出及本机工单禁止提交。工作区迁移之前先独立备份并演练恢复，勿将学习 JSON 视为整机备份。

- [v0.9 工单看板（01–18）](.scratch/monorepo-v3/README.md)
- [产品路线图和 V3 边界](docs/ROADMAP-proposal.md) · [V3 交换规范](shared/README.md)
- [开发、版本与工作树恢复入口](docs/migration/entrypoints.md)
- [历史轻量 iPad HTML 的封存与恢复](docs/archive/legacy-ipad-html.md)，不再作为日常构建入口。
- [01 基线与恢复演练](docs/evidence/v09/01-baseline/README.md)，[03 Web 迁移](docs/evidence/v09/03-web.md)，[04 原生迁移](docs/evidence/v09/04-native/README.md)，[07 迁移总验收](docs/evidence/v09/07-integrate.md)。

人类作者主导规划与验收；云端实现按工单及依赖分批提交与回归检查。真实本机/iPad 验收由本地主控集中完成，未验收不宣布发布。
