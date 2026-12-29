# 15 · iOS 个人语料卡片（云端门）

基线 e7f31f9。仅修改 WDVocabViewController.m 及已有 learning-storage.test.mjs；复用 WDStorage V3 读取/收藏/删除 API、WDOfflineSpeech 与原生阅读器，不改变存储、交换、构建、评级/复习算法或目录登记。

- 生词本普通点词条进入个人语料；现有自测揭晓后也有独立入口。词条预览从活跃 V3 卡片读取，不再复用 v2 原始 context，避免删除后在列表复活；V3-only 有句未评级词条也可见，不虚构熟悉度。集成 12 的轻量 learningCorpusTermsWithError 与 learningCorpusMatchingTermIDsForQuery，支持来源/原句搜索；10-only 运行可从 V3 snapshot 回退读取。
- 每个实际句 ID 独立展示原句、来源或未记录、逐句朗读（复用离线已安装英语语音，可显式显示语音不可用；超长句遵循既有节选提示）、收藏和确认删除。仅写对应 ID，保存后重查活跃卡片；没有按自动收录上限裁剪旧历史或任意删除其它语料。重复相同文本/来源沿用协议身份；相同文本来自不同书名分别展示，同名异版不以标题或字符串猜测位置。
- 回跳控件隐藏到后台实际验证通过；只用本机 local_locations 对应的已验证书籍 ID（源哈希）、实际章索引、UTF-16/composed anchor、匹配词/短语与当前内容中同一 anchor 的 NFC 原句，点击时重新打开书并再次验证；若文件消失/内容或位置变化，则不跳，仍保留朗读收藏等能力。无可靠本机位置、缺原书/不同版/导入记录均不猜测。

## 实际云端检查

- Node 24.24.0：npm --prefix ios9-native/tests test，30/30。两项新增 fixture 使用现有原生实际 DDL/实际 WDLearningSentences 读取 SQL，核对两来源/同源重复/短语/无来源、203 条历史无截断、收藏优先、真实 SQLite 关闭重开、删除 tombstone/本机 anchor 清理。回跳同名异版、缺书、正文变更和位置错误使用主机合成模型；并静态锁定 ObjC UI/验证/朗读降级接线。UIKit/AVSpeech 实际运行并非这些测试的证明。
- iOS 9.3 SDK + pinned Theos 及既有工具链：根 make -j2 native 完整构建 gzip 0.8.2 ARM64，iOS 9.0 最低版本；包完整静态审计 PASS，SHA256 a0c05476abbc39accdf597d38a8bd45dd058a1e8bba26731fd8c6cc8c03658cb。smoke-guard/source-only PASS（49 个 native 源/头文件），无本地 Codex/远端推送。
- 真实 iPad 验收仍需：两本合成同名不同内容书记录同词和短语，检查独立来源/重复/无来源，收藏后杀进程重开，再删书、同名异版不能错误跳转；点击已验证真实位置应回到所选词出现处；移除语言语音时反馈不可用。真实屏幕/触控/语音未在 Linux 运行。若当前词典无法重新确认某收录词的原形或位置，回跳保守隐藏；卡片内容仍可用。
