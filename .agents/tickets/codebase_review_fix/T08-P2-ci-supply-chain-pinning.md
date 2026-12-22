# T08 [P2]：统一 CI Workflow 第三方 GitHub Action 的 Commit SHA 固定

- **优先级**：P2（CI 供应链安全一致性）
- **状态**：OPEN
- **目标文件**：`.github/workflows/ci.yml`、`.github/workflows/nightly_smoke.yml`

## 1. 问题描述与源码依据

- `.github/workflows/ios9-native.yml` 已严格将 `actions/checkout`、`actions/setup-node`、`actions/upload-artifact` 全部固定到完整 40 位 Commit SHA（并注释对应 tag）。
- `.github/workflows/ci.yml`（L14, L17）与 `.github/workflows/nightly_smoke.yml`（L39, L83, L90, L97, L266, L274）仍使用可变 tag（`@v4`、`@v7`），且 `nightly_smoke.yml` 具备 `pull-requests: write` 与 `issues: write` 权限，存在供应链 tag 漂移风险。

## 2. 改造方案

1. 将 `ci.yml` 与 `nightly_smoke.yml` 中所有 `uses: actions/...` 替换为经过校验的完整 40 位 Commit SHA，复用 `ios9-native.yml` 已验证的 SHA（并查询/固定 `actions/cache` 与 `actions/github-script` 的稳定版本 SHA），在行尾保留 `# v4` / `# v7` 注释。
2. 核对两份 workflow 的 `permissions` 最小权限配置未被放大。

## 3. 验收标准

- [ ] `.github/workflows/*.yml` 中不再存在未固定 SHA 的第三方 Action 引用。
- [ ] 手动触发 `ci.yml` 与 PR `/smoke` 验证两份工作流正常运行。
