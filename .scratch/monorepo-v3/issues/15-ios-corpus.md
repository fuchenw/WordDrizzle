# 15: iOS 个人语料卡片

**What to build:** 在生词本中查看不同来源的原句，逐句朗读、收藏和删除。

**Blocked by:** 10 iOS 升级本地学习库

**Status:** cloud-verified; physical UI/audio pending

- [ ] 从两本合成书收录同一词，例句分别显示正确来源。验证重复句、短语、无来源和无语音环境。
- [ ] 只有本机存在可验证位置时才提供返回原文。删书后卡片与收藏仍可用，同名异版不误跳。
- [ ] 验证收藏和删除在重开后保留，初次升级不按自动收录上限裁剪历史记录。

证据：[原生语料卡片与回跳验证](../../../docs/evidence/v09/15-ios-corpus.md)，A1候选 `c7d20fc`；30/30 native 数据测试、Theos ARM64 gzip .deb 静态审计通过。真实 UIKit 交互与设备语音未测，待终验。
