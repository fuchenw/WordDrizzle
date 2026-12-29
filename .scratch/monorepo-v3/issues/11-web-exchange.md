# 11: Web 仅交换 V3 学习数据

**What to build:** 用户可从设置页预览、确认、取消、导出并恢复学习数据。

**Blocked by:** 09 Web 升级本地学习库

**Status:** cloud-verified

- [x] 所有 JSON 交换入口严格拒绝 V2 和非法文档并说明原因，拒绝或取消时数据库不变。移除旧读写分支，独立 YAML 和 CSV 功能不受影响。
- [x] 导出通过共享样本校验。预览列出新增、更新、跳过和冲突，确认前生成可恢复备份，写入失败不留部分结果。
- [x] 重新打开核对实际写入、同一文件重复导入和乱序导入。书架、书签、阅读位置及设备偏好保持原样。

证据：[V3 Web 交换与恢复](../../../docs/evidence/v09/11-web-exchange/README.md)，A3候选 `1c6561b`。113/113 Node（含拒绝、stale、quota及注入回滚）、TypeScript/生产构建、3套真实 Chromium 均通过；Web真实 Settings 交换导出 harness 供13使用。YAML/CSV 独立保留。
