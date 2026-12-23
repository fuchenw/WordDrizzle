# WordDrizzle 原生版：制库、传书与同步指南

适用于 `ios9-native`（当前 **v0.8.2**）的 iOS 9.0 原生 App，不适用于单文件 HTML。**只传书库、词典或词频表，切勿覆盖 iPad 上的 `user_state.sqlite`。**

## 1. Windows 离线制库（可选）

原生 App 已支持在 iPad 端直接导入 `.epub`（含图文与封面）、`.html`、`.md`。若需要批量转换大型 StarDict / MDX 词典或在电脑端预处理 EPUB，可在仓库根目录使用 Node.js 24（内置 `node:sqlite`）执行预处理脚本。下例的 `wd-transfer` 是仓库**外**的同级目录；个人书、词典、数据库、同步文件及备份均留在本地，禁止提交。

```powershell
node -v
npm ci
$wd = Join-Path (Split-Path -Parent $PWD.Path) 'wd-transfer'
New-Item -ItemType Directory -Force -Path "$wd\books", "$wd\dictionaries" | Out-Null
node scripts/prepare-native-db.mjs --sample --content "$wd\books\walk.sqlite" --state "$wd\user_state.sqlite"
```

预处理个人电子书或大词典：

```powershell
# EPUB 转单书内容库（WDCT）
node scripts/prepare-native-db.mjs --epub "$wd\coast.epub" --content "$wd\books\coast.sqlite" --state "$wd\user_state.sqlite"

# StarDict（未压缩 32 位 .idx + UTF-8 .dict）转共享词典（WDDI）
node scripts/prepare-native-db.mjs --idx "$wd\words.idx" --dict "$wd\words.dict" --dictionary "$wd\dictionaries\stardict.sqlite"

# 未加密 MDX 1.2 / 2.0 转共享词典（WDDI）
node scripts/prepare-native-db.mjs --mdx "$wd\dict.mdx" --dictionary "$wd\dictionaries\mdx.sqlite"
```

- **每本书一个名字**：下一本同时换掉 EPUB 和 `--content` 文件名，复用同一 `--state`。制书时可另加 `--dict` 指定书内迷你词表 JSON。
- **大词典与词频解耦**：StarDict 仅支持未压缩 UTF-8 纯文本与 32 位索引（勿将 `.dict.dz` 改后缀冒充 `.dict`）。可在制词典命令末尾附加 `--frequency "$wd\coca.json"`，也可直接把 Web 版的 `coca20000.json` / `frequency.json` 传至 iPad 作为独立词频表，格式见[跨端数据规范](../specs/cross-platform-schema-v1.md)。

## 2. 传到 iPad

### 方式 A：内置局域网 Wi-Fi 传书（推荐）

1. 打开 App → 右上角 **设置** → 开启「Wi-Fi 传书」，确认局域网地址及 4 位数字 PIN（或按需在可信局域网开启免口令模式）。
2. 在同一局域网电脑浏览器打开该地址，直接拖拽上传：
   - `.epub` / `.html` / `.md`：后台自动分章解析入库为 `books/<book_id>.sqlite`；
   - `WDDI` 词典 `.sqlite`：校验后自动放入 `dictionaries/`（上限 16 本）并实时刷新词典目录；
   - `frequency.json` / `coca20000.json`（上限 32 MiB）：在 iPad 端二次确认后原子替换独立词频表，不触碰学习库；
   - `import.json` / `wordbook.yaml`：在 iPad 端二次确认后先备份再合并。
3. 传书服务仅在前台启用且默认 10 分钟自动超时；离开设置页后，已接收完毕的文件队列会继续在后台完成入库。

### 方式 B：文件管理工具直拷

首次打开书架让 App 创建目录后，定位设备中 App 实际使用的 `Documents/WordDrizzle/`（应用 ID：`com.fuchenw.worddrizzle`）。**不要整目录覆盖**，仅复制下表前四行文件：

| Windows 来源 | iPad 目标（相对 `Documents/WordDrizzle/`） | 作用 |
| --- | --- | --- |
| `books\coast.sqlite` 或 `books\<文件夹>\*.sqlite` | `books/*.sqlite` 或 `books/<文件夹>/*.sqlite` | 每书一个只读内容库；支持一级子目录与书架文件夹双向同步 |
| `dictionaries\*.sqlite`（或 `dictionary.sqlite`） | `dictionaries/*.sqlite`（或根目录 `dictionary.sqlite`） | 多本共享只读大词典（上限 16 本），支持行间单选与详查多选排序 |
| `frequency.json`（或 `coca20000.json` 改名） | `frequency.json` | 可选独立词频表（上限 32 MiB），优先级高于词典内 `freq_rank` |
| 原始 `.epub` / `.html` / `.md` | `inbox/` | 放入收件箱后由 App 回到前台或刷新书架时自动解析入库 |
| **不传** | `user_state.sqlite` | App 管理的生词、来源书名、原句、统计与进度，绝不能用空库覆盖 |

## 3. PC ↔ iPad 同步生词、学习记录与词书

跨端同步**仅支持 [JSON v2](../specs/cross-platform-schema-v1.md)（`format_version: 2`）**，已彻底移除 JSON v1 兼容（导入 v1 会被明确拒绝）。不交换书籍正文，导出文件含英文原句请私下传输。同步前请校准两端时钟；生词按 `word_key` 取 `updated_at` 较新者胜出，`lookup_count` 独立取最大值，历史表按内容多重集去重，缺行永不表示删除。

- **iPad 端入口**：书架右上角 **设置** → 「词书与学习记录 / 同步」区，支持：
  - **导出学习记录 (JSON v2)** / **合并学习记录 (`import.json`)**（合并前强制写入只读 `exports/backup-*.json`）；
  - **导入/导出词汇评级 (`wordbook.yaml`)**（与 PC Web `words:` 格式兼容）；
  - **导出 Anki CSV（7 列）**：`Word,Rating,LookupCount,Brief,ContextSentence,BookTitle,UpdatedAt`，支持按学习中/顽固词筛选及增量导出。
- **PC Web 端入口（`main` 分支）**：顶部 **Data（设置页）** 已内置完整的 JSON v2 导出、合并预览、备份与无损导入 UI，以及 YAML/JSON 词书与 7 列增量 CSV 导出（Web 端交换生词、词汇事件与阅读会话，不覆盖本地书架进度）。
- **可选：在 PC 端离线脚本合并两份 JSON v2**：保留原件生成 `import.json`，不修改浏览器数据库：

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

将 `import.json` 通过 Wi-Fi 传书或复制到 `Documents/WordDrizzle/import.json` 后在设置页确认合并。单份文件及合并结果上限 32 MiB；重新导入旧备份仍按时间戳合并，**不是强制回滚**。

## 4. 云端编译与取包（无需 SDK Secret）

[原生工作流](../../.github/workflows/ios9-native.yml)先跑 `source-only` 源码审计（含 CRLF `control` 回归与 `preinst` 校验），通过后执行 `package` 交叉编译：

- **PR 自动编译**：从同仓功能分支向 `ios9-native` 提交 PR 且命中工作流路径时自动出包（Fork PR、普通 push 或目标为 `main` 时不出包）。
- **手动编译**：在 GitHub Actions → `iOS 9 native audit` → `Run workflow` 选择 `ios9-native` 或功能分支，勾选 `build_package`（默认开启）。

Ubuntu Runner 使用固定 SHA-256 的 Theos、LLVM 交叉工具链、`ldid` 与 iPhoneOS 9.3 SDK（自动修补 `liblaunch.dylib` 悬空符号）编译薄 `arm64` Mach-O（最低系统 iOS 9.0），采用 `gzip` 打包 `.deb`（兼容 iOS 9 无 xz/lzma 的 `dpkg`）并附带 `DEBIAN/preinst` 升级前安全停服脚本，由 `ldid` 完成 SHA-1 Ad-hoc 签名。

**核对产物**：确认 `source-only` 与 `package` 均成功后，下载并解压 `worddrizzle-ios9-arm64-*`，核对以下三份文件：

1. `build-audit.md`：确认显示 `Mode: packaged artifact (static audit, PASS)`，以及包结构、gzip 成员、`preinst`、`arm64` 架构、`LC_VERSION_MIN_IPHONEOS = 9.0.0`、禁用 API 扫描与签名结果。
2. `WordDrizzle-ios9-arm64.deb`：只含合成样书的安装包，个人书库另按第 2 节传输。
3. `WordDrizzle-ios9-arm64.deb.sha256`：运行 `Get-FileHash .\WordDrizzle-ios9-arm64.deb -Algorithm SHA256` 与校验文件和审计报告逐一比对，哈希不符即停止安装。
