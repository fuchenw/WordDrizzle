# 06: 封存轻量 HTML 版

**What to build:** 保留最后可恢复版本，让轻量版退出日常开发。

**Blocked by:** 01 锁定迁移基线和恢复办法

**Status:** cloud-verified; physical iPad not repeated

- [x] 核对历史分支与原生分支轻量版文件差异，保留可追溯的归档引用、构建命令及恢复说明。
- [x] 在隔离目录从归档构建单文件并跑合成样本。列明专用与共享依赖，保留现有设备数据。
- [x] 区分 Safari 局域网方案与 iFile 实测范围，不引入旧同步协议兼容层。

证据：[归档与恢复说明](../../../docs/archive/legacy-ipad-html.md)。A3 候选 `8215aed`，隔离恢复单文件 154070 B；Chromium/WebKit、合成 EPUB/触控/翻页/评级/重开及 ES5 通过。完整 Git bundle 另存，SHA256 `01911475905ecf497703ace3b3e868e3ead7edc41b7188cec4a5a2129212a933`；本轮无 iOS9 真机操作。
