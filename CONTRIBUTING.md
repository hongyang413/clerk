# 参与贡献（Contributing）

感谢关注 **书记员（Clerk）**！无论是报告问题、完善文档、提出新想法，还是提交 Pull Request，都非常欢迎。

---

## 报告问题与功能建议

- **报告 Bug**：请使用 [Bug Report 模板](.github/ISSUE_TEMPLATE/bug_report.md)，尽量提供 macOS 版本、芯片与内存规格、复现步骤，以及脱敏后的诊断报告或 `debug/` 日志。
- **功能建议**：请使用 [Feature Request 模板](.github/ISSUE_TEMPLATE/feature_request.md)，说明你的使用场景与期望解决的问题。

> **安全提示**：提交 Issue 或日志前，请务必确认已移除任何 `API Key`、`App Secret`、Webhook URL 或个人隐私录音内容。

---

## 开发与提交 PR 流程

1. 先阅读 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) 了解双进程边界与模块职责，再按 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) 配置本地开发环境。
2. Fork 本仓库并创建特性分支（如 `feat/dingtalk-notifier` 或 `fix/icloud-sync-edge-case`）。
3. 保持改动聚焦、遵循现有 Swift 代码风格与协议抽象（如新增推送渠道实现 `ArchiveTarget` / `Notifier`）。
4. 为你的改动补充或更新对应单元测试，并在提交前运行测试套件确保全部通过：
   ```sh
   CLERK_ENABLE_NATIVE_ML=1 \
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
   CLANG_MODULE_CACHE_PATH=/tmp/clerk-clang-cache \
   swift test --scratch-path /tmp/clerk-build-native --disable-sandbox --build-system native
   ```
5. 发起 Pull Request，简要说明改动背景、方案与验证结果。

---

## 协议说明

提交到本仓库的代码与文档默认遵循 [Apache License 2.0](LICENSE)。
