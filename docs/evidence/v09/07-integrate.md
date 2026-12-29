# 07 · 单主干迁移收口（云端门）

基线 e37b3d97b2d6f9cd5b648cfb3a25dc7675f92493。独立干净检出；01–06 已合入，08/V3 不在本节点。原生前史 a11b5bb 及旧 HTML c059b0c 均可达；原生迁移节点 7e70152 保留原生第二父。根 npm 包/锁及五个 scripts 转发已收回；只保留 web、ios9-native、tools 三套独立入口。各客户端版本均未更改（Web 0.0.0，原生 0.8.2 build10），独立标签方案只记入文档。

## 云端复验（Node24.24.0）

| 检查 | 实际结果 |
| --- | --- |
| npm ci --prefix web; npm --prefix web run typecheck; npm --prefix web test; make web | PASS · 105/105，生产构建 |
| 生产预览 + BROWSER_CHANNEL=bundled npm run test:browser（web/） | PASS · EPUB、主题、注音、书签、短语、自测、CSV、Stats、同步与备份 |
| BROWSER_CHANNEL=bundled node web/scripts/test-migration-origin.mjs OLD_MAIN_CHECKOUT | PASS · 真实前后切换同一来源的两个生产构建，书/评级/书签/CFI/DB version 不变，真实合成 COCA/StarDict 206、两条释义、旧根 public fallback、新目录完整对优先、拒绝混搭及私有导出 |
| npm ci --prefix tools; npm ci --prefix ios9-native/tests; npm --prefix ios9-native/tests test | PASS · 24/24，合成数据库/旧协议回归 |
| node tools/test-native-tools.mjs OLD_NATIVE_CHECKOUT; python3 tools/test-python-tools.py OLD_MAIN_CHECKOUT | PASS · 合成 EPUB/StarDict/SQLite 身份和状态保持、Excel COCA 去重排名、合成词频；与确切历史实现对照 |
| python3 tests/migration/test_entrypoints.py | PASS · 5 项（入口/忽略边界、CI 路径矩阵） |
| node ios9-native/scripts/smoke-guard.mjs; node --check tools/prepare-native-db.mjs; node ios9-native/scripts/audit-ios9-deb.mjs --source-only --report FILE | PASS；CRLF 临时目录审计与原报告一致 |
| 重编译链接全部 24 个 Objective-C 单元（01 native-link.sh、iOS9.3 SDK + clang11.1.0，目标 arm64 iOS9.0）并独立 gzip .deb 打包 | PASS · 真实 Mach-O、完整静态审计；手工 staging 包 SHA256 28f43319f9482e672a383ad2547f08c58bdb429ded173a25d529130d99978f0e |

| 根 make -j2 native（pinned Theos cdc3404953920f96877a4701ed083f64616d7d4c，官方 CI 同款 SDK/clang/ldid） | PASS · 实际完整编译、链接、伪签名及 gzip control.tar.gz/data.tar.gz，0.8.2 arm64 包全审计；SHA256 9275bfa21bc1a00734803f6aae99557c091d6d6468c99cb86c55f59725c65005，[实际 Theos 包报告](07-native-artifact-audit.md) |

根 native 使用 THEOS、THEOS_SDKS_PATH、THEOS_BUILD_DIR、THEOS_PACKAGE_DIR、ARCHS=arm64、TARGET=iphone:clang:9.3:9.0、WordDrizzle_CFLAGS（ARC、no-objc-exceptions、私有 clang module cache）、THEOS_PACKAGE_SCHEME 空值、PACKAGE_VERSION=0.8.2、TARGET_CODESIGN 与 WordDrizzle_CODESIGN_FLAGS（adhoc SHA1 + 空 entitlement plist）。云端缺 rsync，以 Debian 官方包哈希核对后解包到私有目录，clang 缓存改到私有目录；未安装到系统。Theos 警告 SDK stub 平台与未优化 plist，最终包静态门通过。没有正式发布/真机测试。

Web/native 路径 CI 独立，公共 tools/shared、根配置、工作流同时覆盖；PR 云端离线门不再构建旧 HTML，不替代 iPad 真机。YAML 解析及路径矩阵验证；实际使用工作流 source-only 与 package 两套 sparse-checkout 路径在隔离副本检出，源审计和 smoke-guard 均 PASS；未自行触发远端 Actions 或发布。

## 工作树演练和遗留

初始干净（唯一工作树）。临时增加 detached 工作树，生成被忽略的合成旧 public 资源，移动到独立备份并核验 SHA256（4dc3ab589dd64c231f2803ae68d81f7789c27a0d7efa021d39f8a174d00de45f）。确认无 tracked/untracked 内容后正常 git worktree remove（无 force）；worktree list 恢复为一条，备份字节一致。01 已验证三 refs Git bundle 恢复。未触碰旧资源和本机工作树。

待本地主控统一验收：真实主干/工作树清点（脏文件、忽略资源不能假设为零）、独立备份核验、确认无其他进程再安全换 main、实体 iPad 安装升级/交互/重开位置、真实资源读取。不得据此删除远端历史、强制清理、本机覆盖或正式发布。
