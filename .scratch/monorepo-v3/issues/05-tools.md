# 05: 迁移离线制库工具

**What to build:** 电脑端可独立制作电子书、词典与词频资源，供两个客户端按各自格式使用。

**Blocked by:** 02 建立单主干迁移入口

**Status:** cloud-verified

- [x] 提供从仓库根目录调用的示例，输入输出可指定至仓库外，保留迁移期旧命令转发。
- [x] 使用合成数据对照迁移前后的书籍身份、章节、词典命中和词频。无个人状态库写入。

证据：[工具迁移及对照运行](../../../tools/README.md)，A3候选 `0b2a766`、`1b5aa36`。原/新/wrapper 三路合成 EPUB identity、章节/offset、词典/词频、SQLite state 不变；Excel 与公开词频 top100 204 forms 字节一致。保留历史 xmldom 0.7.13，后续独立依赖升级。
