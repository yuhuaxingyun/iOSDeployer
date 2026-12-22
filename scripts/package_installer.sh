#!/usr/bin/env bash
set -euo pipefail

export TMPDIR="/tmp"

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="iOSDeployer"
VERSION="${VERSION:-1.0.0}"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.dmg"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

cd "$PROJECT_DIR"

echo "==> 1/4 编译 Release 应用包..."
bash "$PROJECT_DIR/scripts/build_app.sh"

echo "==> 2/4 生成 macOS 应用图标 (AppIcon.icns)..."
ICNS_PATH="$APP_BUNDLE/Contents/Resources/AppIcon.icns"

ICONSET_DIR="/tmp/${APP_NAME}_icon_$$.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" "$ICNS_PATH" << 'SWIFT_EOF'
import CoreGraphics
import Foundation
import ImageIO

let iconsetDir = CommandLine.arguments[1]
let icnsPath = CommandLine.arguments[2]

func renderIconPNG(size px: Int) -> Data {
    let s = CGFloat(px)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // macOS squircle rounded rect with blue-indigo gradient
    let inset = s * 0.08
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: s * 0.21, cornerHeight: s * 0.21, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        CGColor(colorSpace: colorSpace, components: [0.14, 0.45, 0.98, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.28, 0.22, 0.86, 1.0])!
    ] as CFArray
    let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: s),
        end: CGPoint(x: s, y: 0),
        options: []
    )
    ctx.restoreGState()

    // Stylized iPhone outline
    let phoneW = s * 0.34
    let phoneH = s * 0.56
    let phoneRect = CGRect(x: (s - phoneW) / 2, y: (s - phoneH) / 2, width: phoneW, height: phoneH)
    let phonePath = CGPath(roundedRect: phoneRect, cornerWidth: s * 0.06, cornerHeight: s * 0.06, transform: nil)
    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.16)
    ctx.addPath(phonePath)
    ctx.fillPath()

    ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.95)
    ctx.setLineWidth(max(1.2, s * 0.032))
    ctx.addPath(phonePath)
    ctx.strokePath()

    // Dynamic island pill
    let islandW = phoneW * 0.34
    let islandH = max(1.0, s * 0.022)
    let islandRect = CGRect(
        x: (s - islandW) / 2,
        y: phoneRect.maxY - s * 0.075,
        width: islandW,
        height: islandH
    )
    let islandPath = CGPath(roundedRect: islandRect, cornerWidth: islandH / 2, cornerHeight: islandH / 2, transform: nil)
    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.9)
    ctx.addPath(islandPath)
    ctx.fillPath()

    // Downward install arrow in center
    let cx = s * 0.5
    let topY = s * 0.58
    let botY = s * 0.36
    let headSize = s * 0.085
    ctx.setStrokeColor(red: 0.45, green: 0.96, blue: 0.72, alpha: 1.0)
    ctx.setLineWidth(max(1.2, s * 0.042))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: cx, y: topY))
    ctx.addLine(to: CGPoint(x: cx, y: botY))
    ctx.move(to: CGPoint(x: cx - headSize, y: botY + headSize))
    ctx.addLine(to: CGPoint(x: cx, y: botY))
    ctx.addLine(to: CGPoint(x: cx + headSize, y: botY + headSize))
    ctx.strokePath()

    let image = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

// 1. Write standard .iconset PNGs for Apple's iconutil
let iconsetFiles: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

var pngCache: [Int: Data] = [:]
for (filename, px) in iconsetFiles {
    let png = pngCache[px] ?? renderIconPNG(size: px)
    pngCache[px] = png
    try png.write(to: URL(fileURLWithPath: iconsetDir).appendingPathComponent(filename))
}

// 2. Fallback ICNS writer using ONLY official PNG-native FourCCs
// (Never write icp4/icp5/icp6 with PNG data, as Finder misparses small icp* chunks as garbled pixels)
let chunks: [(String, Int)] = [
    ("ic11", 32),   // 16x16@2x PNG
    ("ic12", 64),   // 32x32@2x PNG
    ("ic07", 128),  // 128x128 PNG
    ("ic13", 256),  // 128x128@2x PNG
    ("ic08", 256),  // 256x256 PNG
    ("ic14", 512),  // 256x256@2x PNG
    ("ic09", 512),  // 512x512 PNG
    ("ic10", 1024)  // 512x512@2x PNG
]

var body = Data()
for (fourCC, px) in chunks {
    let png = pngCache[px] ?? renderIconPNG(size: px)
    body.append(contentsOf: fourCC.utf8)
    var chunkLen = UInt32(png.count + 8).bigEndian
    body.append(Data(bytes: &chunkLen, count: 4))
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalLen = UInt32(body.count + 8).bigEndian
icns.append(Data(bytes: &totalLen, count: 4))
icns.append(body)

try icns.write(to: URL(fileURLWithPath: icnsPath))
SWIFT_EOF

# Prefer Apple's native iconutil when available (e.g. GitHub Actions macOS runner / local Terminal)
if iconutil -c icns "$ICONSET_DIR" -o "${ICNS_PATH}.tmp" 2>/dev/null; then
  mv "${ICNS_PATH}.tmp" "$ICNS_PATH"
else
  rm -f "${ICNS_PATH}.tmp"
fi
rm -rf "$ICONSET_DIR"

# Update Info.plist with version, icon & app category
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconFile" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :LSApplicationCategoryType" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :LSApplicationCategoryType string public.app-category.developer-tools" "$APP_BUNDLE/Contents/Info.plist"

echo "==> 3/4 对应用包进行代码签名 ($SIGN_IDENTITY)..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> 4/4 生成 DMG 拖拽安装包 ($DMG_PATH)..."
DMG_STAGING="/tmp/${APP_NAME}_dmg_staging_$$"
rm -rf "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$DMG_STAGING"
COPYFILE_DISABLE=1 cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

DMG_CREATED=0
for attempt in 1 2 3; do
  if hdiutil create \
    -volname "$APP_NAME $VERSION" \
    -srcfolder "$DMG_STAGING" \
    -fs HFS+ \
    -ov \
    -format UDZO \
    "$DMG_PATH"; then
    DMG_CREATED=1
    break
  fi
  echo "hdiutil 第 $attempt 次尝试未成功，等待后重试..."
  rm -f "$DMG_PATH"
  sleep 2
done
rm -rf "$DMG_STAGING"

echo ""
if [[ "$DMG_CREATED" -eq 1 ]]; then
  echo "✅ DMG 安装包生成完成："
  ls -lh "$DMG_PATH"
else
  echo "错误：DMG 生成失败" >&2
  exit 1
fi
