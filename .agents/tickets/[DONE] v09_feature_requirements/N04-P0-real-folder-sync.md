# N04 [P0]：书架文件夹与实机 `Documents/WordDrizzle/books/` 子目录双向同步

- **优先级**：P0（用户在设备文件管理器里整理的子目录书籍目前完全不可见）
- **状态**：DONE
- **目标文件**：`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDBookshelfViewController.m`、`ios9-native/Sources/WDBookImporter.m`

## 1. 现状根因分析（源码核实）

1. `WDStorage.m` L1477 `bookCatalogWithError:` 调用 `contentsOfDirectoryAtURL:books` 时**只读取 `books/` 根目录的直接文件**，完全忽略子目录。
2. `WDStorage.m` L436–453 `WDOpenBook:` 强校验 `parentReal == booksReal`，哪怕拿到了子目录内的 `.sqlite` URL 也会被直接拒绝打开！
3. `WDStorage.m` L1388–1466 的文件夹新建、重命名、删除、移动书操作**仅写 `user_state.sqlite` 的虚拟 `folders`/`book_meta` 表**，与磁盘上的真实目录完全脱节。用户通过电脑/Filza 把书放进 `books/小说/` 或 `books/经济学人/` 后，App 里根本看不到这些书。

## 2. 改造方案（实机一级子目录为权威来源 + 状态库镜像同步）

### 2.1 目录扫描与安全白名单（允许 `books/` 根目录 + 一级真实子目录）
- 规定目录结构：
  - `Documents/WordDrizzle/books/*.sqlite` → 书架根目录书籍；
  - `Documents/WordDrizzle/books/<FolderName>/*.sqlite` → 对应文件夹 `<FolderName>` 内的书籍（忽略以 `.` 开头的隐藏目录与隐藏文件，一级子目录上限如 128 个，单目录文件上限合理边界）。
- **更新 `WDOpenBook(NSURL *books, NSURL *bookURL)` 安全校验**：
  - 允许 `parentReal` 等于 `booksReal`（根目录），**或者** `parentReal` 的父目录等于 `booksReal` 且子目录本身经 `lstat` 验证为普通目录（非符号链接、非隐藏目录、不含 `/` 或 `..`）。
  - 依然严禁指向 `books/` 之外的任意路径或符号链接。

### 2.2 双向同步规则（App 操作 ↔ 实机文件系统）
1. **刷书架发现实机子目录（磁盘 → App）**：
   - `bookCatalogWithError:` 枚举 `books/` 根目录及所有合规一级子目录；
   - 自动将磁盘上存在的一级子目录注册/同步到 `shelfFolders`（若 `user_state.sqlite` 的 `folders` 表尚无同名文件夹则补建，或直接以规范化目录名映射为文件夹身份）；
   - 位于 `books/<FolderName>/xxx.sqlite` 的书籍自动归属该文件夹（同步更新 `book_meta.folder_id`，不覆盖进度、封面和生词率）；
   - 位于 `books/xxx.sqlite` 根目录的书籍归属根目录（`folderID = nil`）。
2. **App 内文件夹操作同步落盘（App → 磁盘）**：
   - **新建文件夹**：校验目录名合法性（禁止 `/`、`\`、`:`、`.`、`..`、控制字符与重名）→ 在 `books/` 下创建真实目录 `mkdir(path, 0700)` → 同步写入 `folders` 表；
   - **重命名文件夹**：原子 `rename` 磁盘子目录 `books/<Old>` → `books/<New>`（目标不存在且合法）→ 同步更新 `folders.name`；
   - **删除文件夹**：先将该子目录下所有 `.sqlite` 文件安全移回 `books/` 根目录（若根目录已有同名文件则自动附加短后缀防覆盖，绝不删书！）→ 仅当目录已清空无残留时 `rmdir` 删除空目录 → 同步更新 `book_meta.folder_id = NULL` 并删除 `folders` 记录；
   - **移动书籍到文件夹 / 移回根目录**：将外部书的 `.sqlite` 文件（先确认无 `-wal/-shm/-journal` 侧车且非内置示例书）通过 `rename` 移动到目标真实目录 `books/<TargetFolder>/<filename>`（或 `books/<filename>`），再同步更新 `book_meta.folder_id`。

### 2.3 边界情况处理
- **内置示例书（`bookURL == nil`）**：无物理文件，不可移入真实磁盘子目录（或保持在根目录并提示）。
- **跨目录同 `book_id` 重复文件**：沿用确定性去重策略（例如按相对路径字典序稳定选取唯一项），避免书架重复显示。
- **收件箱导入（`WDBookImporter.m`）**：新导入的书落盘至 `books/<book_id>.sqlite` 前，需检查根目录及子目录中是否已存在相同 `book_id`，避免在子目录已有该书时重复导入到根目录。

## 3. 验收标准

- [ ] 在设备 `Documents/WordDrizzle/books/Fiction/` 下直接拷贝 `.sqlite` 书库，下拉刷新书架后自动出现「Fiction」文件夹且可直接打开阅读。
- [ ] 在 App 内新建/重命名/删除文件夹，实机 `Documents/WordDrizzle/books/` 下对应目录同步创建/改名/移除（删文件夹时书自动移回根目录不丢失）。
- [ ] 在 App 内把某本书移动到某文件夹，实机 `.sqlite` 文件同步移动至对应子目录，阅读进度与生词记录完全保留。
- [ ] 符号链接目录或 `..` 路径逃逸尝试被 `lstat` 严格拒绝。
- [ ] 通过 `smoke-guard.mjs` 与 `audit-ios9-deb.mjs --source-only`。
