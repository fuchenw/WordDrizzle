# 18: 验收 v0.9 双端交付

**What to build:** 从单主干干净检出完成两端升级、交换、原句复习和独立发布演练。

**Blocked by:** 07 验收单主干并收回旧入口、13 验证双端离线合并、16 Web 原句优先复习、17 iOS 原句优先复习

**Status:** cloud-prepared; owner local and real iPad verification PENDING

- [ ] 以实际客户端验证旧本地库升级、V2 文件拒绝、离线双向合并、删书后复习及本机恢复。复查发布包不含私人资源。
- [ ] 对照迁移前基线记录 Web 回归和 iPad 真机开书、滚动、点词与峰值内存。未测项明确列为待验收。
- [x] 交付版本对应关系、升级提示、已知限制和回退说明。明确旧 JSON 文件不能导入，升级前保留本地原库。

云端最终候选代码基线 `813cf4d`（18 native `ed3ae75`、审计 `58661fc`、Web `813cf4d`）。[本地主控终验清单](../../../docs/evidence/v09/18-handoff.md)；[Web 实际构建与双浏览器](../../../docs/evidence/v09/18-web/README.md)；[原生候选实际构建](../../../docs/evidence/v09/18-native/README.md)。Web 0.9.0、原生 0.9.0 build11；Web 116/116、7 Chromium gates、原生 host36/36、shared8/8、迁移5/5、真实 Theos 26单元及 arm64 gzip 静态审计通过。真机 Foundation 六文件往返、实际 iPad 开书滚动点词峰值、本机资料/工作树盘点及安全切换尚待，不能标 DONE。未推送、未正式发布、未删历史。
