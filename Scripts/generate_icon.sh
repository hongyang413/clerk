#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_IMAGE="${1:-${ROOT_DIR}/Resources/AppIconSource.jpg}"
OUT_PNG="${ROOT_DIR}/Resources/AppIcon.png"
APP_RES_PNG="${ROOT_DIR}/Sources/ClerkApp/Resources/AppIcon.png"
OUT_ICNS="${ROOT_DIR}/Resources/AppIcon.icns"

if [[ ! -f "${SOURCE_IMAGE}" ]]; then
    echo "Error: Source icon image not found at ${SOURCE_IMAGE}" >&2
    exit 1
fi

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
export TMPDIR="${TMPDIR:-/tmp}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"

mkdir -p "${ROOT_DIR}/Resources" "${ROOT_DIR}/Sources/ClerkApp/Resources"

swift - "${SOURCE_IMAGE}" "${OUT_PNG}" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: swift - <source_image> <output_png>\n", stderr)
    exit(1)
}

let sourceURL = URL(fileURLWithPath: args[1])
let outputURL = URL(fileURLWithPath: args[2])

guard let nsImage = NSImage(contentsOf: sourceURL),
      let cgSource = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source image at \(sourceURL.path)\n", stderr)
    exit(1)
}

// Crop 1px inside the measured outer squircle rim (170..853) to eliminate dark JPEG outer background.
let cropRect = CGRect(x: 171, y: 171, width: 682, height: 682)
guard let cropped = cgSource.cropping(to: cropRect) else {
    fputs("Failed to crop source image\n", stderr)
    exit(1)
}

let canvasSize = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

guard let ctx = CGContext(
    data: nil,
    width: canvasSize,
    height: canvasSize,
    bitsPerComponent: 8,
    bytesPerRow: canvasSize * 4,
    space: colorSpace,
    bitmapInfo: bitmapInfo
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

// macOS HIG standard 824x824 squircle on 1024x1024 canvas
let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let cornerRadius: CGFloat = 185.4
let squirclePath = CGPath(
    roundedRect: iconRect,
    cornerWidth: cornerRadius,
    cornerHeight: cornerRadius,
    transform: nil
)

// Subtle outer drop shadow
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -10),
    blur: 24,
    color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
)
ctx.setFillColor(CGColor(red: 0.08, green: 0.11, blue: 0.16, alpha: 1.0))
ctx.addPath(squirclePath)
ctx.fillPath()
ctx.restoreGState()

// Clip to squircle and draw cropped artwork
ctx.saveGState()
ctx.addPath(squirclePath)
ctx.clip()
ctx.interpolationQuality = .high
ctx.draw(cropped, in: iconRect)
ctx.restoreGState()

guard let outputImage = ctx.makeImage() else {
    fputs("Failed to render output CGImage\n", stderr)
    exit(1)
}

let rep = NSBitmapImageRep(cgImage: outputImage)
rep.size = NSSize(width: canvasSize, height: canvasSize)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

try pngData.write(to: outputURL)
SWIFT

cp "${OUT_PNG}" "${APP_RES_PNG}"

TMP_DIR="$(mktemp -d "${TMPDIR}/clerk-iconset.XXXXXX")"
TMP_ICONSET="${TMP_DIR}/AppIcon.iconset"
mkdir -p "${TMP_ICONSET}"
trap 'rm -rf "${TMP_DIR}"' EXIT

/usr/bin/sips -z 16 16     "${OUT_PNG}" --out "${TMP_ICONSET}/icon_16x16.png"      >/dev/null
/usr/bin/sips -z 32 32     "${OUT_PNG}" --out "${TMP_ICONSET}/icon_16x16@2x.png"   >/dev/null
/usr/bin/sips -z 32 32     "${OUT_PNG}" --out "${TMP_ICONSET}/icon_32x32.png"      >/dev/null
/usr/bin/sips -z 64 64     "${OUT_PNG}" --out "${TMP_ICONSET}/icon_32x32@2x.png"   >/dev/null
/usr/bin/sips -z 128 128   "${OUT_PNG}" --out "${TMP_ICONSET}/icon_128x128.png"    >/dev/null
/usr/bin/sips -z 256 256   "${OUT_PNG}" --out "${TMP_ICONSET}/icon_128x128@2x.png" >/dev/null
/usr/bin/sips -z 256 256   "${OUT_PNG}" --out "${TMP_ICONSET}/icon_256x256.png"    >/dev/null
/usr/bin/sips -z 512 512   "${OUT_PNG}" --out "${TMP_ICONSET}/icon_256x256@2x.png" >/dev/null
/usr/bin/sips -z 512 512   "${OUT_PNG}" --out "${TMP_ICONSET}/icon_512x512.png"    >/dev/null
/usr/bin/sips -z 1024 1024 "${OUT_PNG}" --out "${TMP_ICONSET}/icon_512x512@2x.png" >/dev/null

/usr/bin/iconutil -c icns "${TMP_ICONSET}" -o "${OUT_ICNS}"

echo "Generated ${OUT_PNG}, ${APP_RES_PNG}, and ${OUT_ICNS}"
