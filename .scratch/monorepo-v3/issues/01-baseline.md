# 01: 锁定迁移基线和恢复办法

**What to build:** 在干净临时工作树中复现两个客户端的现状，建立可回退的迁移起点。

**Blocked by:** None (can start immediately)

**Status:** cloud-verified; owner-device inventory and iPad acceptance pending

- [ ] 记录三条分支的实际提交、工作树及未提交清单。历史参考为 main aaede6d、ios9-native 6ca982f、ipad-ios9 c059b0c，漂移时先核对增量。
- [ ] 运行 Web 类型、单测、生产构建及原生现有检查，保存命令、环境、结果和未测项。用合成书记录查词、评级和重开进度基线。
- [ ] 清点忽略的资源、私人数据及本地工单，验证恢复演练。清单只写类别与数量，禁止提交私人内容。

云端门禁：[证据与复现场景](../../../docs/evidence/v09/01-baseline/README.md)；A1 候选提交 `377a904`。原生 24 个 Objective-C 编译单元、ARM64 gzip 包审计、Web 105/105 与真实 Chromium、SQLite 24/24、合成恢复演练通过。上述本机清单及实体设备项在最终验收补齐，不把云端输出当作本机数据。
