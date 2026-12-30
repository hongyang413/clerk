<div align="center">

<img src="Resources/AppIcon.png" width="96" height="96" alt="Clerk App Icon" />

# Clerk

**iPhone / Apple Watch + Mac = 你的 AI 录音助手**

简体中文 | [English](README_EN.md)

[![Platform](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-000000?logo=apple&logoColor=white)](#适用设备)
[![Swift](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](docs/DEVELOPMENT.md)
[![License](https://img.shields.io/github/license/hongyang413/clerk)](LICENSE)
[![Release](https://img.shields.io/github/v/release/hongyang413/clerk)](https://github.com/hongyang413/clerk/releases)
[![Stars](https://img.shields.io/github/stars/hongyang413/clerk?style=social)](https://github.com/hongyang413/clerk/stargazers)

[解决什么问题](#解决什么问题) · [核心特性](#核心特性) · [基本实现方案](#基本实现方案) · [适用设备](#适用设备) · [如何使用](#如何使用) · [详细文档](#详细文档) · [支持作者](#请作者喝杯咖啡)

</div>

<p align="center">
  <img src="docs/assets/preview.png" width="820" alt="Clerk 主界面预览" />
</p>

---

## 解决什么问题

日常沟通、临时讨论或开会时，很多人都遇到过同样的尴尬：

- **苹果自带「语音备忘录」**（iPhone / Apple Watch）抬手即录最顺手，但自带转写准确率有限，也无法自动提炼重点和待办。
- **飞书 / 钉钉**虽然有会议转写和 AI 纪要，但**有免费时长限制**，而且对低频场景来说入口很深——每次还得专门建会、录制、再点纪要。
- 为了偶尔一两次的录音整理需求，去**买一台硬件 AI 录音设备**，或者**额外下载新的录音 App、重新学习操作并开通会员**，时间和经济成本都太高。

**Clerk 的思路很简单：不造轮子，把你手里已有的零件组装成一辆车。**

如果你本身就是苹果生态用户（iPhone / Apple Watch + Mac），完全可以复用系统自带的 **iCloud 语音备忘录同步**，让手机或手表上的录音自动流转到 Mac。之所以选择做 **Mac 端应用**而不是手机端，是因为大多数 Apple Silicon Mac 在日常办公中算力本身就是**性能过剩**的——在本地跑开源语音识别与说话人区分绰绰有余，既免费又保护隐私。

整个方案的成本非常透明：

- **最大的时间成本**：仅限于第一次安装和引导配置（几分钟），之后日常使用几乎零操作。
- **最大的经济成本**：仅限于每次录音调用大模型 API 生成纪要所消耗的 Token 费用；也可以复用本机已安装的本地 Agent（`Antigravity (agy)` / `Codex (codex)`）免配 API Key，或开启「仅本地模式」实现零费用，**没有订阅会员，没有额外硬件**。

---

## 界面与效果预览

以《大明王朝1566》御前算账公开片段（8 分 56 秒）为例，Clerk 自动完成转写、角色归属、核心摘要、待办提取与多渠道推送：

<p align="center">
  <img src="docs/assets/preview-reader.png" width="700" alt="Clerk 内置原生预览窗口" />
</p>

<p align="center">
  <img src="docs/assets/feishu-doc.png" width="760" alt="Clerk 飞书云文档会议纪要长图" />
</p>

| 本地模型配置 | AI 纪要与词表 | 本地目录推送（Obsidian） | 飞书推送与知识库归档 |
| :---: | :---: | :---: | :---: |
| <img src="docs/assets/settings-models.png" width="210" alt="本地模型配置" /> | <img src="docs/assets/settings-ai.png" width="210" alt="AI 纪要配置" /> | <img src="docs/assets/settings-push-local.png" width="210" alt="本地目录推送配置" /> | <img src="docs/assets/settings-push.png" width="210" alt="飞书推送配置" /> |

---

## 核心特性

- **随手即录，无感流转**：继续用 iPhone / Apple Watch 原生「语音备忘录」录音，不用学新 App、不用手动导出或拖拽上传，回到 Mac 自动完成处理。
- **零硬件、零会员、极低成本**：语音转写与说话人区分全部在 Mac 本地免费运行，仅按需消耗极少的大模型总结 Token，也支持「仅本地模式」零费用使用。
- **录音不出本机，隐私可控**：原始音频全程留在你的 Mac 本地，绝不上传至任何第三方服务器。
- **清晰易读的双文档交付**：每条录音自动创建独立工作目录，分别生成便于核对细节的 **「对话实录」**（自动纠错、推断说话人角色、自然分段）和便于快速阅读的 **「会议纪要」**（核心结论、关键决策、待办事项），告别一整坨难以阅读的逐字稿。
- **云端 API / 本地 Agent / 仅本地模式自由切换**：支持任意 OpenAI 兼容 API（如 DeepSeek、通义千问），也支持直接复用本机已登录的本地 Agent（`Antigravity (agy)` / `Codex (codex)`）免配 API Key（支持动态选择推理模型与思考级别，可选有界只读参考历史纪要），或者开启「仅本地模式」实现零费用本地转写。
- **内置原生预览窗口与时间戳回听联动**：在应用内直接打开多窗口预览，顶部一键切换「会议纪要」与「对话实录」，支持深浅色自适应、页内搜索（`⌘F`）、字号缩放、一键复制富文本或 Markdown 原文，并内置底部迷你播放器——点击任意 `[MM:SS]` 时间戳即可跳转回听原声。
- **多渠道独立推送（本地目录 + 飞书云文档 / 知识库）**：支持同时启用多个推送渠道（固定顺序「本地目录」优先、「飞书」其次）。**「本地目录」** 可将纯净的标准 Markdown 会议纪要平铺导出至 Obsidian、Logseq 或网盘同步目录，同名自动追加 `_2`、`_3` 序号，不覆盖已有文件；**「飞书」** 自动排版为原生云文档，支持云盘文件夹与知识库节点（`/wiki/...`）按月归档，并推送云文档链接到个人或群聊。
- **时间分组、日历筛选与存量不打扰**：首次启用自动记录历史水位线，不会贸然处理旧录音；列表支持「今天 / 昨天 / 最近 7 天 / 年月」吸顶时间分组、完整年份与星期展示、可视化日历筛选与自然中文日期搜索，右侧整合为统一的「推送」弹窗，随时查看、补跑、批量删除或一键打开工作目录。

---

## 基本实现方案

Clerk 没有重新发明语音识别或文档系统，而是把成熟的苹果系统能力与开源组件串联成一条自动化流水线：

```mermaid
flowchart LR
    A["iPhone / Apple Watch<br/>语音备忘录"] -->|iCloud 自动同步| B["Mac 本地语音备忘录"]
    B --> C["Clerk<br/>本地语音识别与说话人分离"]
    C --> D["可选 AI 整理<br/>云端 API / 本地 Agent"]
    D --> E["本地独立工作目录<br/>对话实录 + 会议纪要"]
    D --> F["多渠道独立推送<br/>本地目录 (Obsidian/Logseq) + 飞书云文档 / 知识库"]
```

| 环节 | 复用的现有能力 / 组件 | 作用 |
| --- | --- | --- |
| 录音采集与跨端同步 | Apple「语音备忘录」+ iCloud | 抬手即录，自动同步到 Mac 本地，无需手动导出 |
| 本地听清与分人 | 开源语音识别模型 + 内置说话人分离模型 | 在 Mac 本地免费完成转写、时间戳对齐与说话人区分 |
| 语义纠错与纪要生成 | 云端 OpenAI 兼容 API（DeepSeek、通义千问等）或本地 Agent（`Antigravity (agy)` / `Codex (codex)`） | 将带说话人的文本整理为「对话实录」与「会议纪要」 |
| 归档与多渠道触达 | 本地 Markdown 工作目录 + 内置预览回听 + 本地目录导出 / 飞书开放平台 | 长期沉淀可搜索文档，支持平铺导出 Obsidian/Logseq 及飞书云盘/知识库按月归档与链接推送 |

> 想了解双进程架构、4 阶段编辑原语 AI 整理流水线、双引擎说话人分离等底层细节，请参阅 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 适用设备

| 项目 | 要求 |
| --- | --- |
| 录音设备 | iPhone / Apple Watch（登录与 Mac 相同的 Apple ID） |
| 处理主机 | Apple Silicon Mac（M1 / M2 / M3 / M4 系列，**不支持 Intel Mac**） |
| 系统版本 | macOS 14.0（Sonoma）及以上 |
| 内存建议 | 16 GB 及以上统一内存 |
| 存储空间 | 建议预留 10 GB 可用空间（应用内置约 51 MB 说话人模型；首次引导需准备约 3.74 GB 本地语音模型） |

---

## 如何使用

> [!IMPORTANT]
> **开始前最重要的前提：打开所有设备间「语音备忘录」的 iCloud 同步开关。** 这是 Clerk 能够无感拿到手机/手表录音并自动处理的核心前提。
>
> - **iPhone**：`设置` → 顶部 `[你的名字]` → `iCloud` → `显示全部` → 打开 **「语音备忘录」**
> - **Apple Watch**：与 iPhone 配对并登录同一 Apple ID，录音会自动先同步到 iPhone，再经 iCloud 同步到 Mac
> - **Mac**：`系统设置` → 顶部 `[你的名字]` → `iCloud` → `显示全部` → 打开 **「语音备忘录」**（建议先在 Mac 上打开一次「语音备忘录」App 以初始化本地同步）

### 1. 下载并安装

前往 [GitHub Releases](https://github.com/hongyang413/clerk/releases) 下载最新版本的 `Clerk-vX.Y.Z-arm64.dmg`（以及可选的 `.sha256` 校验文件），双击打开后将 `Clerk.app` 拖入「应用程序（`/Applications`）」文件夹。

> **可选校验：** 将 `.dmg` 和 `.sha256` 放在同一目录下执行 `shasum -a 256 -c Clerk-vX.Y.Z-arm64.dmg.sha256`，显示 `: OK` 即表示文件完整未篡改。

> **首次打开提示：** 当前开源版本暂未购买 Apple 开发者签名与公证。若系统提示“已损坏”或“无法验证开发者”，在「终端」中执行一次以下命令即可正常打开：

```sh
xattr -cr /Applications/Clerk.app
```

### 2. 完成一次性引导配置

首次启动 Clerk 后，跟随引导页完成 3 步配置（只需几分钟）：

1. **系统权限**：授予「完全磁盘访问权限」，让 Clerk 能够读取 Mac 本地同步下来的语音备忘录。
2. **本地模型**：一键下载本地语音识别模型（默认使用国内高速镜像源，如本机已有模型缓存也会自动识别并支持一键导入）。
3. **AI 与飞书（可选）**：选择使用云端模型 API（如 DeepSeek、通义千问等）、本机已登录的本地 Agent（`Antigravity (agy)` / `Codex (codex)`），以及可选的飞书推送配置；如果想先零成本体验本地转写，可以直接勾选「仅本地模式」进入主界面。

### 3. 日常使用

完成以上配置后，就可以把它忘掉了：

- 平时照常在 **iPhone / Apple Watch** 上打开「语音备忘录」开始录音；
- 录完回到 Mac，Clerk 会自动完成识别、纪要生成、归档与多渠道推送；
- 点击 Mac 顶部菜单栏的 **Clerk 图标** 即可打开主工作台；点击任意录音或「查看纪要」即可在内置预览窗口中阅读「对话实录」与「会议纪要」、一键复制富文本，或点击时间戳跳转回听原声，也可通过「推送」弹窗查看或投递至本地目录 / 飞书、按日期筛选或补跑历史录音。

更详细的配置步骤（含专有名词词表、自定义总结提示词、飞书一键导入权限等）请查看 [使用与配置指南](docs/USER_GUIDE.md) 和 [飞书推送配置指南](docs/FEISHU_SETUP.md)。

---

## 详细文档

| 文档 | 内容说明 |
| --- | --- |
| [docs/USER_GUIDE.md](docs/USER_GUIDE.md) | **使用与配置指南**：iCloud 同步检查、首次引导、模型管理、专有名词词表、输出工作目录与日常操作 |
| [docs/FEISHU_SETUP.md](docs/FEISHU_SETUP.md) | **推送配置指南（飞书与本地目录）**：自建应用批量导入权限（含 `wiki:wiki`）、云盘/知识库按月归档与云文档链接推送 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | **技术架构与实现细节**：双进程模型、双引擎说话人分离、4 阶段编辑原语 AI 流水线与扩展接口 |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | **本地构建、测试与打包指南**：面向开发者与贡献者 |
| [docs/FAQ.md](docs/FAQ.md) | **常见问题排查**：同步延迟、权限失效、下载/缓存导入、费用与内存占用等 |

---

## 开源协议与致谢

本项目基于 [Apache License 2.0](LICENSE) 开源，第三方依赖与内置模型归属声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，安全与隐私边界说明见 [SECURITY.md](SECURITY.md)。如果你希望参与贡献或提交反馈，请参阅 [CONTRIBUTING.md](CONTRIBUTING.md)。

感谢以下优秀的开源项目与模型让 Clerk 成为可能：

- [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift)（MIT）
- [speech-swift](https://github.com/soniqo/speech-swift)（Apache 2.0）
- [Argmax SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift)（MIT）
- [Qwen3-ASR & Qwen3-ForcedAligner](https://github.com/QwenLM/Qwen3-ASR)（Apache 2.0）

应用内置的 Community-1 与 SpeakerKit CoreML 说话人分离模型遵循 CC BY 4.0 协议，相关归属说明随模型目录一同打包。

---

## Star History

<a href="https://www.star-history.com/#hongyang413/clerk&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=hongyang413/clerk&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=hongyang413/clerk&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=hongyang413/clerk&type=Date" />
  </picture>
</a>

---

## 请作者喝杯咖啡

如果 Clerk 帮你省下了整理录音和会议纪要的时间，欢迎点个 **Star ⭐** 支持一下，也可以请作者喝杯咖啡 ☕

<div align="center">
  <img src="docs/assets/wechat-pay.png" width="220" alt="微信赞赏码" />
  <p><sub>微信扫码，请作者喝杯咖啡 ☕</sub></p>
</div>
