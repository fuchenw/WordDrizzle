# T07 [P2]：离线间隔重复（SRS）复习调度与语音朗读增强

- **优先级**：P2（作为长期英语学习工具的核心记忆闭环增强）
- **状态**：OPEN
- **目标文件**：`ios9-native/Sources/WDStorage.h/.m`、`ios9-native/Sources/WDVocabViewController.m`、`ios9-native/Sources/WDOfflineSpeech.h/.m`、`ios9-native/Sources/WDSettingsViewController.m`

## 1. 背景与动机

当前 v0.8.0 已具备生词本筛选（`1–5 / w / i`）、顽固词排序（`lookup_count`）与自测模式（点击揭晓答案），但缺少基于遗忘曲线的**「今日待复习」**调度，用户面对数百上千生词时容易盲目从 A 刷到 Z。此外，`WDOfflineSpeech` 目前固定默认语速与单一美音偏好，不支持语速调节与英/美音切换。

## 2. 改造方案

1. **零 Schema 破坏的轻量离线 SRS 调度（基于已有字段推导，无需改 JSON v2 协议）**：
   - 利用现有 `vocab.rating`（1–4 级）+ `vocab.updated_at` + `vocab.lookup_count`（及 `vocab_events` 历史记录）在内存计算复习到期时间：
     - 默认间隔表（示例）：评级 `1` → 12 小时、评级 `2` → 2 天、评级 `3` → 6 天、评级 `4` → 15 天；`lookup_count >= 3` 的顽固词间隔减半；
   - 在 `WDVocabViewController` 顶部排序控件中新增 **「待复习」** 模式：优先展示已到期词条（按逾期时间与顽固程度排序），并在标题栏显示今日待复习计数；用户自测改评后自动刷新 `updated_at` 并进入下一轮间隔。
2. **离线朗读增强（`WDOfflineSpeech.m`）**：
   - 在 `NSUserDefaults` 增加 `wd.speech.rate`（慢速 `0.40` / 标准 `0.48` / 较快 `0.55`）与 `wd.speech.accent`（`en-US` / `en-GB`）；
   - 在设置页「阅读偏好」中提供对应切换项，自动回退已安装的可用系统英语语音包；
   - `dealloc` 中显式移除 `NSNotificationCenter` 监听以保持代码规范。

## 3. 边界条件与约束

- **不改动 `WDST` 表结构与 JSON v2 字段**，保证 100% 跨端兼容。
- `AVSpeechUtterance` 语速必须约束在 `[AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceMaximumSpeechRate]` 合法区间，兼容 iOS 9 数值范围。

## 4. 验收标准

- [ ] 生词本支持按「待复习 / 按词序 / 顽固词」三模式切换，到期词条可自测改评后自动移出待复习队列。
- [ ] 设置页可调节朗读语速与美/英口音偏好，未安装对应语音包时优雅回退不崩溃。
- [ ] 通过 `smoke-guard.mjs`、`audit-ios9-deb.mjs --source-only` 与云端编译审计。
