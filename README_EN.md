<div align="center">

<img src="Resources/AppIcon.png" width="96" height="96" alt="Clerk App Icon" />

# Clerk

**Give Mac Voice Memos an AI Brain**

<sub>On-device speech recognition & speaker diarization on Apple Silicon, AI-powered transcripts & structured meeting notes, timestamped playback, and Obsidian / Feishu sync — plus seamless iCloud sync from iPhone & Apple Watch.</sub>

[简体中文](README.md) | English

[![Platform](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-000000?logo=apple&logoColor=white)](#system-requirements)
[![Swift](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](docs/DEVELOPMENT.md)
[![License](https://img.shields.io/github/license/hongyang413/clerk)](LICENSE)
[![Release](https://img.shields.io/github/v/release/hongyang413/clerk)](https://github.com/hongyang413/clerk/releases)
[![Stars](https://img.shields.io/github/stars/hongyang413/clerk?style=social)](https://github.com/hongyang413/clerk/stargazers)

[Why Clerk](#why-clerk) · [Key Features](#key-features) · [How It Works](#how-it-works) · [System Requirements](#system-requirements) · [Getting Started](#getting-started) · [Documentation](#documentation) · [Support](#buy-me-a-coffee)

</div>

<p align="center">
  <img src="docs/assets/before-after.png" width="820" alt="Native Mac Voice Memos vs Clerk AI Notes Comparison" />
</p>

---

## Why Clerk

Every Mac ships with **Voice Memos** — effortless to hit record, yet most recordings end up sitting untouched:

- **Native Voice Memos only records**: its built-in transcription is limited and doesn't separate speakers, produces no takeaways or action items, makes long recordings painful to scrub, and can't sync into Obsidian or Feishu.
- **Enterprise meeting tools (Feishu / DingTalk)** impose free-tier minute quotas and bury the workflow behind starting a meeting first.
- Buying dedicated **AI recorder hardware** or installing yet another **subscription recorder app** for occasional recordings carries high learning and financial overhead.

**Clerk takes a pragmatic route: skip building another recorder and give Mac Voice Memos an AI brain.**

With any **Apple Silicon Mac**, Clerk works out of the box even with **Mac alone** — harnessing idle headroom to run open-source speech recognition and speaker diarization privately on-device, then turning every recording into a clean **Dialogue Transcript** and **Meeting Summary**. And if you also use an **iPhone or Apple Watch**, enabling Apple's built-in **iCloud sync for Voice Memos** automatically funnels those recordings into the exact same Mac pipeline.

The costs are completely transparent:

- **Biggest time cost**: the one-time setup wizard (a few minutes). Day-to-day usage is hands-free.
- **Biggest monetary cost**: LLM API tokens used to summarize each recording—or reuse an already-installed local AI agent (`Antigravity (agy)` / `Codex (codex)`) with no separate API key, or switch to **$0** Local-Only mode. No subscriptions, no extra hardware.

---

## Screenshots

<p align="center">
  <img src="docs/assets/preview.png" width="820" alt="Clerk Main Workspace Preview" />
</p>

Demo output generated from an 8m56s public Chinese historical drama clip (*Ming Dynasty in 1566*):

<p align="center">
  <img src="docs/assets/preview-reader.png" width="700" alt="Clerk Built-in Native Preview Window" />
</p>

<p align="center">
  <img src="docs/assets/feishu-doc.png" width="760" alt="Clerk Feishu Cloud Document" />
</p>

| Local Models | AI Notes & Glossary | Local Directory Push (Obsidian) | Feishu Drive & Wiki Archive |
| :---: | :---: | :---: | :---: |
| <img src="docs/assets/settings-models.png" width="210" alt="Local Models" /> | <img src="docs/assets/settings-ai.png" width="210" alt="AI Notes Settings" /> | <img src="docs/assets/settings-push-local.png" width="210" alt="Local Directory Push" /> | <img src="docs/assets/settings-push.png" width="210" alt="Feishu Push Settings" /> |

---

## Key Features

- **Supercharge native Mac Voice Memos (optional iPhone / Apple Watch sync)**: Works directly with Mac's built-in Voice Memos out of the box—no new app to learn, no manual exports or uploads. Enable iCloud sync to pull in iPhone and Apple Watch recordings automatically.
- **No hardware, no subscriptions**: Speech recognition and speaker separation run locally on your Mac for free; only optional LLM summarization consumes API tokens.
- **Audio stays on your Mac**: Raw audio files are processed strictly locally and never uploaded to third-party servers.
- **Two clean documents per recording**: Each recording gets its own workspace folder containing a readable **Dialogue Transcript** (corrected text, inferred speaker roles, natural paragraphs) and a concise **Meeting Summary** (key conclusions, decisions, and action items).
- **Flexible AI modes (Cloud API / Local Agent / Local-Only)**: Plug in any OpenAI-compatible API (DeepSeek, Qwen, etc.), reuse your signed-in local agent CLI (`Antigravity (agy)` / `Codex (codex)`) with no API key, dynamic model/reasoning-effort picker, and optional bounded read-only past-summary context, or stay in zero-cost Local-Only mode.
- **Built-in native Markdown preview & timestamp playback**: Open clean multi-window previews inside Clerk with instant switching between **Meeting Summary** and **Dialogue Transcript**, light/dark styling, in-page find (`⌘F`), font zoom, one-click rich-text or Markdown copy, and a bottom mini audio player that jumps straight to any clicked `[MM:SS]` timestamp.
- **Independent multi-channel push (Local Directory + Feishu Drive / Wiki)**: Enable multiple push channels simultaneously (fixed order: Local Directory first, Feishu second). Export flat, clean standard Markdown notes to **Obsidian / Logseq** or cloud-synced folders with non-overwriting `_2`/`_3` suffixes, and/or convert summaries into rich **Feishu Docx** files archived monthly into a Drive folder or **Wiki node (`/wiki/...`)** with plain-text doc link delivery.
- **Time grouping, calendar filter & hands-off existing recordings**: First launch sets a historical watermark so old recordings are never processed unexpectedly. Browse recordings with sticky `Today / Yesterday / Last 7 Days / Month` groups, full year & weekday metadata, a visual calendar filter popover, natural Chinese date search, and a unified **Push** popover.

---

## How It Works

```mermaid
flowchart LR
    Opt["iPhone / Apple Watch<br/>Voice Memos (Optional)"] -. iCloud Sync .-> B["Mac Local Voice Memos"]
    B --> C["Clerk<br/>Local ASR & Diarization"]
    C --> D["Optional AI Synthesis<br/>Cloud API / Local Agent"]
    D --> E["Local Workspace Folder<br/>Transcript + Summary"]
    D --> F["Multi-Channel Push<br/>Local Directory (Obsidian/Logseq) + Feishu Docx / Wiki"]
```

| Stage | Reused Component / Capability | Role |
| --- | --- | --- |
| Capture & Sync | Native Mac Voice Memos (optional iPhone / Apple Watch iCloud sync) | Works directly on Mac with zero manual exports; optionally pulls mobile/watch memos |
| Local Transcription | Open-source ASR + bundled diarization models | Free, private on-device transcription & speaker separation |
| Post-Processing | OpenAI-compatible API (DeepSeek, Qwen, etc.) or Local Agent (`Antigravity (agy)` / `Codex (codex)`) | Produces the Dialogue Transcript and Meeting Summary |
| Archive & Delivery | Local Markdown folders + Built-in Preview + Local Directory Export / Feishu Open Platform | Permanent workspace archive, flat Obsidian/Logseq export, monthly Feishu Drive or Wiki archiving, and doc link delivery |

For deep technical details (dual-process IPC, dual-engine diarization, 4-stage edit-primitive LLM pipeline, and extension protocols), see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) *(Chinese)*.

---

## System Requirements

| Item | Requirement |
| --- | --- |
| Recording Source | Built-in Mac Voice Memos (ready out of the box; optional iCloud sync for iPhone / Apple Watch) |
| Host Machine | Apple Silicon Mac (M1 / M2 / M3 / M4 series; **Intel Macs are not supported**) |
| macOS | macOS 14.0 (Sonoma) or later |
| Memory | 16 GB unified memory recommended |
| Storage | ~10 GB free space recommended (~51 MB diarization models bundled; ~3.74 GB ASR models downloaded on first run) |

---

## Getting Started

### 1. Download & Install

Grab the latest `Clerk-vX.Y.Z-arm64.dmg` (and optional `.sha256` checksum) from [GitHub Releases](https://github.com/hongyang413/clerk/releases), open the disk image, and drag `Clerk.app` into `/Applications`.

> **Optional verification:** Keep both files in the same folder and run `shasum -a 256 -c Clerk-vX.Y.Z-arm64.dmg.sha256` (`: OK` confirms integrity).

> **Unsigned build note:** Clerk is not yet signed/notarized with an Apple Developer ID. If macOS blocks the first launch, run once in Terminal:

```sh
xattr -cr /Applications/Clerk.app
```

### 2. Complete the One-Time Setup Wizard

1. **System Permission**: Grant *Full Disk Access* so Clerk can read local Voice Memos on your Mac in read-only mode.
2. **Local Models**: Download the local speech models with one click (defaults to the fast ModelScope mirror with automatic fallback; existing local caches are auto-detected for one-click import).
3. **AI & Feishu (Optional)**: Choose a Cloud Model API (DeepSeek, Qwen, etc.), a signed-in local agent CLI (`Antigravity (agy)` / `Codex (codex)`), and optional Feishu push settings—or start right away in *Local-Only Mode*.

### 3. Daily Use

- Record directly using **Voice Memos on your Mac** (open the Mac Voice Memos app once to initialize its local library).
- Once recorded, Clerk automatically transcribes, summarizes, archives, and delivers your notes.
- Click the **Clerk** icon in the menu bar to open the main workspace. Click any recording to open the built-in preview window for transcripts, summaries, rich-text copy, and clickable timestamp audio playback, or jump to delivered docs and reprocess older recordings.

> [!TIP]
> **Optional: Enable iCloud sync for iPhone & Apple Watch**
>
> If you like recording on your phone or watch, enable Voice Memos iCloud sync on devices signed into the same Apple ID and those memos will automatically flow into Clerk on your Mac:
>
> - **iPhone**: `Settings` → `[Your Name]` → `iCloud` → `Show All` → turn on **Voice Memos**
> - **Apple Watch**: Paired with your iPhone on the same Apple ID; recordings sync to iPhone and then via iCloud to Mac
> - **Mac**: `System Settings` → `[Your Name]` → `iCloud` → `Show All` → turn on **Voice Memos**

---

## Documentation

The detailed guides are currently maintained in Chinese:

| Document | Description |
| --- | --- |
| [docs/USER_GUIDE.md](docs/USER_GUIDE.md) | Setup wizard, iCloud sync, model management, glossary & prompts, workspace layout |
| [docs/FEISHU_SETUP.md](docs/FEISHU_SETUP.md) | Multi-channel push setup, Feishu self-built app permissions (incl. `wiki:wiki`), Drive/Wiki monthly archive, and link delivery |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Dual-process IPC, dual-engine diarization, 4-stage edit-primitive LLM pipeline |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | Building from source, running unit tests, packaging `Clerk.app` |
| [docs/FAQ.md](docs/FAQ.md) | Troubleshooting sync, Gatekeeper, permissions, model downloads, costs, and memory |

---

## License & Credits

Licensed under the [Apache License 2.0](LICENSE). Third-party dependency and bundled model attributions are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); security and privacy boundaries are documented in [SECURITY.md](SECURITY.md). Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).

Built on top of:

- [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) (MIT)
- [speech-swift](https://github.com/soniqo/speech-swift) (Apache 2.0)
- [Argmax SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift) (MIT)
- [Qwen3-ASR & Qwen3-ForcedAligner](https://github.com/QwenLM/Qwen3-ASR) (Apache 2.0)

Bundled Community-1 and SpeakerKit CoreML diarization weights are licensed under CC BY 4.0 with attribution included.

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

## Buy Me a Coffee

If Clerk saves you time turning voice memos into clear meeting notes, a **Star ⭐** is appreciated — or you can buy the author a coffee ☕

<div align="center">
  <img src="docs/assets/wechat-pay.png" width="220" alt="WeChat Pay QR Code" />
  <p><sub>Scan with WeChat to buy the author a coffee ☕</sub></p>
</div>
