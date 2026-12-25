# speech-swift diarization subset

This directory contains the minimum speech-swift sources required by Clerk:

- `AudioCommon`
- `MLXCommon`
- `SpeechVAD` (Community-1 Core ML diarization)

Upstream: <https://github.com/soniqo/speech-swift>  
Pinned revision: `e2fbb6d3de66ab5cb60440608ce1567e12778e87`  
License: Apache License 2.0 (see `LICENSE`)

The reduced `Package.swift` removes unrelated server, chat, TTS, and capture
targets so Clerk can keep its macOS 14 deployment target. `SystemAudioTap.swift`
and `WAVWriter.swift` are excluded because they are not used by diarization and
use APIs newer than macOS 14.0.
