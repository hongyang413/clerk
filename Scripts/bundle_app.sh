#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CLERK_ENABLE_NATIVE_ML="${CLERK_ENABLE_NATIVE_ML:-1}"
if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
if [[ -z "${SCRATCH_PATH:-}" ]]; then
    if [[ "${CLERK_ENABLE_NATIVE_ML}" == "1" ]]; then
        SCRATCH_PATH="/tmp/clerk-build-native"
    else
        SCRATCH_PATH="/tmp/clerk-build-bundle"
    fi
fi
CONFIGURATION="${CONFIGURATION:-release}"
APP_VERSION="${APP_VERSION:-}"
CREATE_DMG="${CREATE_DMG:-0}"
DMG_ONLY="${DMG_ONLY:-0}"
ALLOW_RELEASED_VERSION="${ALLOW_RELEASED_VERSION:-0}"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/Clerk.app"
DEFAULT_BUNDLED_MODELS_DIR="${ROOT_DIR}/Resources/BundledModels"
EMBED_MODELS_DIR="${EMBED_MODELS_DIR:-}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"

usage() {
    cat <<'EOF'
Usage: Scripts/bundle_app.sh [OPTIONS]

Options:
  --embed-models <dir>   Copy model subdirectories from <dir> into Contents/Resources/Models/
                         to produce a self-contained offline Clerk.app bundle.
  --dmg                  Also package dist/Clerk.app into dist/Clerk-v<version>-arm64.dmg
                         and generate dist/Clerk-v<version>-arm64.dmg.sha256.
  --dmg-only             Skip Swift build/app assembly and package the existing dist/Clerk.app
                         into .dmg + .sha256.
  --version <ver>        Version string for CFBundleShortVersionString and DMG filename
                         (default: 1.0.8; leading 'v' is normalized automatically).
  --allow-released-version
                         Allow building an already-released git tag version even if HEAD
                         differs or the working tree has tracked changes.
  --sign <identity>      Code signing identity (e.g. "Clerk Local Dev", "Developer ID Application: ...",
                         "-" for ad-hoc, or "none" to skip signing).
  -h, --help             Show this help message.

Environment variables:
  CLERK_ENABLE_NATIVE_ML Enable native ML (mlx-audio-swift + speech-swift + Argmax) in build (default: 1)
  CONFIGURATION          Build configuration (default: release)
  APP_VERSION            Alternative way to specify --version
  CREATE_DMG             Set to 1 to also create .dmg and .sha256
  DMG_ONLY               Set to 1 to skip build and only create .dmg and .sha256
  ALLOW_RELEASED_VERSION Set to 1 to bypass the released-version tag guard
  SCRATCH_PATH           SwiftPM scratch path (default: /tmp/clerk-build-native when native ML enabled)
  EMBED_MODELS_DIR       Alternative way to specify --embed-models directory
  CODESIGN_IDENTITY      Alternative way to specify --sign identity (auto-detects "Clerk Local Dev"
                         certificate if available; falls back to ad-hoc "-")
  SWIFT_BUILD_FLAGS      Extra flags passed to `swift build`
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --embed-models)
            if [[ $# -lt 2 || -z "${2}" ]]; then
                echo "Error: --embed-models requires a directory argument" >&2
                exit 1
            fi
            EMBED_MODELS_DIR="$2"
            shift 2
            ;;
        --embed-models=*)
            EMBED_MODELS_DIR="${1#*=}"
            shift
            ;;
        --dmg)
            CREATE_DMG=1
            shift
            ;;
        --dmg-only)
            CREATE_DMG=1
            DMG_ONLY=1
            shift
            ;;
        --version)
            if [[ $# -lt 2 || -z "${2}" ]]; then
                echo "Error: --version requires a version argument" >&2
                exit 1
            fi
            APP_VERSION="$2"
            shift 2
            ;;
        --version=*)
            APP_VERSION="${1#*=}"
            if [[ -z "${APP_VERSION}" ]]; then
                echo "Error: --version requires a non-empty version argument" >&2
                exit 1
            fi
            shift
            ;;
        --sign)
            if [[ $# -lt 2 || -z "${2}" ]]; then
                echo "Error: --sign requires an identity argument" >&2
                exit 1
            fi
            CODESIGN_IDENTITY="$2"
            shift 2
            ;;
        --sign=*)
            CODESIGN_IDENTITY="${1#*=}"
            if [[ -z "${CODESIGN_IDENTITY}" ]]; then
                echo "Error: --sign requires a non-empty identity argument" >&2
                exit 1
            fi
            shift
            ;;
        --allow-released-version)
            ALLOW_RELEASED_VERSION=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ "${DMG_ONLY}" == "1" && -z "${APP_VERSION}" && -f "${APP_BUNDLE}/Contents/Info.plist" ]]; then
    APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist" 2>/dev/null || true)"
fi
APP_VERSION="${APP_VERSION:-1.0.8}"
CLEAN_VERSION="${APP_VERSION#v}"
if [[ -z "${CLEAN_VERSION}" ]]; then
    echo "Error: Invalid version '${APP_VERSION}'" >&2
    exit 1
fi
TAG_VERSION="v${CLEAN_VERSION}"

if [[ "${ALLOW_RELEASED_VERSION}" != "1" ]] && git -C "${ROOT_DIR}" rev-parse --verify --quiet "refs/tags/${TAG_VERSION}" >/dev/null; then
    TAG_COMMIT="$(git -C "${ROOT_DIR}" rev-list -n 1 "refs/tags/${TAG_VERSION}" 2>/dev/null || true)"
    HEAD_COMMIT="$(git -C "${ROOT_DIR}" rev-parse HEAD 2>/dev/null || true)"
    TRACKED_DIRTY="$(git -C "${ROOT_DIR}" status --porcelain --untracked-files=no 2>/dev/null || true)"
    if [[ "${HEAD_COMMIT}" != "${TAG_COMMIT}" || -n "${TRACKED_DIRTY}" ]]; then
        NEXT_VERSION=""
        if [[ "${CLEAN_VERSION}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
            NEXT_VERSION="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((BASH_REMATCH[3] + 1))"
        fi
        echo "Error: Version ${TAG_VERSION} has already been released as a git tag, and the working tree or HEAD has newer changes." >&2
        if [[ -n "${NEXT_VERSION}" ]]; then
            echo "Bump the version instead of overwriting ${TAG_VERSION}, e.g. --version ${NEXT_VERSION}" >&2
        else
            echo "Bump the version instead of overwriting ${TAG_VERSION}." >&2
        fi
        echo "Pass --allow-released-version (or ALLOW_RELEASED_VERSION=1) only if you intentionally need to rebuild ${TAG_VERSION}." >&2
        exit 1
    fi
fi

if [[ "${DMG_ONLY}" != "1" ]]; then

if [[ -n "${EMBED_MODELS_DIR}" ]]; then
    if [[ ! -d "${EMBED_MODELS_DIR}" ]]; then
        echo "Error: Embedded models directory does not exist: ${EMBED_MODELS_DIR}" >&2
        exit 1
    fi
    if [[ -z "$(ls -A "${EMBED_MODELS_DIR}")" ]]; then
        echo "Error: Embedded models directory is empty: ${EMBED_MODELS_DIR}" >&2
        exit 1
    fi
fi

EXTRA_FLAGS=()
if [[ -n "${SWIFT_BUILD_FLAGS:-}" ]]; then
    read -r -a EXTRA_FLAGS <<< "${SWIFT_BUILD_FLAGS}"
fi

echo "Building Clerk (${CONFIGURATION}) using scratch path ${SCRATCH_PATH}..."
swift build --package-path "${ROOT_DIR}" --scratch-path "${SCRATCH_PATH}" -c "${CONFIGURATION}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --product Clerk
swift build --package-path "${ROOT_DIR}" --scratch-path "${SCRATCH_PATH}" -c "${CONFIGURATION}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --product clerk-worker

BIN_DIR="$(swift build --package-path "${ROOT_DIR}" --scratch-path "${SCRATCH_PATH}" -c "${CONFIGURATION}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)"

CLERK_BIN="${BIN_DIR}/Clerk"
WORKER_BIN="${BIN_DIR}/clerk-worker"

if [[ ! -f "${CLERK_BIN}" ]]; then
    echo "Error: Clerk binary not found at ${CLERK_BIN}" >&2
    exit 1
fi

if [[ ! -f "${WORKER_BIN}" ]]; then
    echo "Error: clerk-worker binary not found at ${WORKER_BIN}" >&2
    exit 1
fi

echo "Assembling unsigned ${APP_BUNDLE}..."
if [[ ! -f "${ROOT_DIR}/Resources/AppIcon.icns" && -f "${ROOT_DIR}/Resources/AppIconSource.jpg" && -x "${ROOT_DIR}/Scripts/generate_icon.sh" ]]; then
    echo "Generating AppIcon.icns from Resources/AppIconSource.jpg..."
    "${ROOT_DIR}/Scripts/generate_icon.sh"
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Helpers"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${CLERK_BIN}" "${APP_BUNDLE}/Contents/MacOS/ClerkApp"
cp "${WORKER_BIN}" "${APP_BUNDLE}/Contents/Helpers/clerk-worker"
chmod +x "${APP_BUNDLE}/Contents/MacOS/ClerkApp" "${APP_BUNDLE}/Contents/Helpers/clerk-worker"

if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
if [[ -f "${ROOT_DIR}/Resources/AppIcon.png" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.png" "${APP_BUNDLE}/Contents/Resources/AppIcon.png"
fi
if [[ -d "${BIN_DIR}/Clerk_ClerkApp.bundle" ]]; then
    cp -R "${BIN_DIR}/Clerk_ClerkApp.bundle" "${APP_BUNDLE}/Contents/Resources/Clerk_ClerkApp.bundle"
fi
for notice_file in LICENSE THIRD_PARTY_NOTICES.md; do
    if [[ -f "${ROOT_DIR}/${notice_file}" ]]; then
        cp "${ROOT_DIR}/${notice_file}" "${APP_BUNDLE}/Contents/Resources/${notice_file}"
    fi
done

# Copy SwiftPM resource bundles (e.g. mlx-swift_Cmlx.bundle) and Metal libraries next to clerk-worker and into Resources
for bundle_path in "${BIN_DIR}"/*.bundle; do
    if [[ -d "${bundle_path}" ]]; then
        bundle_name="$(basename "${bundle_path}")"
        if [[ "${bundle_name}" != "Clerk_ClerkApp.bundle" ]]; then
            rm -rf "${APP_BUNDLE}/Contents/Helpers/${bundle_name}" "${APP_BUNDLE}/Contents/Resources/${bundle_name}"
            cp -R "${bundle_path}" "${APP_BUNDLE}/Contents/Helpers/${bundle_name}"
            cp -R "${bundle_path}" "${APP_BUNDLE}/Contents/Resources/${bundle_name}"
        fi
    fi
done

# Fallback: `--build-system native` skips .metal compilation, so reuse prebuilt mlx-swift_Cmlx.bundle if available
if [[ ! -d "${APP_BUNDLE}/Contents/Helpers/mlx-swift_Cmlx.bundle" ]]; then
    for candidate_bundle in \
        "${SCRATCH_PATH}/out/Products/Release/mlx-swift_Cmlx.bundle" \
        "${SCRATCH_PATH}/out/Products/Debug/mlx-swift_Cmlx.bundle" \
        "${ROOT_DIR}/Resources/BundledMetal/mlx-swift_Cmlx.bundle"
    do
        if [[ -s "${candidate_bundle}/Contents/Resources/default.metallib" ]]; then
            echo "Copying fallback MLX Metal bundle from ${candidate_bundle}..."
            cp -R "${candidate_bundle}" "${APP_BUNDLE}/Contents/Helpers/mlx-swift_Cmlx.bundle"
            cp -R "${candidate_bundle}" "${APP_BUNDLE}/Contents/Resources/mlx-swift_Cmlx.bundle"
            break
        fi
    done
fi

# Normalize flat SwiftPM resource bundles under Contents/Helpers/ into standard macOS bundle layout
# so codesign accepts them as signed subcomponents.
for helper_bundle in "${APP_BUNDLE}/Contents/Helpers"/*.bundle; do
    if [[ -d "${helper_bundle}" && ! -f "${helper_bundle}/Contents/Info.plist" ]]; then
        bundle_stem="$(basename "${helper_bundle}" .bundle)"
        bundle_id_slug="$(echo "${bundle_stem}" | tr '_' '-' | tr -cd 'A-Za-z0-9.-')"
        mv "${helper_bundle}" "${helper_bundle}.flat"
        mkdir -p "${helper_bundle}/Contents/Resources"
        cp -R "${helper_bundle}.flat/." "${helper_bundle}/Contents/Resources/"
        rm -rf "${helper_bundle}.flat"
        cat > "${helper_bundle}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>io.github.hongyang413.clerk.bundle.${bundle_id_slug}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${bundle_stem}</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>${CLEAN_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
</dict>
</plist>
EOF
    fi
done

for metallib_name in default.metallib mlx.metallib; do
    if [[ -f "${BIN_DIR}/${metallib_name}" ]]; then
        cp "${BIN_DIR}/${metallib_name}" "${APP_BUNDLE}/Contents/Resources/${metallib_name}"
        ln -sf "../Resources/${metallib_name}" "${APP_BUNDLE}/Contents/Helpers/${metallib_name}"
    fi
done

# Also symlink colocated mlx.metallib & default.metallib next to clerk-worker so MLX primary lookup succeeds
# without placing raw non-Mach-O files inside Contents/Helpers/ (which would fail strict codesign).
CMLX_METALLIB="${APP_BUNDLE}/Contents/Helpers/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
if [[ -s "${CMLX_METALLIB}" ]]; then
    for metallib_name in default.metallib mlx.metallib; do
        if [[ ! -s "${APP_BUNDLE}/Contents/Resources/${metallib_name}" ]]; then
            cp "${CMLX_METALLIB}" "${APP_BUNDLE}/Contents/Resources/${metallib_name}"
        fi
        if [[ ! -e "${APP_BUNDLE}/Contents/Helpers/${metallib_name}" ]]; then
            ln -sf "../Resources/${metallib_name}" "${APP_BUNDLE}/Contents/Helpers/${metallib_name}"
        fi
    done
fi

if [[ "${CLERK_ENABLE_NATIVE_ML}" == "1" ]]; then
    if [[ ! -s "${APP_BUNDLE}/Contents/Helpers/mlx.metallib" || ! -s "${CMLX_METALLIB}" ]]; then
        echo "Error: Missing MLX Metal shader library (mlx.metallib / mlx-swift_Cmlx.bundle) in ${APP_BUNDLE}/Contents/Helpers." >&2
        echo "Build without '--build-system native' (with MetalToolchain) or provide prebuilt mlx-swift_Cmlx.bundle." >&2
        exit 1
    fi
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Clerk</string>
    <key>CFBundleExecutable</key>
    <string>ClerkApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.hongyang413.clerk</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Clerk</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${CLEAN_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

MODELS_DEST="${APP_BUNDLE}/Contents/Resources/Models"
HAS_EMBEDDED_MODELS=0

if [[ -d "${DEFAULT_BUNDLED_MODELS_DIR}" && -n "$(ls -A "${DEFAULT_BUNDLED_MODELS_DIR}")" ]]; then
    mkdir -p "${MODELS_DEST}"
    cp -R "${DEFAULT_BUNDLED_MODELS_DIR}/." "${MODELS_DEST}/"
    HAS_EMBEDDED_MODELS=1
fi

if [[ -n "${EMBED_MODELS_DIR}" ]]; then
    mkdir -p "${MODELS_DEST}"
    cp -R "${EMBED_MODELS_DIR}/." "${MODELS_DEST}/"
    HAS_EMBEDDED_MODELS=1
fi

if [[ "${HAS_EMBEDDED_MODELS}" -eq 1 ]]; then
    EMBEDDED_IDS=()
    for entry in "${MODELS_DEST}"/*; do
        if [[ -d "${entry}" ]]; then
            EMBEDDED_IDS+=("$(basename "${entry}")")
        fi
    done
    echo "Embedded models: ${EMBEDDED_IDS[*]:-(none)}"
    echo "Total bundle size: $(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
else
    echo "Lightweight bundle mode (no embedded models; bundle size: $(du -sh "${APP_BUNDLE}" | awk '{print $1}'))"
fi

echo "Successfully assembled app bundle at ${APP_BUNDLE}"

SIGN_ID=""
SIGN_MODE=""
if [[ "${CODESIGN_IDENTITY}" == "none" ]]; then
    SIGN_MODE="none"
elif [[ -n "${CODESIGN_IDENTITY}" ]]; then
    SIGN_ID="${CODESIGN_IDENTITY}"
    SIGN_MODE="explicit"
else
    DETECTED_LOCAL_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Clerk Local Dev/ {print $2; exit}' || true)"
    if [[ -n "${DETECTED_LOCAL_IDENTITY}" ]]; then
        SIGN_ID="${DETECTED_LOCAL_IDENTITY}"
        SIGN_MODE="auto-local"
    else
        SIGN_ID="-"
        SIGN_MODE="adhoc"
    fi
fi

if [[ "${SIGN_MODE}" == "none" ]]; then
    echo "Skipping code signing (CODESIGN_IDENTITY=none)."
elif [[ "${SIGN_ID}" == "Developer ID Application:"* ]]; then
    echo "Signing ${APP_BUNDLE} with Developer ID identity '${SIGN_ID}' (hardened runtime + timestamp)..."
    for helper_bundle in "${APP_BUNDLE}/Contents/Helpers"/*.bundle; do
        if [[ -d "${helper_bundle}" ]]; then
            codesign --force --timestamp --sign "${SIGN_ID}" "${helper_bundle}"
        fi
    done
    codesign --force --options runtime --timestamp --sign "${SIGN_ID}" "${APP_BUNDLE}/Contents/Helpers/clerk-worker"
    codesign --force --options runtime --timestamp --sign "${SIGN_ID}" "${APP_BUNDLE}"
    echo "Code signing complete (Developer ID: ${SIGN_ID})."
elif [[ "${SIGN_ID}" == "-" ]]; then
    echo "Signing ${APP_BUNDLE} with ad-hoc signature (binding Info.plist and bundle identifier)..."
    for helper_bundle in "${APP_BUNDLE}/Contents/Helpers"/*.bundle; do
        if [[ -d "${helper_bundle}" ]]; then
            codesign --force --sign - "${helper_bundle}"
        fi
    done
    codesign --force --sign - "${APP_BUNDLE}/Contents/Helpers/clerk-worker"
    codesign --force --sign - "${APP_BUNDLE}"
    echo "Code signing complete (ad-hoc)."
    echo "Tip: Create a local self-signed code signing certificate named \"Clerk Local Dev\" (or pass CODESIGN_IDENTITY=...) to retain macOS Full Disk Access across local rebuilds."
else
    echo "Signing ${APP_BUNDLE} with identity '${SIGN_ID}' (${SIGN_MODE})..."
    for helper_bundle in "${APP_BUNDLE}/Contents/Helpers"/*.bundle; do
        if [[ -d "${helper_bundle}" ]]; then
            codesign --force --sign "${SIGN_ID}" "${helper_bundle}"
        fi
    done
    codesign --force --sign "${SIGN_ID}" "${APP_BUNDLE}/Contents/Helpers/clerk-worker"
    codesign --force --sign "${SIGN_ID}" "${APP_BUNDLE}"
    echo "Code signing complete (${SIGN_ID})."
fi
fi

if [[ "${CREATE_DMG}" == "1" ]]; then
    if [[ ! -d "${APP_BUNDLE}" ]]; then
        echo "Error: App bundle not found at ${APP_BUNDLE}. Build it first or omit --dmg-only." >&2
        exit 1
    fi

    DMG_NAME="Clerk-${TAG_VERSION}-arm64.dmg"
    DMG_PATH="${DIST_DIR}/${DMG_NAME}"
    SHA256_PATH="${DMG_PATH}.sha256"

    DMG_STAGING="$(mktemp -d "${TMPDIR:-/tmp}/clerk-dmg.XXXXXX")"
    trap 'rm -rf "${DMG_STAGING}"' EXIT

    echo "Creating release DMG ${DMG_PATH}..."
    ditto "${APP_BUNDLE}" "${DMG_STAGING}/Clerk.app"
    ln -s /Applications "${DMG_STAGING}/Applications"

    rm -f "${DMG_PATH}" "${SHA256_PATH}"
    hdiutil create -volname "Clerk" -srcfolder "${DMG_STAGING}" -ov -format UDZO "${DMG_PATH}"

    (cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256")

    echo "DMG created: ${DMG_PATH} ($(du -sh "${DMG_PATH}" | awk '{print $1}'))"
    echo "SHA-256 written: ${SHA256_PATH}"
    cat "${SHA256_PATH}"
fi
