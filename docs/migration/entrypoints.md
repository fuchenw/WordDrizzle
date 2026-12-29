# v0.9 单主干开发与迁移入口（07）

迁移基线：现代 Web 来自 `main@aaede6d5a5e63969c515d2d0c36e3e97e6616af4`；原生来自 `ios9-native@a11b5bb12e4e072969c9051244d27a53be788a18`，迁移节点 `7e70152` 保留完整原生第二父历史；历史 HTML 来自 `ipad-ios9@c059b0c6db4b1286c6b0a253fae12644aa22b9db`，[封存恢复](../archive/legacy-ipad-html.md)。更新后的主干无根 Web/旧 HTML 副本，无根 npm 或旧 scripts 转发。

| 入口 | 准备与运行 |
| --- | --- |
| Web | `npm ci --prefix web && make web`；独立使用 `cd web && npm run dev` / `npm test` / `npm run preview` |
| Native | `make native`（Theos/SDK/编译签名配置见原生 Makefile 及原生 CI，独立打包，不修改个人库）；独立测试见 [native/tests](../../ios9-native/tests/README.md) |
| Tools | [离线制库](../../tools/README.md)，独立 Node 与 Python 依赖和合成样本 |
| 工单与协议 | [18 张工单](../../.scratch/monorepo-v3/README.md)、[路线图](../ROADMAP-proposal.md)；08 建立 shared 下唯一 V3 交换契约和样本。07 不加入 V3 功能 |

根配置以及 tools/shared 变更同时触发两端 CI；只修改 Web UI 不触发原生包构建，只修改原生代码不触发 Web。原生数据测试引用的 Web 服务有原生回归触发。版本与标签独立，见根 README；Git 标签、正式发布、远端分支删除都不在迁移授权范围。

## 安全换主干（本机）

1. 先在每个独立 worktree 执行 `git worktree list --porcelain`、`git status --short`、`git ls-files --others --exclude-standard` 与 `git ls-files --others --ignored --exclude-standard`。仅在私有设备阅读文件名，外发只报告类别与数量；确认没有运行中的其他 Agent。
2. 将本机实际忽略的书籍/词典/学习库/私有工单和未提交改动独立备份（保留原文件和 Git refs）；验证哈希与空目录恢复。根 public/ 旧词典可继续原地读取，不需要移动或删除。仅推送代码不保全个人数据。
3. 已完成工作的临时检出须先检查干净及忽略文件已恢复验证，再优先切换到 detach 或通过 `git worktree remove <独立目录>` 安全移除。若 Git 拒绝移除、发现原始数据仍在目录内或另有开发任务，保留，不强制操作。确认没有另一个 worktree 占用 main 后，在根目录仅切换已验收的 main 并检查完整 SHA。不要执行强制清理、硬重置或删除远端分支。
4. 后续并行开发，按需用 `git worktree add -b feat/<独立任务> <未占用的相邻目录> <已验收主干SHA>`，完工提交/审核后再次核对状态与忽略文件（如 node_modules、个人资料）再安全释放。旧源可在新目录 `git worktree add --detach <空路径> <上述不可变SHA>` 独立恢复。
5. 单主干迁移尚未在真实本机执行。Git worktree 演练、构建和合成阅读数据不替代本机库存检查或 iPad 实机验收，最后必须由本地主控确认。

恢复资料：[01 三 refs + 四类合成文件恢复](../evidence/v09/01-baseline/README.md)；[旧 HTML Git bundle 与测试流程](../archive/legacy-ipad-html.md)。严禁清除既有浏览器数据库或在真实学习库上试验。
