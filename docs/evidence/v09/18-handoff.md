# WordDrizzle 0.9.0 · 本地主控终验及升级/回退

**云端已实现，非正式发行，不代表实机通过。** 01/07 的主人实际工作树清点/切换、13 的真实原生往返与实体 iPad 的升级、交互、峰值内存仍是 **PENDING**。不以云端 Foundation 交叉编译、Linux SQLite 或 EXPECTED 文件替代。只在用户明确验收且批准后正式发布、合并主干或清理历史；本轮不创建正式 tag，不删除任何历史分支。

## 版本与可恢复来源

| 项目 | 锁定版本/提交 |
| --- | --- |
| 旧现代 Web 主干 | `aaede6d5a5e63969c515d2d0c36e3e97e6616af4` |
| 旧原生 | `a11b5bb12e4e072969c9051244d27a53be788a18`（相对 6ca982f 仅工单/路线图）；0.8.2 build10 |
| 封存 HTML | `c059b0c6db4b1286c6b0a253fae12644aa22b9db`，按 [恢复说明](../../archive/legacy-ipad-html.md) 独立检出，不迁入日常开发 |
| 07 迁移封板 | `be020e8d3042620fe0740a3e894b0a5317c3b6b3`，只有仓库重组、无未完成 V3 功能；以上三历史提交仍均可达 |
| 01–17 合流 | `6405cc5`，18 独立验收/元数据从此节点接力；最终候选 SHA 以本地主控收到的提交清单、锁文件和实际包 SHA256 为准 |
| v0.9 Web | 独立 npm 0.9.0，`web/` → `web/dist/`，不打包私有 public；不要求改原站点来源 |
| v0.9 iPad 原生 | 0.9.0 build11，`com.fuchenw.worddrizzle` / arm64 / iOS ≥9.0 / gzip Debian 包；与 Web 分别构建、分别选择发布节点 |

共享学习交换只有 V3（八表、精确身份/时间/去重、安全限制）；原书、CFI、进度、书签、文件路径、设备配置均不在交换 JSON。[协议](../../../shared/README.md)、[迁移入口](../../migration/entrypoints.md)、[基线与恢复](01-baseline/README.md)、[07 验证](07-integrate.md)、[13 真正往返](13-roundtrip/README.md)。

## 1. 先清点、保备份、再开始升级（本地主控）

- [ ] 核对本机三个历史提交、`git worktree list --porcelain`、每个工作树 tracked/staged/untracked/ignored 变更与当前分支。只记录类型和数量，原始文件名/内容不上传。不可把云端独立干净检出当作主人本机清单。包含旧根 public/data 与 Web 本地词频/StarDict、私人书籍、SQLite、浏览器站点库、私人工单、工具链。发现正在运行的 Agent、占用工作树或未提交内容先保全，禁止强制清理。
- [ ] 将 Git 历史（01/06 三提交恢复 bundle）和**完整私有数据**分开离线备份，计算校验和、在新空目录/测试 profile/独立设备备份中验证恢复，不覆盖原始资料。Web 保留原协议、主机、端口和浏览器 profile（`OpenDialectDB` 按 origin）；关浏览器后保完整 profile/IndexedDB。原生先退出 App，保 Documents/WordDrizzle 的书籍、字典、`user_state.sqlite`（包括仍需恢复的一致 WAL/SHM）、本机偏好与旧安装包；验证 SQLite integrity_check、抽查旧合成书位置和评级。旧 HTML 保原文件与原站点 localStorage。
- [ ] **旧 JSON 不兼容**：若唯一数据副本是 V1/V2/旧格式 JSON，必须在相应的旧客户端/旧合成工作区先恢复到本机库，再做完整备份，再升级本地数据库。不可拿 V3 的严格拒绝当成数据损坏或绕过解析，也不可期待 V3 JSON 能完整恢复书籍和位置。YAML 仅独立评级工具，CSV 仅本地导出。
- [ ] 在新空目录或独立 worktree 检出最终候选，记录完整 SHA 并核对祖先/审计文件 SHA；保持主人原 worktree 不变。实机前只使用合成书和测试库，不读/写正常用户资料。

## 2. 从同一干净候选独立构建和审计

根目录（Node 24、Python 3.12）：
```sh
npm ci --prefix web
npm ci --prefix tools
npm ci --prefix ios9-native/tests
python -m pip install -r tools/requirements.in
python tests/migration/test_entrypoints.py
python tests/migration/check_release_privacy.py
node ios9-native/scripts/smoke-guard.mjs
node --test shared/learning-v3.test.mjs
npm --prefix web test
npm --prefix ios9-native/tests test
node tools/test-native-tools.mjs
python tools/test-python-tools.py
make web
# 安装 Playwright bundled Chromium 及必要系统库后（合成数据）：
BROWSER_CHANNEL=bundled bash web/scripts/run-browser-gates.sh
```

Web 发布目录仅生产 build；前 3 项浏览器门使用生产 preview（完整 reader、语料、原句复习），后 4 项使用 Vite dev（真实 IndexedDB 迁移、备份故障、文件交换、13 Web 预期模型闭环、加载竞态），不允许把 dev 文件测试当生产发布。最终 03 的真实同源升级回归需另使用历史 Web 干净检出，执行 `BROWSER_CHANNEL=bundled node web/scripts/test-migration-origin.mjs <旧-main-绝对路径>`，对照升级前 v4、升级后 v6，位置、评级、原书字节和字典回退一致。不要复制/提交私有词典；Web 构建必须排除两套 public。

原生独立 `make native`（已验证的 Theos/SDK/clang 和签名工具；参见 [07](07-integrate.md)），先审计源，再审计实际 .deb：
```sh
node ios9-native/scripts/audit-ios9-deb.mjs --source-only --report /tmp/wd-source-audit.md
node ios9-native/scripts/audit-ios9-deb.mjs --deb /path/to/WordDrizzle-ios9-arm64.deb --report /tmp/wd-package-audit.md
sha256sum /path/to/WordDrizzle-ios9-arm64.deb
```
- [ ] 实际待装 .deb SHA256 必须匹配最终候选审计，不复用前序 0.8.x 包。18 最终原生候选实际 pinned Theos 0.9.0 build11 .deb SHA256 `32ad68780703440b20447b6a2da6595b07d7fde75604fccf1eefa9af8366fe11`（A2 版本节点 `72563c10356c2efffc2fe11f870acef88981b32c`；本组另建干净检出，独立重跑完整 packaged audit PASS，317 imports，实际 Info.plist 0.9.0/build11、固定 preinst SHA、payload 白名单及 gzip 成员逐项核对；如重建，审计实际新产物并核对新的 SHA）。确认 `control.tar.gz` 与 `data.tar.gz`（iOS 9 dpkg 无 xz 解压问题），静态审计为 thin arm64/MH_EXECUTE/iOS9.0、SHA1 ad-hoc 签名、预审 preinst、固定合成 sample SQLite（仅内容，非状态库），无私有字典/书籍/状态/SDK或其他生成物。
- [ ] `git ls-files` 隐私门、差异人工复查一起通过。新的 tracked privacy gate 只扫描 Git index 路径、模式、常见凭证模式；它不读取主人未跟踪资料，也不能替代任意秘密的人工审查。CI/授权单独一行 `/smoke` 仅离线门，仍不安装、不发布、不代表 iPad READY。此次未触发远端。

18 独立云端演练（6405cc5 上新增 CI 门）：tracked privacy 217 文件及 smoke-guard 51 原生文件 PASS（独立负向 fixture: 强制跟踪嵌套私书、非白名单 JSON、伪造凭证均拒绝且不打印匹配内容）；source-only audit PASS；迁移入口/ignore/CI路径 5/5；shared 8/8；Web 116/116、生产构建、7 组实际 Chromium（3 生产 preview + 4 dev）全 PASS；原生 host 36/36；原版历史 EPUB/StarDict 和 COCA/合成词频工具字节/语义对照 PASS。原生 host suite 因其中跨客户端 YAML/参考回归需 Web npm 依赖，先装三个独立锁；原生实际包构建不依赖 Web。CI 还在原生打包作业交叉编译生产 Foundation harness，标记为静态门而非设备运行。

## 3. 真机/实际客户端验收顺序（尚未全部通过）

1. Web 旧同源 profile 合成书升级：正常开书；重开原 CFI、书签、评级、阅读计数和偏好不动。无原书也见独立语料；收藏、单句删除和回跳（同名/异版/损坏身份不跳）；旧功能及 YAML/CSV 正常。V2、非法 UTF-8、重复字段拒绝，取消不写，故障回滚、备份可还原。启用原句复习可读真实原句/来源、词卡回退，揭晓/跳过不写，新评分一次一个 review（含同评级），重开保留。
2. iPad Air 2 iOS9.0：以授权合成独立 App 库先记录 0.8.2 旧实际性能和峰值；安装已审计 0.9.0 build11。确认旧运行进程已退出/实际新版本启动（不能只看安装成功），开同一本合成书、翻页、滚动、点词、字体/主题、评级、书签、进度和重开恢复、离线语音（无系统英语语音应明确不支持）。检查旧 SQLite 安全升级、保留原备份、拒绝旧 JSON、局域网和 Settings 文件预览/取消/确认；故障不留部分写入，备份可取回；删合成书后仍可浏览/收藏/删句及原句复习，回跳只认真实本机身份。
3. 执行 [13 六文件真实双向闭环](13-roundtrip/README.md)：用实际 Web 下载、native `V3RoundtripHarness --offline-seed`/ `--return` 真实运行产生的文件，再回实际 Web Settings 文件和实际 native；`tools/verify-roundtrip13.mjs` 对六个真实文件 canonical convergence/同源去重/同毫秒独立事件/跨日/双 tombstone/隐私。EXPECTED 输入不能通过；iPad App UI 文件交换也需另操作。没有 Apple runtime/iPad 的机器不能签掉此项。
4. 对比性能：同设备、同 OS/书/章节/字典和同字体，在旧/新安装之间记录冷/热开书耗时、连续 30 次点词/翻页的中位/P95、滚动平滑/可见停顿、峰值及退出后内存。用实际可用 iOS 观测工具或外部视频计时；记录工具、条件和数值，不把 Web 帧率/旧 iFile HTML 触控记录、合成延迟或主观估计当原生基线。旧版实测缺失时留 PENDING，不编造改善百分比。峰值 OOM/明显卡顿/退场残留、旧库损坏、交换不收敛或任何个人数据风险均阻止验收。
5. 主人/本地主控确认 01、07、13、18 待验项全部通过后才完成最终收口。放行前记录最终 commit SHA、版本、实际包 SHA、实机截图/日志与失败项。云端分批提交节点保留；不在中途删除分支、强推、直接覆盖 main 或正式发包。

## 4. 回退（数据格式升级不可直接原地降级）

任何失败：关闭当前 App/浏览器写入，先**另存当前新状态及失败证据**，不要只凭版本号回到旧代码使旧客户端打开新数据库；不要自动删除新 V3 数据。恢复旧代码/旧 0.8.2 安装包和升级前一致旧 profile/SQLite/书籍/偏好完整备份到隔离恢复环境，核验原有数据和可打开性，再由主人批准实际切换。09/11 的浏览器站内备份与 native verified SQLite snapshot 可辅助恢复；它们不是整机备份，站点清理会同时擦除站内备份。新学内容不能直接导给旧 V2 客户端，应保留独立 V3 库，待修正后续接。旧 HTML 另按永久 Git 引用恢复，不复活其日常构建或兼容层。

最终 main 切换仅在 owner inventory/真实验收及正式授权后实施：正常释放占用目标 main 的附加 clean worktree，确认原根无修改和已保全忽略资源，再按已审核的目标提交检出 main，恢复外部资源路径/原 origin。严禁 `git reset --hard`、`git clean -fdx`、`git worktree remove --force` 和远端历史删除。日常维护回到一个 main 常驻工作树，临时工作树仅按需使用；Web/原生独立发布。若有任何本机未决文件，先保留独立 worktree，不强行收尾。
