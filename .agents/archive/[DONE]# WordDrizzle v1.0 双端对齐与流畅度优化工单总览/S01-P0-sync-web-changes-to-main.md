# S01 [P0]：纯 Web 增量改动精准回填 `main` 与双分支边界收敛

- **优先级**：P0（所有后续 `main` 线 PC Web 工单的前置地基）
- **目标分支**：`main`
- **状态**：TODO
- **目标文件**（共 10 个纯 Web 文件，从 `ios9-native` 精准同步）：
  - `components/Reader.tsx`
  - `components/Settings.tsx`
  - `services/db.ts`
  - `services/nativeSync.ts`
  - `services/stardict.ts`
  - `services/wordbook.ts`
  - `services/__tests__/core.test.ts`
  - `services/__tests__/nativeSync.test.ts`
  - `scripts/test-browser.mjs`
  - `package.json`（仅同步 Web 相关脚本/依赖，不引入 `build:ipad` 以外缺失脚本的死链）

## 1. 背景与边界风险

1. 上一轮 `T04`/`N05`/`T08` 的 Web 改动均提交在 `ios9-native` 分支，`main` 目前缺少：
   - Settings 页 JSON v2 导出 / 合并预览 / 自动备份 / 拒收 v1 UI；
   - Reader 标词同步写入 `db.vocab`（修复导出本书 CSV 为空）；
   - `wordbook.ts` 原型键安全与 `stardict.ts` 越界防御；
   - `nativeSync.test.ts` 与扩展后的 `core.test.ts`、`test-browser.mjs`。
2. **隐藏断链风险**：
   - `ios9-native` 上的 `.github/workflows/ci.yml` 强依赖 `scripts/smoke-guard.mjs` 和 `ipad/`，且 `main` 分支当前不存在 `.github/workflows/ci.yml`；
   - `services/__tests__/nativeSync.test.ts` 需核查是否引用了仅存在于 `ios9-native` 的 `scripts/prepare-native-db.mjs`（若引用，需将纯 JSON v2 测试与 SQLite 制库测试解耦，或在 `main` 上保持仅测试 `services/nativeSync.ts`，避免 `npm test` 报错）。

## 2. 实施步骤

1. 切至 `main` 分支，以 `git checkout ios9-native -- <file>` 精准提取上述 10 个纯 Web 文件（绝不合入 `ios9-native/`、`ipad/`、`scripts/prepare-native-db.mjs`、`scripts/smoke-guard.mjs`）。
2. 核查 `package.json`：移除 `main` 上不存在对应脚本的命令（如 `test:sqlite` 若依赖 `prepare-native-db.mjs` 则调整为仅跑纯 `nativeSync` 测试，保留 `dev` / `build` / `typecheck` / `test` / `test:browser` / `preview`）。
3. 核查 `services/__tests__/nativeSync.test.ts`：确认在 `main` 分支执行 `npm test` 时不依赖 `scripts/prepare-native-db.mjs` 或 `ios9-native/` 文件；如有跨目录依赖，将其拆分为 `nativeSync.test.ts`（纯协议测试，双分支共有）与 `nativeDb.test.ts`（保留在 `ios9-native`）。
4. 补充/核对 `main` 分支的纯 Web CI（若需在 `main` 增加 `.github/workflows/web-ci.yml`，仅跑 `typecheck` + `npm test` + `npm run build`，所有第三方 Action 固定完整 commit SHA）。

## 3. 验收标准

- [ ] `main` 分支工作树不含 `ios9-native/` 或 `ipad/` 目录。
- [ ] 在 `main` 分支执行 `npm run typecheck`、`npm test`、`npm run build` 全部绿色通过。
- [ ] 在 `main` 分支执行 `npm run test:browser`（配合 `vite preview --host 127.0.0.1 --port 4173 --strictPort`）通过。
- [ ] 验证 `Settings` 页可正常导出 JSON v2、预览合并并拒收 JSON v1；`Reader` 标词后导出本书 CSV 非空。
