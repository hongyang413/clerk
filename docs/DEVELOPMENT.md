# 本地构建、测试与打包指南

本文档面向开发者与贡献者，说明如何在本地编译、运行单元测试、调试识别流水线并打包 `Clerk.app`。

---

## 一、环境要求

- **硬件**：Apple Silicon Mac（M1 / M2 / M3 / M4，`arm64`；不支持 Intel Mac）
- **系统**：macOS 14.0（Sonoma）及以上
- **工具链**：Xcode 与可用的 Swift 6.2 / Metal 工具链

---

## 二、内置模型说明

为保持仓库轻量，`Resources/BundledModels/` 已加入 `.gitignore`，不包含在 Git 提交历史中。克隆仓库后，在运行打包脚本前请先拉取固定上游修订的两套 CoreML 说话人分离模型（合计约 51 MB）：

- `speech-swift-diarizer`：约 34 MB（Community-1 CoreML）
- `argmax-speakerkit`：约 17 MB（SpeakerKit CoreML，含 W8A16 与 W32A32 变体）

运行以下命令即可一键拉取并校验：

```sh
bash Scripts/fetch_bundled_models.sh
```

大型语音模型（`Qwen3-ASR-1.7B-8bit` 与 `Qwen3-ForcedAligner-0.6B-8bit`）默认**不随仓库和安装包分发**。

---

## 三、运行单元测试

当前仓库包含 19 个测试套件（113 个用例），覆盖配置存储、语音备忘录扫描、音频标准化、Unix Socket IPC、模型下载/回退/缓存检测、4 阶段 LLM 流水线、本地 Agent 后处理、Markdown 内置预览 HTML 渲染与飞书文档转换：

```sh
CLERK_ENABLE_NATIVE_ML=1 \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
CLANG_MODULE_CACHE_PATH=/tmp/clerk-clang-cache \
swift test --scratch-path /tmp/clerk-build-native --disable-sandbox --build-system native
```

---

## 四、打包未签名 `dist/Clerk.app`

### 默认应用包（推荐开发与发布）

```sh
bash Scripts/bundle_app.sh
```

脚本会构建 release 版 `Clerk` 与 `clerk-worker`，组装输出至 `dist/Clerk.app`：

- 内置 `speech-swift-diarizer` 与 `argmax-speakerkit`（约 51 MB）
- 不内置 Qwen 大模型权重
- 准备 Worker 所需的 MLX Metal 资源（`Contents/Helpers/mlx.metallib`）
- 当前产物为未签名、未公证的 `arm64` 应用包

### 完整离线包（可选）

若希望把已下载好的 Qwen 模型目录一并打入安装包内，可使用 `--embed-models`：

```sh
bash Scripts/bundle_app.sh --embed-models <包含模型子目录的路径>
```

模型会被复制到 `Clerk.app/Contents/Resources/Models/`，运行时优先读取应用内置模型，再回退到 `~/Library/Application Support/Clerk/models/`。注意：嵌入 Qwen 模型会使安装包体积增加约 3.74 GB。

### Metal 工具链缺失时的回退构建

标准构建需要完整的 Xcode Metal Toolchain。如果开发机缺少该组件，但 `/tmp/clerk-build-native/out/Products/Release/mlx-swift_Cmlx.bundle`（或 `Resources/BundledMetal/mlx-swift_Cmlx.bundle`）中已存在预编译 Metal 资源，可使用：

```sh
SWIFT_BUILD_FLAGS='--build-system native' bash Scripts/bundle_app.sh
```

打包完成后，建议确认 `mlx.metallib` 存在且体积正常：

```sh
ls -lh dist/Clerk.app/Contents/Helpers/mlx.metallib
```

### 一键生成 GitHub Release 安装包（`.dmg` + `.sha256`）

构建并同时生成压缩 `.dmg` 安装包与 SHA-256 校验文件：

```sh
# 标准环境
bash Scripts/bundle_app.sh --dmg --version 1.0.4

# 缺少 Metal Toolchain 时（使用预编译回退）
SWIFT_BUILD_FLAGS='--build-system native' bash Scripts/bundle_app.sh --dmg --version 1.0.4
```

如果 `dist/Clerk.app` 已经打包好、只想跳过编译直接封装 `.dmg` 与 `.sha256`：

```sh
bash Scripts/bundle_app.sh --dmg-only --version 1.0.4
```

产物位于：

- `dist/Clerk-v1.0.4-arm64.dmg`
- `dist/Clerk-v1.0.4-arm64.dmg.sha256`

使用 GitHub CLI 一键发布（上传两个文件）：

```sh
gh release create v1.0.4 \
  dist/Clerk-v1.0.4-arm64.dmg \
  dist/Clerk-v1.0.4-arm64.dmg.sha256 \
  --title "v1.0.4" \
  --notes "Clerk v1.0.4（Apple Silicon macOS 14+）。未签名构建首次打开如遇拦截请执行：xattr -cr /Applications/Clerk.app"
```

---

## 五、本地调试与诊断日志

- 在 Clerk **「通用」** 设置中开启 **Debug 模式** 后，每次处理录音都会在对应工作目录的 `debug/` 子目录生成 `.log` 日志，涵盖：
  - ASR 原始转写输出
  - `speech-swift` 与 `Argmax SpeakerKit` 双引擎说话人分离输出
  - LLM 每次请求/响应 I/O（云端 API：`05_llm_io.log`；本地 Agent：`05_local_agent_io.log`）
  - 4 阶段编辑原语执行报告（`04b_pipeline_edits.log`）
- 在诊断工具中导出的诊断报告会自动脱敏 API Key 与 Secret，提交 Issue 时可直接附上。

---

## 六、安装本地构建后的权限注意事项

- 将 `dist/Clerk.app` 复制到 `/Applications/Clerk.app` 后，如遇 Gatekeeper 提示无法打开，执行：
  ```sh
  xattr -cr /Applications/Clerk.app
  ```
- 覆盖升级未签名构建后，由于签名身份变化，macOS 的 TCC 授权可能失效。如无法读取语音备忘录，请前往 `系统设置 → 隐私与安全性 → 完全磁盘访问权限`，移除旧条目并重新勾选 Clerk。
