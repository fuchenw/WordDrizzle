# 13 双端离线往返：云端证据 + 真机待验

**状态：Web 实际执行通过；双端真实往返仍待原生 Apple Foundation/iOS 运行及最终 iPad UI 验收。** 云端 Linux x86_64 无 Apple Foundation 运行时，arm64 iOS Mach-O 只能交叉编译，不能将 Linux SQLite 代测冒称原生运行。12 原始签名 harness SHA256 `44d97402447ca66d11a9645240e9564e4fe6ded829a3a6a6297142e71b3bfba0` 已复核一致。

## 场景与结论

- 基线 5fafa271a68d4f96f088c8bb1ecea88575283a25。实际 Chromium 先注入合成 Dexie v4 旧库，随后打开真实应用升级。旧数字 ID 1、3 为两端同源，ID 2 为不同内容；旧查词基数 Web7/iOS5 取 max，旧同源阅读 60 秒一次。实际 Web Vocab 无原书的 self-test 评级、Reader 点狗/河并评级，调用生产活动 API 跨午夜拆分毫秒及字数，为共享原句收藏、为另一句删除，删合成 EPUB 后仍保留读书记录。新 ID 由真实浏览器 CSPRNG 生成；事件时钟固定在同一合成毫秒，绝不替换正式逻辑。
- Web 真实 Settings 文件下载生成 `actual-web-before.json`；另以 reference 构造**仅预期**的 native 样本 `EXPECTED-ios-before.json`（预期占位 ID 与真实 native 将生成的随机 ID 不同），实际在 Web 文件选择入口执行预览、取消、确认、重开、重复导入和失败回滚（生产写入全部完成后故意抛错），保留本机书字节、标记和设备设置；实际 V3 输出不含本机位置键。正反导入顺序真实 UI 下载字节一致。Web 实际输出与 reference 预期完全相同。此步骤只证明 Web 和 reference 模拟，不证明原生。
- `ios9-native/tests/V3RoundtripHarness.m` 新增 `--offline-seed` / `--return`：分别从真实 SQLite 合成 v1 旧库迁移、调用生产 WDLearningStore 写入新评级/查词/no-book review/收藏/删除/跨午夜，调用实际 WDV3Plan 和 WDLearningReplace；真实备份读回比对、SQLite trigger 故障回滚、重复、重开验证及真实 JSON 输出。它只接受新建的合成独立目录；不作用于正常 App 数据。12 原模式保留。
- 新原生 harness 交叉编译及 ad-hoc SHA1 签名成功：thin arm64, iOS 9.0 target, SHA256 `c4f316f4c741919586687cb752cd08a16d85dfe60245deb632475b6ce7f01f15`，123312 B。源文件 SHA256 `178ef84bbd7e1b00085ba73106bb5b6e95ce918d6f7617706be23dbeac76d718`；生产 WDV3Exchange.m Git blob 4258fc81fdbbceee9d036e512e3694719ffb1361、WDLearningStore.m cb7c1fec42703f3863d83fd8085dbb8fba19a670。本次已排除旧 SDK 缺 `strcmp` 符号，仅在测试 harness 用 NSString 语义替代；无生产源码改动。SDK 自带部分 .tbd 标识 Simulator 的 warning，链接成功不代表运行验收。
- Shared reference 8/8；原生 host SQLite / Node 33/33（先安装独立 tools 与 native tests 锁依赖）与以下实际 Web 测试单独计证。不存在任何真实用户数据。最终 14/16 修改 UI 后需在集成节点复跑 Web 场景（如需更新按钮选择器仍必须实际点击，不可绕过 no-book review）。

## 云端已生成文件（不入 Git）

| 真实来源 | 文件名 | SHA256 |
| --- | --- | --- |
| 真实 Web 下载 | actual-web-before.json | 80362fc7a66afa30b4250d3e705111e726276fa9bc52787c815e0743b283bb76 |
| **预期模型**，不是原生下载 | EXPECTED-ios-before.json | 43fb3302a3079fdcb839842cb268eaa5ab2bd3846b751cfc8c79c5447c97aa0e |
| **预期** reference 合并 | EXPECTED-merged.json | 6efbc80783fb8af9e117f08551d8c50ca0add6ce40c3c55b85ff79e52aef69a5 |
| 真实 Web 导入**预期模型**后下载 | actual-web-after-EXPECTED-ios.json | 6efbc80783fb8af9e117f08551d8c50ca0add6ce40c3c55b85ff79e52aef69a5 |
| 真实 Web 正反次序导入**预期模型**重放 | actual-web-replay-of-EXPECTED-ios.json | 6efbc80783fb8af9e117f08551d8c50ca0add6ce40c3c55b85ff79e52aef69a5 |

合成交接 ZIP（仅以上五个 JSON、签名 harness 和 manifest）：52385 B，SHA256 `575fd6f8e9c7dc498765223d56c48774770195095b126e0d668caa76dcb576db`。

同源旧查词 + 两端新事件预期总 9；12-28 旧阅读 60 秒只计一次，跨日新段分别合并 2 秒、2 秒，字数 5、7。两个 tombstone 分别由不同端产生；删除正文不复活；独立评级/查词保留。真实 native 的随机事件 ID 不可用预期 ID 代替，实际回环必须按实际输出重新计算 reference。工具 `verify-roundtrip13.mjs` 明确拒绝任何名含 EXPECTED 的输入。

## 本地 Agent 一轮完成（真机执行后才标 DONE）

全程使用合成目录、独立浏览器 profile 和已签名的测试二进制。**不要安装/改写真用户数据库。** 以下 shell 示例在有 Node/Chromium 的工作站运行 Web，在有 Apple Foundation 的 macOS 或可运行 arm64 iOS 9 Mach-O 的授权测试设备运行 native。只传本轮合成文件。

1. Web：在最终分支 `cd web && npm ci && npm run dev -- --host 127.0.0.1 --port 3000`。另开终端运行
   ```sh
   BROWSER_CHANNEL=bundled node scripts/test-roundtrip13.mjs /path/to/new-web-synthetic
   ```
   应实际操作 Vocab no-book review、Reader 查词评级、下载并生成 **actual-web-before.json**；另外生成 EXPECTED 对照包，不能送入实际 native gate。Windows PowerShell 使用相应的 `$env:BROWSER_CHANNEL = 'bundled'` 和路径。
2. Native：如果本次最终生产源有改动，重编 harness，macOS Foundation 环境示例：
   ```sh
   clang -fobjc-arc ios9-native/tests/V3RoundtripHarness.m ios9-native/Sources/WDV3Exchange.m ios9-native/Sources/WDLearningStore.m -framework Foundation -lsqlite3 -o V3RoundtripHarness
   ```
   iOS cross toolchain 添加 `-target arm64-apple-ios9.0 -isysroot "$IOS_SDK" -fno-objc-exceptions -O2` 并使用项目现有签名方法。云端实际使用 iPhoneOS9.3 SDK、clang11、ldid `-Cadhoc -Hsha1` 空 entitlements。将实际 Web 文件传入真机合成 scratch；首先运行 `./V3RoundtripHarness /path/to/shared/fixtures > native-golden.json` 验证完整 shared valid/invalid；再运行
   ```sh
   ./V3RoundtripHarness --offline-seed /path/to/actual-web-before.json /path/to/new-ios-synthetic
   ```
   应输出 `actual-ios-before.json` 和 `actual-ios-after-web.json`，stderr 确认生产备份/失败回滚/重复/重开 PASS。首次命令要求输出目录不存在。原生文件由生产 Foundation 写出，字段键顺序按 shared canonical 规范化再比较，不要求 NSJSONSerialization 原始键排序。
3. 将这两个**实际原生输出**传回 Web 的合成工作目录。仍保持 Vite 本机测试服务，执行（当前目录 web）：
   ```sh
   V3_EXPORT_PATH=/path/to/actual-web-after-ios.json BROWSER_CHANNEL=bundled node scripts/test-v3-exchange-browser.mjs /path/to/actual-web-before.json /path/to/actual-ios-before.json
   V3_EXPORT_PATH=/path/to/actual-web-after-ios-roundtrip.json BROWSER_CHANNEL=bundled node scripts/test-v3-exchange-browser.mjs /path/to/actual-web-before.json /path/to/actual-ios-after-web.json
   ```
   文件选择/确认、反序、重复、下载均为真实 Settings 操作。两个输出不能事先存在，严禁把 reference 生成的文件冒充下载。
4. 将实际 Web 回包传回原 native 合成目录，继续同一真实 SQLite：
   ```sh
   ./V3RoundtripHarness --return /path/to/new-ios-synthetic /path/to/actual-web-after-ios.json
   ```
   应生成 `actual-ios-after-return.json`。工作站根目录以实际六个文件运行：
   ```sh
   node tools/verify-roundtrip13.mjs /path/to/actual-web-before.json /path/to/actual-ios-before.json /path/to/actual-ios-after-web.json /path/to/actual-web-after-ios.json /path/to/actual-web-after-ios-roundtrip.json /path/to/actual-ios-after-return.json
   ```
   要求 canonical convergence PASS、真实 SHA256、同源只计一次、相同数字 ID 不冲突、同毫秒各事件保留、跨日字数/时长守恒、两端 tombstone 不复活、无私有位置字段。
5. iPad **App UI** 最终人工验收（harness 不替代）：用独立合成 App 数据，从 Settings 导入实际 Web 文件 → 预览接受/取消各一次 → 导出原生真实文件再还给 Web，重复不增长；反向同样。确认无原书也可看句、评级复习；书架/原 CFI/书签/本机主题设置不变；拒绝 V2；核对本机可恢复备份。核对失败时无部分写入并能使用备份恢复。合成目录／profile 可留存作证，**禁止动正常设备资料**。记录客户端版本、实际文件 SHA 和真实失败恢复结果。仅原生实际输出 + 实机 UI 全部通过后才解除 13 的设备门槛。

云端无需 macOS/iPad 时仍可独立运行：`npm ci --prefix web`、`npm ci --prefix tools`、`npm ci --prefix ios9-native/tests`、`npm test --prefix ios9-native/tests`、`node --test shared/learning-v3.test.mjs`。这些是 Linux host 样本与静态检查，不是生产 Foundation 执行。
