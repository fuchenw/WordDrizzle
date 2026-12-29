# 10: iOS 升级本地学习库

**What to build:** 升级原生 SQLite后，可在无书环境中查看旧词与独立例句，并继续添加新记录。

**Blocked by:** 04 迁入 iOS 9 原生客户端、08 锁定 V3 学习数据边界

**Status:** cloud-verified; native runtime/device pending

- [ ] 只转换本机存量数据。用空库、旧库、多例句、短语、缺失来源和中断重试样本验证。迁移失败可还原原库，重跑不重复。
- [ ] 历史拼接原句尽量无损拆分，来源不明留空，不给旧句虚构书名或时间。保留原始歧义文本。
- [ ] 新查词和评级产生稳定记录，重开可见。删书保留学习数据，本地进度和书签继续独立工作。

证据：[原生学习库与迁移审计](../../../docs/evidence/v09/10-native/README.md)，A2候选 `411cf82`。云端25 ObjC编译单元、ARM64 gzip .deb静态审计及模拟原库 SQLite 迁移、备份、回滚、重试通过；真实 Objective-C/UIKit/iPad 行为作为最终设备验收项，未声称通过。
