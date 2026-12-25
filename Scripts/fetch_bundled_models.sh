#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODELS_DIR="${ROOT_DIR}/Resources/BundledModels"
PRIMARY_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}"
PRIMARY_ENDPOINT="${PRIMARY_ENDPOINT%/}"
FALLBACK_ENDPOINT="https://huggingface.co"

fetch_model() {
    local target_name="$1"
    local repo="$2"
    local revision="$3"
    shift 3
    local files=("$@")
    local target_dir="${MODELS_DIR}/${target_name}"
    mkdir -p "${target_dir}"

    local entry rel expected_size dest parent part primary_url fallback_url actual_size
    for entry in "${files[@]}"; do
        rel="${entry%%:*}"
        expected_size="${entry##*:}"
        dest="${target_dir}/${rel}"
        parent="$(dirname "${dest}")"
        mkdir -p "${parent}"

        if [[ -f "${dest}" ]]; then
            actual_size="$(stat -f%z "${dest}")"
            if [[ "${actual_size}" == "${expected_size}" ]]; then
                continue
            fi
        fi

        part="${parent}/.$(basename "${dest}").part"
        primary_url="${PRIMARY_ENDPOINT}/${repo}/resolve/${revision}/${rel}"
        fallback_url="${FALLBACK_ENDPOINT}/${repo}/resolve/${revision}/${rel}"
        echo "Fetching ${target_name}/${rel} (${expected_size} bytes)..."
        if ! curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "${part}" "${primary_url}"; then
            if [[ "${PRIMARY_ENDPOINT}" != "${FALLBACK_ENDPOINT}" ]]; then
                echo "Primary endpoint failed, falling back to Hugging Face..."
                curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "${part}" "${fallback_url}"
            else
                return 1
            fi
        fi

        actual_size="$(stat -f%z "${part}")"
        if [[ "${actual_size}" != "${expected_size}" ]]; then
            echo "Error: Size mismatch for ${target_name}/${rel}: expected ${expected_size}, got ${actual_size}" >&2
            rm -f "${part}"
            return 1
        fi
        mv "${part}" "${dest}"
    done
}

fetch_model "speech-swift-diarizer" \
    "aufklarer/Pyannote-Community-1-CoreML" \
    "a14e6c420d56e8472850649b016a486fd0acbe81" \
    "LICENSE:404" \
    "config.json:4154" \
    "plda.safetensors:199624" \
    "embedding.mlmodelc/analytics/coremldata.bin:243" \
    "embedding.mlmodelc/coremldata.bin:345" \
    "embedding.mlmodelc/model.mil:76426" \
    "embedding.mlmodelc/weights/weight.bin:27430272" \
    "segmentation.mlmodelc/analytics/coremldata.bin:243" \
    "segmentation.mlmodelc/coremldata.bin:328" \
    "segmentation.mlmodelc/model.mil:27100" \
    "segmentation.mlmodelc/weights/weight.bin:5960448"

fetch_model "argmax-speakerkit" \
    "argmaxinc/speakerkit-coreml" \
    "556fc52a13327837688f02289457cded017802e9" \
    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/analytics/coremldata.bin:243" \
    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/coremldata.bin:497" \
    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/metadata.json:3757" \
    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil:193092" \
    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin:1520986" \
    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/analytics/coremldata.bin:243" \
    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/coremldata.bin:497" \
    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/metadata.json:3674" \
    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/model.mil:178974" \
    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/weights/weight.bin:5760346" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/analytics/coremldata.bin:243" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/coremldata.bin:370" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/metadata.json:2367" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/model.mil:451487" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin:6661888" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/analytics/coremldata.bin:243" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/coremldata.bin:330" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/metadata.json:1979" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/model.mil:14224" \
    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/weights/weight.bin:2181696" \
    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/analytics/coremldata.bin:243" \
    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/coremldata.bin:327" \
    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/metadata.json:1766" \
    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/model.mil:8128" \
    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin:199040"

if [[ ! -f "${MODELS_DIR}/argmax-speakerkit/MODEL-ATTRIBUTION.txt" ]]; then
    cat > "${MODELS_DIR}/argmax-speakerkit/MODEL-ATTRIBUTION.txt" <<'EOF'
Argmax SpeakerKit CoreML

This derived model bundle is distributed under the Creative Commons
Attribution 4.0 International license (CC BY 4.0):
https://creativecommons.org/licenses/by/4.0/legalcode

Source: https://huggingface.co/argmaxinc/speakerkit-coreml
Source revision: 556fc52a13327837688f02289457cded017802e9
Upstream model: pyannote/speaker-diarization-community-1

W8A16 and W32A32 segmenter variants are included so Clerk can select the
appropriate Core ML model on macOS 14 and macOS 15 or later.
EOF
fi

echo "Bundled diarization models ready in ${MODELS_DIR}"
