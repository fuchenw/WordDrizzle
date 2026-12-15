# WordDrizzle 原生版：制书、传书与同步

适用于 `ios9-native` 的 iOS 9.0 原生 App，不适用于单文件 HTML。**只传书库和词典，不要覆盖 iPad 的学习库。** 第 4 节说明如何在云端编译和核对安装包；iPad 安装与实测仍留待主人在 N6 放行。

## 1. Windows 制库

在仓库根目录打开 PowerShell，用 Node.js 24 和锁文件安装依赖。下例的 `wd-transfer` 是仓库**外**的同级目录。个人书、词典、数据库、同步文件及备份都留在本地，不要提交或上传到 PR。

```powershell
node -v
npm ci
$wd = Join-Path (Split-Path -Parent $PWD.Path) 'wd-transfer'
New-Item -ItemType Directory -Force -Path "$wd\books" | Out-Null
node scripts/prepare-native-db.mjs --sample --content "$wd\books\walk.sqlite" --state "$wd\user_state.sqlite"
```

看到输出中的 `bookId` 和章节数后，把有权使用的 `coast.epub`、`words.idx`、`words.dict` 放到 `$wd`，分别执行：

```powershell
node scripts/prepare-native-db.mjs --epub "$wd\coast.epub" --content "$wd\books\coast.sqlite" --state "$wd\user_state.sqlite"
node scripts/prepare-native-db.mjs --idx "$wd\words.idx" --dict "$wd\words.dict" --dictionary "$wd\dictionary.sqlite"
```

- **每本书一个名字**：下一本同时换掉 EPUB 和 `--content` 文件名，复用同一 `--state`。若输出叫 `content.sqlite`，同样放在 `books/` 下。制书时可另加 `--dict` 指定书内迷你词表 **JSON**；不加时自备书不会自动附带释义。
- **大词典单独制一次**：只支持未压缩的 StarDict UTF-8 纯文本、32 位偏移索引。不要把 `.dict.dz` 改后缀冒充 `.dict`。需要词频时，在制词典命令末尾加 `--frequency "$wd\coca.json"`，格式见[跨端协议](../specs/cross-platform-schema-v1.md)。成功后核对 `entries`。

## 2. 传到 iPad

1. 首次进书架让 App 创建目录，然后退出 App。当前版本未开启 iTunes 文件共享。用已授权的设备文件管理工具找到 **WordDrizzle 实际创建的** `Documents/WordDrizzle/`（应用 ID：`com.fuchenw.worddrizzle`）。若设备把 Documents 映射到 `/var/mobile/Documents`，目标就是 `/var/mobile/Documents/WordDrizzle/`；若使用独立容器，请进该容器，不要另建一份同名目录。
2. **不要整目录覆盖。** 仅复制下表前两行的文件，保留普通文件及 App 的读写权限。换库前先备份原文件，传完核对大小，再重新打开 App。

| Windows 来源 | iPad 目标（相对上述目录） | 作用 |
| --- | --- | --- |
| `books\coast.sqlite` 等 | `books/coast.sqlite` 等 | 每书一个只读库，不再分子目录 |
| `dictionary.sqlite` | `dictionary.sqlite` | 可选的共享只读大词典 |
| **不传** | `user_state.sqlite` | App 管理的生词、原句与进度，绝不能用电脑上的空库替换 |

3. 下拉刷新书架，打开书，点词检查释义。只有内置示例时，先查目录和文件后缀；正文、分章完全相同的书按同一 `book_id` 只显示一次。共享词典没有命中时才查书内词表。

## 3. PC ↔ iPad 同步生词与进度

只交换 [JSON v1](../specs/cross-platform-schema-v1.md)，不交换书籍正文。文件含英文原句，请私下传输。先校准两端时钟；生词按 `word_key`、进度按 `book_id` 合并，`updated_at` 较新者胜，同时间保留接收端记录。缺少某条记录不会删除对端数据。

**iPad → PC**：书架 → 「导入同步」→「导出 JSON」，按弹窗文件名取出 `exports/export-*.json`，在电脑上另存为 `$wd\ipad.json`。PC 若有兼容 JSON v1 的导入入口，先备份再导入。本分支提供的是文件合并服务，不能假定 PC 网页已接入该按钮。

**在 PC 离线合并两份文件**：将已有 PC 版 JSON v1 导出另存为 `$wd\pc.json`。在同一 PowerShell 窗口运行以下命令，保留两份原件，只生成新的 `import.json`，不会写浏览器数据库。若目标已存在，先将旧文件另存。

```powershell
@'
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseNativeSync, mergeNativeSync, serializeNativeSync } from './services/nativeSync.ts';
const dir = process.argv[2];
const read = name => parseNativeSync(readFileSync(join(dir, name), 'utf8'));
const { merged, conflicts } = mergeNativeSync(read('pc.json'), read('ipad.json'));
const json = serializeNativeSync({ ...merged, source_platform: 'web', exported_at: new Date().toISOString() });
if (Buffer.byteLength(json) > 32 * 1024 * 1024) throw Error('Over 32 MiB');
writeFileSync(join(dir, 'import.json'), json, { flag: 'wx' });
console.log({ words: merged.vocab.length, books: merged.reading_progress.length, conflicts: conflicts.length });
'@ | node --import tsx --input-type=module - "$wd"
```

**PC → iPad**：将合并结果或单独的 PC JSON v1 导出复制成设备上的 `Documents/WordDrizzle/import.json`（不在 `exports/` 内）。在书架点「导入同步」→「备份并合并导入」。App 先写入只读 `exports/backup-*.json`，再以事务合并；核对弹窗的冲突数及备份名。备份失败不写库，单份文件及合并后的结果不得超过 32 MiB。重新导入旧备份仍按时间合并，**不是强制回滚**。

## 4. 云端编译与取包（无需 SDK Secret）

[原生工作流](../../.github/workflows/ios9-native.yml)先跑 `source-only` 源码审计，通过后才可运行 `package`。**只看到源码报告、打包任务显示 Skipped，或只收到评论验收通过，都不能证明已有安装包。**

- **本轮用 PR 自动编译**：在 `fuchenw/WordDrizzle` 内，从同仓功能分支向 `ios9-native` 提交 PR，改动命中工作流的触发路径后，查看 PR → Checks → iOS 9 native audit。Fork PR、目标为 `ipad-ios9` 的 PR 和普通 push 均不出包。
- **以后手动编译**：[GitHub 要求工作流存在于默认分支](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)。PR 验收合入后由主人单独将工作流同步到 `main`。届时在 Actions → iOS 9 native audit → Run workflow 选择含该工作流的 `ios9-native` 或功能分支，保留 `build_package` 勾选（默认开启）。取消勾选只做源码审计；选择 `main` 不出包。

Ubuntu Runner 从 [theos/sdks 固定版本](https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS9.3.sdk.tar.xz) 下载公开 SDK，校验 SDK 配置文件并将临时目录 `$RUNNER_TEMP/worddrizzle-ios9-private/sdks/` 传给 `THEOS_SDKS_PATH`。Theos 使用 iOS 9.3 SDK 编译 arm64，最低系统为 iOS 9.0，由 ldid 作 SHA-1 ad-hoc 签名。SDK 不进仓库或产物，任务结束时清理临时目录。

**核对产物**：在对应提交的 Actions 运行页确认两个任务均成功，在 Artifacts 下载并解压 `worddrizzle-ios9-arm64-*`。应仅有以下三份文件：

1. `build-audit.md`：确认显示 `Mode: packaged artifact (static audit, PASS)`，检查包内容、arm64 架构、最低系统版本、禁用 API 扫描和签名结果。
2. `WordDrizzle-ios9-arm64.deb`：只含合成样书的安装包，个人书库另按第 2 节传输。
3. `WordDrizzle-ios9-arm64.deb.sha256`：在解压目录运行 `Get-FileHash .\WordDrizzle-ios9-arm64.deb -Algorithm SHA256`，与校验文件和报告里的包哈希逐一比对。缺文件或哈希不符就停止。

云端出包和静态审计不证明可安装或能正常运行。**N6 仍须主人单独放行**，才在 iPad Air 2 安装、冷启动并实测阅读、查词和同步。
