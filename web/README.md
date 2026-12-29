# WordDrizzle · Web 客户端

现代 React/Vite 阅读器；仅从迁移基线 main 迁入，不使用旧 iPad HTML 版本或原生分支中的旧 Web。

在本目录安装并启动（Node.js 22.12+ 或 24）：

```sh
npm ci
npm run dev
npm test
npm run build
npm run preview
```

迁移期间根目录的 `npm ci` 会安装 web 依赖，根目录的 `npm run dev/build/typecheck/test/test:browser/test:dictionary/preview` 转发相同命令；`make web` 仍可用。真正的依赖锁在 web/，构建产物在 web/dist/。

**原有数据不移动、不重置。** 同一个浏览器配置保持原协议、域名、端口（开发默认 http://127.0.0.1:3000，预览默认 4173），继续读 OpenDialectDB。自行换域名、端口或浏览器仍然会进入其他来源的数据；学习导出不是整机备份。

本地词典放在 `web/public/data/` 与 `web/public/<StarDict目录>/`，未迁移的仓库根 `public/` 仍可原地使用；不要求复制真实用户文件。Web 目录的词频/COCA 文件优先；同名 StarDict 的 idx、dict 必须为同一目录中的完整组合，新目录只放一个文件时查词应失败而不是串用老索引。Dev/preview 的 `/public/` 只处理白名单词典 URL；构建不复制私人资源。

验收：启动预览后运行 `npm run test:browser`；需要真正本地词典的 `npm run test:dictionary` 可使用有权使用的词典。两项测试支持 APP_URL 与 BROWSER_CHANNEL=bundled。仅使用合成数据验证迁移，先分别 build 旧 main 和本目录，再运行：

```sh
BROWSER_CHANNEL=bundled node scripts/test-migration-origin.mjs /path/to/old-main-checkout
```

此测试自动切换同一临时浏览器来源下的新旧构建，在临时目录生成双端字典，不触碰实际用户数据；需要已安装的 Playwright Chromium。它验证原书架、查词评级、书签和阅读锚点恢复，以及旧路径真实分段读取、新目录优先与禁止混搭字典对。
