# 03: 迁入现代 Web 客户端

**What to build:** 在 web 子目录独立安装、开发、测试和预览现代客户端。

**Blocked by:** 02 建立单主干迁移入口

**Status:** cloud-verified

- [x] 以 main 为来源，迁移组件、服务、依赖锁、构建配置和浏览器测试，验证根入口与子目录调用。
- [x] 同一浏览器来源下原有学习数据仍可读。用合成 EPUB 验证导入、查词、评级、书签和重新打开。
- [x] 类型检查、单测和生产构建通过，浏览器预览能加载本地词典，不依赖旧工作树绝对路径。

证据：[真实浏览器与迁移测试](../../../docs/evidence/v09/03-web.md)，A1 候选 `afa6e59`。根及 web 独立 npm ci/typecheck/105 单测/build，make web；同源旧库 EPUB/评级/书签/CFI、重开和真实 StarDict/COCA 合成资源通过，旧新生产 dist 字节一致。
