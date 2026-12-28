# 安全政策与隐私说明（Security Policy）

感谢你关注 **Clerk** 的安全性与用户隐私。

---

## 一、漏洞报告方式

如果你在 Clerk 中发现了安全或隐私隐患，**请不要直接提交公开 Issue**。请通过以下私密渠道报告：

- 使用 GitHub **Private Vulnerability Reporting / Security Advisories**：  
  https://github.com/hongyang413/clerk/security/advisories/new

请在报告中尽量包含：复现步骤、受影响版本、潜在影响范围与修复建议。

---

## 二、隐私与数据边界

- **音频不出本机**：语音转写与说话人分离均在本地 `clerk-worker` 进程中完成，原始音频文件（`.m4a` / `.wav`）绝不会上传至任何第三方服务器。
- **远端 LLM 仅接收文本**：仅在开启「AI 总结」并选择「云端模型 API」且配置了 API Key 时，精简后的纯文本转写会发送至你指定的 OpenAI 兼容端点；开启「仅本地模式」则完全无外发请求。
- **本地 Agent 沙箱边界**：选择「本地 Agent」模式时，Clerk 仅在临时工作目录内以只读/沙箱参数调用本机 CLI（`agy` 使用 `--sandbox`，默认关闭 MCP 扩展工具；`codex` 使用 `exec --ephemeral -s read-only --web-search disabled --no-subagents --no-read-memories`）。启用「允许参考历史纪要（只读）」时，两者均仅读取临时生成的有界摘要索引副本 `archive_context.md`（排除对话实录与调试目录），不会直接挂载或修改你的本地归档目录。
- **只读访问语音备忘录**：主进程以只读方式读取 `CloudRecordings.db` 元数据，不会修改或删除你在 Apple「语音备忘录」中的原始录音。
- **本地 IPC 隔离**：主进程与 `clerk-worker` 通过用户私有目录中的 Unix Domain Socket 通信，权限严格限制为 `0600`。
- **导出诊断报告脱敏**：导出诊断报告时，会自动将用户主目录路径替换为 `~`，屏蔽录音标题与文件名，并脱敏 `API Key` / `App Secret` / `Bearer` token 与 `sk-*` 模式。但仍建议在提交公开 Issue 前人工核对一眼内容。

---

## 三、本地凭证存储说明（透明边界）

- **未签名开源构建（默认）**：由于当前开源构建暂未购买 Apple Developer ID 签名与公证，为了避免 macOS 钥匙串在未签名重打包后反复弹窗，默认使用 `FileSecretStore`（`~/Library/Application Support/Clerk/secrets.enc`，POSIX 权限 `0600`）以 AES-GCM 加密保存 API Key 与飞书 `App Secret`。
  - **边界说明**：`FileSecretStore` 使用本机硬件 UUID 与当前用户 UID 派生的密钥，主要防止凭证以明文写入 `config.json` 或跨设备拷贝泄漏；**它不等同于 macOS Keychain 的应用级进程隔离**。如果你在自行签名的构建中使用，可切换至代码内已提供的 `KeychainSecretStore`。
- **配置文件权限**：`config.json` 以 POSIX 权限 `0600` 保存（仅当前系统用户可读写）。
- **飞书 Webhook**：强制要求 `https://` 传输；由于 Webhook URL 本身具有发送权限，**强烈建议**在飞书群机器人设置中开启「签名校验（Signing Secret）」并在 Clerk 中填入对应密钥。

---

## 四、安装包校验

从 [GitHub Releases](https://github.com/hongyang413/clerk/releases) 下载 `.dmg` 与对应的 `.sha256` 文件后，可通过以下命令校验安装包完整性：

```sh
shasum -a 256 -c Clerk-vX.Y.Z-arm64.dmg.sha256
```

输出 `: OK` 即表示校验通过。
