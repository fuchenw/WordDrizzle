# WordDrizzle 原生版：制书、传书与同步

适用于 `ios9-native` 的 iOS 9.0 原生 App，不适用于单文件 HTML。**只传书库和词典，不要覆盖 iPad 的学习库。** 以下是操作说明，不代表已用 Apple SDK 编译、安装或在 iPad 上验收；这些工作留给主人在 N6 放行后执行。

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

## 4. N6 放行后：仅仓库主人手动出包

平时只跑源码审计，不需要 SDK。**不在 PR 中配置密钥或启动出包。** 主人完成审阅并合入后，确认默认分支已登记 [iOS 9 native audit](../../.github/workflows/ios9-native.yml)，否则 Actions 可能没有手动入口。实际构建只能选择受保护的 `ios9-native`，不能选择默认分支或功能分支。

1. 在仓库 Settings → Environments 创建 `ios9-licensed-sdk`，只允许受保护的 `ios9-native` 部署，并配置人工审批。仅当许可允许在该环境使用时，准备自有 SDK 的私有 tar 包，根部只有一个 `iPhoneOS9.0.sdk` 至 `iPhoneOS9.3.sdk` 目录，归档不超过 1 GiB。不要把 SDK 放进仓库或构建产物。
2. 在该环境添加两个 **Secrets**：`WORDDRIZZLE_IOS9_SDK_URL`（短时私有 HTTPS 直链，直接返回 200、不重定向）、`WORDDRIZZLE_IOS9_SDK_SHA256`（对归档执行 `Get-FileHash .\ios9-sdk.tar -Algorithm SHA256` 所得的 64 位十六进制值）；另加 **Variable** `WORDDRIZZLE_IOS9_SDK_HOST`（仅域名，不含协议和路径）。
3. 由仓库主人在 Actions → iOS 9 native audit → Run workflow 选择 `ios9-native`，勾选 `build_package`，确认提交与环境审批；重跑也必须由主人发起。单有源码报告不代表已生成安装包。
4. 应从对应运行的 `worddrizzle-ios9-arm64-*` 产物中取得 `WordDrizzle-ios9-arm64.deb`、同名 `.sha256` 和 `build-audit.md`。先看审计报告，再用 `Get-FileHash .\WordDrizzle-ios9-arm64.deb -Algorithm SHA256` 核对校验文件。缺文件或哈希不符则停止。安装包只带合成样书，个人书库另按第 2 节传输。
