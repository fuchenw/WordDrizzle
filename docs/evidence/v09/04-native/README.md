# 04 · iOS 9 原生迁移

云端候选基线 bce241f。原生来源 a11b5bb12e4e072969c9051244d27a53be788a18；索引与该提交对比，Sources、Resources、Makefile、control 和 layout 无差异（52 文件，包括原始文件 mode，原生目录不重复嵌套）。原生包名/bundle ID `com.fuchenw.worddrizzle`、应用路径、Documents/WordDrizzle 用户状态库相同；升级 preinst、gzip、arm64 均原样保留。

- 源检查：`node ios9-native/scripts/smoke-guard.mjs` 与旧根转发均通过，检查 47 源/头文件、样本 SHA、发布路径、索引的文件类型和私有目录；`node ios9-native/scripts/audit-ios9-deb.mjs --source-only` 通过。
- 运行态数据模拟：`npm --prefix ios9-native/tests test` 24/24（Node 24.24.0；05 工具候选 0b2a7665de4d570ea0c60784c04e6d8f09a983be 临时检入测试环境，未纳入 04），包括合成 EPUB、MDX/StarDict、查词、词频、跨书重新打开位置、UTF-16 锚点、实际 WDStorage SQL 增量迁移和旧协议数据验证。两项 YAML 测试调用当前现代 Web，而不是旧 Web 源。旧 V2 codec 仅存放在测试 reference；没有引入 V3 变更。
- 实际交叉编译：按 01 记录的 native-link.sh，从迁入的原生源码重新编译全部 24 个 .m，再链接为 thin arm64 Mach-O；iPhoneOS9.3 SDK + clang11.1.0，目标 iOS9.0。SDK stub platform warnings 与基线相同。使用原版 preinst、control、plist 和 sample，签名后手工 staging 为 gzip deb；不是执行 Theos 工作流。二进制完整审计通过，见 [artifact-audit.md](artifact-audit.md)。包 SHA f0d5096e13beacd41cbcb6d768e04c991ff3d222e2fc90a028b58d07f432bea8，产物仅留在云端临时目录。源和包不含私人资源。
- 局限：Linux 不运行 UIKit，数据层测试/链接/二进制审计不能替代真实 iOS 启动或触控；iPad Air 2 的真实安装升级、启动、开书、点词、退出重开位置保持必须在本地最终验收，不能标为云端设备通过。

07 合流后校验 canonical audit path（sparse checkout、CRLF replay 的复制路径需使用 ios9-native/scripts/），旧根脚本均为临时转发。
