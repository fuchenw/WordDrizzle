# 18 · Web v0.9.0 最终云端交付门

主干集成基线 6405cc5；新独立干净检出。Web 发布候选版本 0.9.0（原 Web 迁移版本 0.0.0），只同步 Web package.json/lock 根版本元数据，依赖图未变。与 iOS 原生候选独立版本/构建，未打正式 tag、推送、发布或访问本机。历史 main aaede6d 的实际旧生产构建从 01 的独立旧检出复用，其后只有 01 证据文档提交，无 Web 代码变化。

## 实际 Web 门（合成数据、独立 Chromium）

Linux x86_64 / Node24.24.0 / npm11.21.3 / Chromium Playwright 1255。所有测试均退出 0。

| 入口（独立干净 Web，按锁 npm ci） | 实际结果 |
| --- | --- |
| npm ci --prefix web; npm --prefix web run typecheck; npm --prefix web test; make web | PASS；116/116，生产构建 |
| 生产 preview 后 cd web; BROWSER_CHANNEL=bundled npm run test:browser | PASS；EPUB、主题、注音、词书、查词评级、书签、重新打开、剪贴板、短语、自测、CSV、Stats、V2 拒绝、V3 交换、备份、大书/跨块/hover |
| 生产 preview 后 npm run test:corpus | PASS；两书同句不同来源、重复句/短语/未知来源、无语音环境、逐句收藏与删除重开、真实源 CFI、静默同 ID 内容替换及同名同尺寸异版拒绝、旧书相同字节去重 |
| 生产 preview 后 npm run test:review | PASS；默认旧模式、主动原句优先、无书复习、揭晓/跳过零记录、同评级实际鼠标双击只一条 review，删除后词卡回退、重开 SRS、真实 canonical 下载唯一 review 差异 |
| Vite dev 后 node scripts/test-learning-browser.mjs | PASS；真实 IndexedDB v4 升级故障回滚、重试及空库恢复，阅读器查词/评级/删书重开 |
| Vite dev 后 node scripts/test-v3-exchange-browser.mjs | PASS；两个真实浏览器 profile、实际文件选择/下载，V2/非法 UTF-8 拒绝、取消、正反序合并、重复/重开、本机原始数据保留 |
| Vite dev 后 node scripts/test-roundtrip13.mjs NEW_SYNTHETIC_DIR | PASS **Web 侧**；真正旧库迁移、无书复习、阅读器查词评级、活动、真实导出、备份失败/重试、导入 EXPECTED-ios 模型与实际 Web 下载；见 [roundtrip13.sha256](roundtrip13.sha256)，EXPECTED 文件明确不是原生输出，不可通过 native 门 |
| BROWSER_CHANNEL=bundled node web/scripts/test-migration-origin.mjs OLD_MAIN_CHECKOUT（旧、新两真实生产包，由脚本启动，不需要常驻 server） | PASS；同一 Chromium origin 中真正旧 main v4→v6（40→60）升级，原书二进制/本机 ID/旧 hash/读位置/书签/评级/设置完整一致；真实 migrationBackup 内原书字节/评级/书签一致，V3 原句/source/事件迁移。实际 legacy root COCA/StarDict Range 206、已有 local-dictionary 独立浏览器专测、web/public 完整对优先、半对和非白名单私人文件 404 |
| 从根，启动 production preview 后 APP_URL=http://127.0.0.1:4173 BROWSER_CHANNEL=bundled node docs/evidence/v09/18-web/two-browser-exchange.mjs NEW_SYNTHETIC_DIR | PASS；两个**不同真实 Chromium profile** 各自实际上传 EPUB、阅读位置、书签、主题，分别从真实设置导入合成初始文件、实际下载本人文件后再拿另一方真实下载文件互换。两边正反序且重复导入后的实际 canonical JSON 字节都精确收敛；重开后各自书二进制/CFI/书签/设备主题一致。见 [peer-actual.sha256](peer-actual.sha256)。这是 Web↔Web，**不是** iOS native 真机替代。 |

启动生产预览：cd web && npm run preview -- --host 127.0.0.1 --port 4173；dev 测试（需要 /services/db.ts）：cd web && npm run dev -- --host 127.0.0.1 --port 3000。每个命令前设 APP_URL 为对应地址、BROWSER_CHANNEL=bundled；未触发 GitHub Actions，本轮在云端独立 shell/Chromium 真实运行。

## 独立发布候选及隐私门

实际生产目录 web/dist：仅 10 个 index.html 与 assets JS/CSS 文件，共 743089 bytes；[逐文件 SHA256](dist.sha256)，manifest SHA256 **5df24cfc61c02bf2c3d171e772000c248fd0da99f4a833d23e2432e798078b40**。独立归档 WordDrizzle-web-v0.9.0.zip（240831 bytes；内含相同文件，无绝对路径），SHA256 **0b056896320e9cab41662e34d0f8eba31bdcd4c65fdeaa2bc54c975c074d532d**。归档逐字节回读、ZIP integrity通过；实际 dist 与 zip 在云端独立 build/evidence 目录，不将构建产物纳入 Git。

构建前故意放入两件合成私人哨兵（web/public/data/private-release-canary.json、web/data/private-release-canary.txt）；git check-ignore 命中、源码锁无私人数据，publicDir:false。实际产物无 public/data 路径或哨兵字符串、无旧绝对工作区路径；生产 preview 访问非白名单哨兵 HTTP404。无根 package.json/node_modules、无旧代码工作树或旧转发入口依赖；shared 协议是单主干允许的共同依赖，本地旧 root public 只作受控词典 fallback，不打入产物。用户真实词典/EPUB/学习库未被读取。

## 升级、限制与回退

- 保留原浏览器 profile 与原协议/主机/端口；新目录不意味着应改来源。实际 v4→v6 自动升级前，先保存完整可恢复的设备/浏览器原资料；同站内部备份不是整个浏览器/磁盘备份。旧 JSON V2 文件不能导入 v0.9；若唯一副本只在旧 JSON，先用旧客户端保全旧本地学习库，再在同源升级。V3 正常交换不传书/位置/书签/主题等本机字段。
- 先用隔离合成资料试验新增 V3 交换、语料和复习。没有本地英语语音/词典时会明确提示，不伪造解释；历史不可验证 CFI/书内容不可靠时回跳保守隐藏；无书仍可复习。云端测试为现代 Linux Chromium，不代表真实 Windows 浏览器配置/旧设备内存或 iPad 语音、触控。
- 回退必须使用**独立的原旧客户端与未升级的原浏览器资料副本**，不能用旧构建直接覆盖当前 v6 数据库、不能清掉站点数据、不能把同步 JSON 当设备恢复。V6 本地完整备份恢复先验证空/目标状态、保留 undo；如升级失败原版本事务回滚，先核验旧资料再决定恢复。真实资料库存与安全切换 main 由本地主控统一验收。
- 18 Web 门通过；实际 iPad 开书/滚动/点词/峰值内存、原生安装升级与 13 最终真实原生往返仍是本地主控待验收。禁止将 Web 或 EXPECTED-ios 模型冒充真机通过。无正式发布。
