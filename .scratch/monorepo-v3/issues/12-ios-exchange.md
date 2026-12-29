# 12: iOS 仅交换 V3 学习数据

**What to build:** 用户可从设置页和局域网导入入口预览、确认、取消、导出并恢复学习数据。

**Blocked by:** 10 iOS 升级本地学习库

**Status:** cloud-verified; Foundation/UI device pending

- [ ] 所有 JSON 交换入口严格拒绝 V2 和非法文档并说明原因，拒绝或取消时数据库不变。移除旧读写分支，独立 YAML 和 CSV 功能不受影响。
- [ ] 导出通过共享样本校验。预览列出新增、更新、跳过和冲突，确认前生成可恢复备份，写入失败不留部分结果。
- [ ] 重新打开核对实际写入、同一文件重复导入和乱序导入。书架、书签、阅读位置及设备偏好保持原样。

证据：[原生 V3 校验及导入备份](../../../docs/evidence/v09/12-native/README.md)，A2候选 `fe16920`；31/31 host回归、26 ObjC 单元真实ARM64 gzip二进制审计通过，Root合流15后重跑9/9。准确的生产 Foundation/SQLite 往返 harness 已交叉编译签名，Linux不能运行，设置页与LAN实际设备导入及往返留终验。
