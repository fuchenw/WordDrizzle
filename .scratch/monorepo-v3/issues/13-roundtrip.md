# 13: 验证双端离线合并

**What to build:** 用两端真实导出文件完成 Web 到 iOS 再回 Web，以及反方向的往返。

**Blocked by:** 11 Web 仅交换 V3 学习数据、12 iOS 仅交换 V3 学习数据

**Status:** cloud-prepared; real native roundtrip/device BLOCKED_BY_LOCAL_RUNTIME

- [ ] 两端分别离线修改同词和不同词，覆盖同秒评级、相同本地数字 ID、跨日阅读、历史同源记录、例句收藏与删除。
- [ ] 重复及乱序交换后对比规范化学习记录，查词和时长不翻倍，不丢独立事件，不复活已删例句。
- [ ] 异端没有原书也能复习。使用合成数据核验文件不含定位信息，记录失败恢复结果。

证据：[真实Web及合成模型、设备闭环清单](../../../docs/evidence/v09/13-roundtrip/README.md)，A3候选 `12f9b4a`。真实 Web 文件和界面反序/重复/回滚、共享8/8、native host33/33通过；生产原生 harness 交叉编译签名，Linux无Apple运行时，真实原生文件与6文件闭环未通过验证，**不得标 DONE**。交接ZIP SHA256 `575fd6f8e9c7dc498765223d56c48774770195095b126e0d668caa76dcb576db`。
