# 技术架构与实现细节

本文档面向开发者与希望深入了解 Clerk 工作原理的读者，介绍当前代码的模块划分、推理流水线、4 阶段编辑原语 AI 整理架构以及扩展边界。

> 平台目标：macOS 14.0+（仅 Apple Silicon `arm64`） · 工具链：Swift 6.2 · 协议：Apache License 2.0

---

## 一、总体架构与双进程边界

Clerk 采用 **主控应用 + 独立推理子进程** 的双进程设计，彻底隔离权限访问与重内存 ML 推理：

```mermaid
flowchart TD
    Watch["iPhone / Apple Watch<br/>语音备忘录（可选）"] -. iCloud 同步 .-> VMDir["Mac 本地 Voice Memos 目录与<br/>CloudRecordings.db"]
    VMDir --> Source["VoiceMemosSource<br/>(只读 SQLite 元数据 + 文件监听)"]
    Source --> Stabilizer["FileStabilizer<br/>(size + mtime + AVAsset 可读性)"]
    Stabilizer --> Normalizer["AudioNormalizer<br/>(AVFoundation -> 16kHz 单声道 WAV)"]
    Normalizer --> Coordinator["PipelineCoordinator & SQLiteStateStore"]

    Coordinator <-->|"Unix Domain Socket (0600, JSON/NDJSON)"| Worker["clerk-worker (独立 Swift 推理进程)"]

    subgraph WorkerGroup ["clerk-worker 推理边界（不触碰语音备忘录 / 空闲退出释放物理内存）"]
        Worker --> ASR["MlxQwen3ASRProvider<br/>Qwen3-ASR-1.7B-8bit + ForcedAligner-0.6B-8bit"]
        Worker --> Diar["SpeechToArgmaxDiarizationProvider<br/>speech-swift Community-1 -> Argmax SpeakerKit"]
        ASR --> Align["AlignmentStrategy<br/>(词级时间戳与说话人时间轴对齐)"]
        Diar --> Align
    end

    Align --> Post["WorkflowPostProcessor / LocalAgentPostProcessor<br/>(云端 4 阶段流水线 / 本地 Agent 沙箱)"]
    Post --> Local["LocalMarkdownArchive<br/>(独立工作目录: 会议纪要 + 对话实录)"]
    Local --> Preview["MarkdownHTMLRenderer & MarkdownPreviewView<br/>(内置原生预览 + 时间戳回听联动)"]
    Post --> LocalDir["LocalDirectoryArchive<br/>(平铺导出纯净 Markdown / Obsidian)"]
    Post --> Convert["MarkdownDocumentConverter<br/>(富文本块级转换)"]
    Convert --> FeishuDoc["FeishuDocArchive<br/>(云盘文件夹 / Wiki 节点按月归档)"]
    FeishuDoc --> Notify["FeishuBotCardNotifier<br/>(推送飞书云文档链接)"]
```

核心设计取舍：

- **纯 Swift 原生内核**：零 Python 运行时、零 `ffmpeg` 外部依赖、零 Hugging Face Token 依赖。
- **权限自洽**：主进程 `Clerk.app` 作为 macOS TCC（完全磁盘访问权限）责任主体，子进程 `clerk-worker` 仅处理标准化后的临时 WAV 文件。
- **内存可控**：`clerk-worker` 默认采用 `lazyIdleExit` 模式，任务结束后空闲超时自动退出以彻底释放 MLX/CoreML 物理内存（也支持常驻模式）。

---

## 二、仓库模块划分

| Target | 职责 |
| --- | --- |
| `ClerkCore` | 核心领域契约（Protocol / DTO）、配置存储（`ClerkConfigStore`）、加密凭证（`FileSecretStore`）、SQLite 状态机（`SQLiteStateStore`）、流水线编排（`PipelineCoordinator`）、时间分组与日历筛选引擎（`RecordingTimeOrganization`）、AI 后处理（`WorkflowPostProcessor`、`LocalAgentPostProcessor`）、Markdown 转换/预览渲染与归档（`LocalMarkdownArchive`、`LocalDirectoryArchive`、`MarkdownDocumentConverter`、`MarkdownHTMLRenderer`）、飞书集成（`FeishuDocArchive`、`FeishuBotCardNotifier`、`FeishuSetupHelper`） |
| `ClerkMacPlatform` | macOS 平台能力：语音备忘录监听与 `CloudRecordings.db` 只读查询（`VoiceMemosSource`、`CloudRecordingsDBReader`）、文件稳定性检测（`FileStabilizer`）、原生音频重采样（`AudioNormalizer`）、权限检测（`PermissionManager`）、登录启动（`LoginItemManager`）、防休眠（`PowerAssertionManager`） |
| `ClerkWorkerKit` | Worker 服务端、Unix Domain Socket IPC、模型管理与下载（`ModelManager`）、MLX ASR 提供方（`MlxQwen3ASRProvider`）、双引擎说话人分离提供方（`SpeechToArgmaxDiarizationProvider`）、时间戳对齐策略（`AlignmentStrategies`） |
| `ClerkWorkerCLI` | `clerk-worker` 可执行入口，打包于 `Clerk.app/Contents/Helpers/clerk-worker` |
| `ClerkApp` | SwiftUI 单窗口主工作台与 `MenuBarExtra` 菜单栏入口、设计 Token（`ClerkDesignTokens`）、可视化日历筛选弹窗（`RecordingTimeFilterPopover`）、内置 Markdown 预览多窗口管理（`MarkdownPreviewWindowManager`、`MarkdownPreviewView`）、引导向导、设置视图、行内提示组件（`ClerkTips`）与 `AppViewModel` 状态管理 |

---

## 三、本地语音推理与双引擎说话人分离

### 3.1 ASR 与词级时间戳对齐（`MlxQwen3ASRProvider`）

- 基于 `mlx-audio-swift` 在 Apple Silicon Metal 上运行：
  - `mlx-community/Qwen3-ASR-1.7B-8bit`（约 2.47 GB）
  - `mlx-community/Qwen3-ForcedAligner-0.6B-8bit`（约 1.28 GB）
- 两者共约 **3.74 GB**，不内置于默认安装包中，首次引导时下载或从本机缓存导入。

### 3.2 双引擎顺序说话人分离（`SpeechToArgmaxDiarizationProvider`）

两套 CoreML 说话人模型随应用包内置于 `Resources/BundledModels/`（合计约 **51 MB**），**按先后顺序运行，不同时持有峰值内存**：

1. **`speech-swift` Community-1 CoreML**（约 34 MB）：自动估计当前录音的实际说话人数。
2. **`Argmax SpeakerKit` CoreML**（约 17 MB，含 macOS 15+ `W8A16` 与 macOS 14 `W32A32` segmenter 变体）：接收估计人数后生成平滑稳定的说话人时间轴。
3. **短录音保护**：默认 `< 15 秒` 的录音自动跳过说话人分离，避免短音频误切分。

### 3.3 模型管理、镜像回退与缓存自动检测（`ModelManager`）

- **默认高速国内源**：`ModelMirrorPreset.modelScope`（`https://www.modelscope.cn`），自动将 Hugging Face 路径 `/<owner>/<repo>/resolve/main/<path>` 映射为 ModelScope 路径 `/models/<owner>/<repo>/resolve/master/<path>`（保留显式 commit SHA）。
- **自动多源回退与续传**：按 `ModelScope → HF-Mirror → Hugging Face` 去重回退；单源每文件最多重试 2 次（`403`/`404`/`410` 立即切源）；每次尝试前重读 `.part` 大小并使用 `Range: bytes=N-` 断点续传；遇到 `HTTP 416` 自动重置异常 `.part` 文件并从字节 0 重试；一旦备用源成功，后续文件优先沿用该可用源。
- **本机缓存自动检测**：异步扫描 `MODELSCOPE_CACHE` / `~/.cache/modelscope`（兼容 `hub/models/...`、`hub/...` 与 `.` → `___` 转义目录）以及 `HUGGINGFACE_HUB_CACHE` / `HF_HOME/hub` / `~/.cache/huggingface/hub`（自动解包 `snapshots/<rev>` 与软链接），跳过含 `.incomplete` / `.part` / `.tmp` 的未完成缓存，支持一键导入。

---

## 四、4 阶段编辑原语 AI 整理流水线（`WorkflowPostProcessor`）

为了避免单次长 Prompt 职责过宽导致 LLM 注意力分散或改写失真，Clerk 将远端文本后处理拆分为 **4 个职责聚焦的阶段**：

1. **Stage 1 — 高保真 ASR 纠错（编辑原语，不输出全文）**
   - 分块审校转写文本，仅输出结构化纠错动作（片段级替换 / 全局替换），由程序确定性应用。
   - 合并内置保护术语与用户配置的 `AIConfig.domainGlossary`（常用专有名词词表），注入参考与保护约束，严禁擅自书面化改写。
2. **Stage 2 — 全局说话人角色推断与声纹归并（映射表，不输出全文）**
   - 当纠错后全文 `<= 35,000` 字符时直接送入全文；更长录音按说话人做确定性分层采样（上限约 28k 字符）。
   - 输出 `speaker → canonicalGroup / inferredName` 映射，由程序统一合并同一人被拆分的声纹编号。
3. **Stage 3 — 混合段落合并与句中归属纠偏**
   - **Step 3A（确定性预合并）**：合并短间隔同说话人片段（`gap <= 15s`、`maxChars <= 800`）。
   - **Step 3B（LLM 精确规则）**：以 Head+Tail 视图（超 180 字展示首 120 + 尾 120 字）识别并输出 `drop` / `reassign` / `merge` 原语，出错时优雅降级不阻断主流程。
   - **Step 3C（应用与最终归并）**：按 `drop → reassign → merge` 顺序执行并做最终合并（`gap <= 30s`、`maxChars <= 1200`）。
4. **Stage 4 — 会议纪要生成（`===META===` + `===DISCUSSION===`）**
   - 基于 Stage 3 干净对话生成标题、分类、核心摘要、待办与主题整理（支持用户自定义 `customSummaryPrompt`）。

### 本地 Agent 后处理（`LocalAgentPostProcessor`）

除云端 OpenAI 兼容 API 外，Clerk 还提供 `PostProcessor` 的本地 CLI Agent 实现，支持直接调用本机已登录的 **Antigravity (`agy`)** 或 **Codex (`codex`)**：

- **输入预处理与隔离工作目录**：先经 `TranscriptCompressor` 做确定性预清洗与短说话人编号，再将带索引的转写文本（`transcript_indexed.txt`）与输出 JSON Schema 写入独立的临时目录，任务结束自动清理。
- **动态模型与思考级别选择**：启动检测时分别调用 `agy models` 或 `codex debug models`（辅以 `~/.codex/config.toml` 默认模型回退）动态获取可用模型及其支持的思考级别；默认策略为 `agy` 使用 `gemini-helium` + `medium`、`codex` 跟随 CLI 默认模型 + `low`。
- **沙箱与只读参数约束**：
  - `agy`：使用 `--sandbox --output-format json --json-schema` 与 `--model` / `--effort`；默认禁用斜杠命令/MCP（仅在用户显式开启 `allowMCPTools` 时放开）；开启 `allowArchiveReadAccess` 时仅在临时工作目录生成有界只读摘要索引 `archive_context.md`（排除 `*_对话实录.md` 与 `_debug/`）。
  - `codex`：使用 `exec --ephemeral --skip-git-repo-check -s read-only --web-search disabled --no-subagents --reasoning-summary none --verbosity low --no-read-memories --output-schema` 与可选 `-m` / `--effort`；开启 `allowArchiveReadAccess` 时复用同一份 `archive_context.md` 只读摘要索引，不直接暴露真实归档目录。
- **失败分类与调试日志**：统一将退出码与 stderr/stdout 归类为未安装、未认证/401、额度耗尽/429、超时（含 `agy` 退出码 3）或输出解析异常；开启 Debug 模式时将调用参数、Prompt 与原始响应写入 `debug/05_local_agent_io.log`，并在任务失败时保留至 `_debug/<recordingID>-<runID>-failed/`。

### 双文档渲染分离

- **文档 1：对话实录（`_对话实录.md`）**
  - 由 `LocalMarkdownArchive.renderDialogueMarkdown` 渲染，包含 `声纹归并与纠错说明` 缩进子列表。
  - 采用清晰的 `**说话人** \`[MM:SS - MM:SS]\`` 样式，并通过零 Token 的确定性规则 `LocalMarkdownArchive.splitIntoReadableParagraphs(_:)` 对长段落按完整句号边界、转折词与逗号兜底拆分为舒适的自然段。
- **文档 2：会议纪要（`<纪要标题>(YYYY-MM-DD).md`、本地目录导出与飞书云文档）**
  - 不包含纠错说明与逐字稿；多条核心摘要通过 `MarkdownDocumentParser.splitSummaryItems(_:)`（含小数保护 `(?!\d)`）确保始终分行展示。
  - 飞书推送经由 `MarkdownDocumentConverter` 转换为原生飞书 Docx 块结构（标题、多级列表、表格、高亮块等）后分批写入。
- **内置原生预览渲染（`MarkdownHTMLRenderer` + `MarkdownPreviewView`）**
  - 在应用内通过受严格 CSP（`default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline';`）约束的 HTML 渲染本地 Markdown，支持浅色 / 深色自适应、页内查找与字号缩放。
  - 自动解析 `[MM:SS]` / `[MM:SS - MM:SS]` 时间戳为可点击按钮，点击后调用 `RecordingAudioPlayer.seekAndPlay` 跳转播放原声；支持点击 `./..._对话实录.md` 相对链接切换标签（并经由 `LocalMarkdownArchive.encodeMarkdownRelativePath` 正确转义文件名中的括号等字符），同时提供富文本 / Markdown 原文双模式复制。

---

## 五、核心扩展点（Protocols）

项目通过清晰的协议边界隔离各层实现，便于替换模型、接入新音频源或扩展新推送渠道（如钉钉、企业微信、Notion 等）：

- `AudioSource`：音频输入源抽象（当前实现：`VoiceMemosSource`）
- `ASRProvider`：本地或远端 ASR 引擎（当前实现：`MlxQwen3ASRProvider`）
- `DiarizationProvider`：说话人分离引擎（当前实现：`SpeechToArgmaxDiarizationProvider`）
- `AlignmentStrategy`：词级时间戳与说话人时间轴对齐策略
- `PostProcessor`：文本后处理流水线（当前实现：`WorkflowPostProcessor`、`LocalAgentPostProcessor`）
- `ArchiveTarget`：文档归档目标（当前实现：`LocalMarkdownArchive`、`LocalDirectoryArchive`、`FeishuDocArchive`，支持飞书云盘文件夹与知识库 `/wiki/` 节点）
- `Notifier`：消息通知渠道（当前实现：`FeishuBotCardNotifier`，发送飞书云文档链接纯文本消息）
- `SecretStore`：敏感凭证加密存储（当前实现：`FileSecretStore`）
