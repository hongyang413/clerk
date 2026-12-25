# Third-Party Notices

This project (**Clerk / 书记员**) is licensed under the [Apache License, Version 2.0](LICENSE) (Copyright 2026 hongyang413).

Clerk incorporates or depends on the following third-party open-source software and AI models. Original copyright notices and license terms remain with their respective owners.

---

## 1. Vendored & Direct Swift Dependencies

| Component | Repository | License | Notes |
| --- | --- | --- | --- |
| `speech-swift` (subset) | https://github.com/soniqo/speech-swift | Apache License 2.0 | Vendored under `Vendor/speech-swift/` (rev `e2fbb6d3de66ab5cb60440608ce1567e12778e87`). Reduced `Package.swift` removes unrelated server/TTS/capture targets and excludes `SystemAudioTap.swift` and `WAVWriter.swift` to maintain macOS 14.0 compatibility. Original license retained at `Vendor/speech-swift/LICENSE`. |
| `mlx-audio-swift` | https://github.com/Blaizzy/mlx-audio-swift | MIT License | Pinned to rev `ea001a1087a813abd1d73d7267fb9f807bddb319` (`v0.2.2`). Copyright (c) 2025 Prince Canuma. |
| `argmax-oss-swift` (`SpeakerKit`) | https://github.com/argmaxinc/argmax-oss-swift | MIT License | Pinned to rev `65e902c3126d23ee1c0bfe1bbecea5216b108a68`. Copyright (c) 2024 argmax, inc. Includes portions derived from `swift-transformers` (Copyright 2022 Hugging Face SAS, Apache License 2.0; see upstream `NOTICES`). |

---

## 2. Transitive Swift Dependencies (`Package.resolved`)

| Component | Repository | License | Copyright / Notice |
| --- | --- | --- | --- |
| `mlx-swift` | https://github.com/ml-explore/mlx-swift | MIT License | Copyright (c) 2023 ml-explore |
| `swift-transformers` | https://github.com/huggingface/swift-transformers | Apache License 2.0 | Hugging Face SAS |
| `swift-huggingface` | https://github.com/huggingface/swift-huggingface | Apache License 2.0 | Hugging Face SAS |
| `swift-jinja` | https://github.com/huggingface/swift-jinja | Apache License 2.0 | Hugging Face SAS |
| `swift-crypto` | https://github.com/apple/swift-crypto | Apache License 2.0 | Copyright 2019 The SwiftCrypto Project (see upstream `NOTICE.txt`) |
| `swift-asn1` | https://github.com/apple/swift-asn1 | Apache License 2.0 | Copyright 2022 The SwiftASN1 Project (see upstream `NOTICE.txt`; includes derivations from SwiftNIO and Swift OpenAPI Generator, Apache License 2.0) |
| `swift-collections` | https://github.com/apple/swift-collections | Apache License 2.0 | Apple Inc. |
| `swift-numerics` | https://github.com/apple/swift-numerics | Apache License 2.0 | Apple Inc. |
| `swift-argument-parser` | https://github.com/apple/swift-argument-parser | Apache License 2.0 | Apple Inc. |
| `EventSource` | https://github.com/mattt/EventSource | MIT License | Copyright 2025 Mattt |
| `yyjson` | https://github.com/ibireme/yyjson | MIT License | Copyright (c) 2020 YaoYuan |
| `zstd` | https://github.com/facebook/zstd | BSD-3-Clause License | Copyright (c) Meta Platforms, Inc. and affiliates |

---

## 3. AI Models

### Bundled Diarization Models (included in release `.dmg`, fetched via `Scripts/fetch_bundled_models.sh`)

| Model Bundle | Source | Revision | License | Attribution |
| --- | --- | --- | --- | --- |
| `speech-swift-diarizer` (Pyannote Community-1 Core ML) | https://huggingface.co/aufklarer/Pyannote-Community-1-CoreML | `a14e6c420d56e8472850649b016a486fd0acbe81` | CC BY 4.0 | Derived from `pyannote/speaker-diarization-community-1` (rev `3533c8cf8e369892e6b79ff1bf80f7b0286a54ee`). Attribution file bundled at `Contents/Resources/Models/speech-swift-diarizer/LICENSE`. |
| `argmax-speakerkit` (Argmax SpeakerKit Core ML) | https://huggingface.co/argmaxinc/speakerkit-coreml | `556fc52a13327837688f02289457cded017802e9` | CC BY 4.0 | Upstream model `pyannote/speaker-diarization-community-1`. Attribution file bundled at `Contents/Resources/Models/argmax-speakerkit/MODEL-ATTRIBUTION.txt`. |

### User-Downloaded Models (not bundled in repository or `.dmg`)

| Model | Source | License |
| --- | --- | --- |
| `Qwen3-ASR-1.7B-8bit` | https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit (mirror: ModelScope) | Apache License 2.0 (upstream `QwenLM/Qwen3-ASR`) |
| `Qwen3-ForcedAligner-0.6B-8bit` | https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit (mirror: ModelScope) | Apache License 2.0 (upstream `QwenLM/Qwen3-ASR`) |

---

For full license texts of Creative Commons Attribution 4.0 International (CC BY 4.0), see https://creativecommons.org/licenses/by/4.0/legalcode.
For Apache License 2.0, see [LICENSE](LICENSE) or https://www.apache.org/licenses/LICENSE-2.0.
