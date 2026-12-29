# v0.9 迁移入口（工单 02）

迁移从 `main@aaede6d5a5e63969c515d2d0c36e3e97e6616af4` 建临时集成分支。Web 只取这个 main。原生源为 `ios9-native@a11b5bb12e4e072969c9051244d27a53be788a18`；它附带的旧 Web **不迁入**。旧 HTML 另在 `ipad-ios9@c059b0c6db4b1286c6b0a253fae12644aa22b9db`，不作为现代 Web 的来源。

| 从仓库根运行 | 迁移前 | 对应客户端迁入后 |
| --- | --- | --- |
| `make web` | 构建根目录的现代 Web；旧 `npm ci && npm run build` 仍可用 | 优先使用 `web/package.json`；在 `web/` 中 `npm ci` 后构建，亦可直接在该目录 `npm run build` |
| `make native` | 明确报出原生来源，不构建其他客户端 | 调用 `make -C ios9-native package FINALPACKAGE=1`；需要原生工程既有的 Theos、SDK 与打包工具，不依赖 Web 的 npm 包 |

两个入口都不会自动切换分支、抓依赖或安装到设备。Web 先在相应目录安装锁定的依赖。没有 GNU Make 的 Windows 机器可直接在对应 Web 目录运行 npm。测试根分流与忽略边界：`python3 tests/migration/test_entrypoints.py`（Git、Node/npm、GNU Make，无需 SDK）。

**工单 04 的历史保全。** 在临时集成分支单独保留原生来源的 parent（例如 `git merge --no-ff --no-commit -s ours <上述原生完整 SHA>`，注意不是 `-X ours`），再从该 SHA 按清单取 `ios9-native/` 和审计需要的文件。提交前对照当前第一父检查 staged 文件列表，不取原生分支的根 Web、包锁、旧 HTML 或整套旧工作流；仅保留经审核的迁移文件。提交后核对第二父就是原生 SHA、`git merge-base --is-ancestor <原生 SHA> HEAD` 成功，并按原路径追溯原生文件。不要 squash/cherry-pick 丢掉这个合并节点的第二父。

**恢复。** 任一来源仍可独立检出：在外部新目录运行 `git worktree add --detach <未占用目录> <完整 SHA>`。在现代 Web 来源按旧命令构建；在原生来源使用其原有 `make -C ios9-native package FINALPACKAGE=1`。无需重置当前目录或动既有私人数据。只用生成的样本做回归。私人书籍、词典、导出文件、SDK、构建产物放在被忽略目录或仓库外；只有审核过的共享协议/合成样本、锁文件及原生内置样本应该提交。
