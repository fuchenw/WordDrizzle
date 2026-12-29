# 03 · 现代 Web 迁移验收

基线 `bce241f`（Web 源头 main `aaede6d5a5e63969c515d2d0c36e3e97e6616af4`）。仅迁移现代 Web，未取 native 分支旧 Web 或轻量 HTML。组件/服务/测试源码、构建配置与原锁迁入 web；原锁逐字节一致。根 npm 包只留临时命令转发/安装，Makefile 不变。Python 制库脚本仍在原处待 05 迁移；未修改 CI、原生、共享数据协议或工单。

## 云端结果（Node 24.24.0 / npm 11.21.3 / Chromium 1255）

| 入口 | 结果 |
| --- | --- |
| 根 npm ci → npm run typecheck → npm test → npm run build | PASS；105/105 |
| 根 make web | PASS |
| web/ 独立 npm ci → npm run typecheck → npm test → npm run build | PASS；105/105 |
| 根 npm run preview -- --host 127.0.0.1 --port 43184 --strictPort；APP_URL=http://127.0.0.1:43184 BROWSER_CHANNEL=bundled npm run test:browser | PASS：EPUB、主题、注音、书签、剪贴板、短语高亮、自测、CSV、Stats、同步与备份 |
| python3 tests/migration/test_entrypoints.py | 4/4 PASS |
| BROWSER_CHANNEL=bundled node web/scripts/test-migration-origin.mjs /path/to/01-old-main | PASS：此测试使用两个实际生产构建切换同一 origin；保存旧两章合成 EPUB 的书、查词评级、书签注释与 CFI，重开新版后这些记录及 IndexedDB version 精确一致。真实本地 COCA & StarDict 索引、206 Range 查词、两条释义与字典状态均通过。 |

根和 web 的 test 入口直接使用 Node --import tsx --test，避免 01 已发现的云端 tsx CLI IPC 监听限制，实现真正运行同一批 105 项测试。实际旧/新构建沿用相同浏览器数据库名、协议和默认端口，没有数据库迁移。真实私有资源不动：web/public 优先，旧 root public 可原地读取；禁止新版半个 StarDict 与旧版另半个组合；任意非白名单私人导出测试 404，生产构建不复制 public。新使用说明见 web/README.md。仅以临时浏览器和合成文件验证，不读取或修改所有者的真实浏览器或数据。

本轮 CI/root README 的最终归档收口属于 07；此处保留根 npm 兼容入口。未做实体 iPad 验收；没有推送远端或耗用本地 Codex。
