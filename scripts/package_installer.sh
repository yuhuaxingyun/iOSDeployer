#!/usr/bin/env bash
set -euo pipefail

export TMPDIR="/tmp"

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="iOSDeployer"
VERSION="${VERSION:-1.0.0}"
BUNDLE_ID="com.local.iOSDeployer"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.dmg"
PKG_COMPONENT_PATH="/tmp/${APP_NAME}-component.pkg"
PKG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.pkg"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

cd "$PROJECT_DIR"

echo "==> 1/5 编译 Release 应用包..."
bash "$PROJECT_DIR/scripts/build_app.sh"

echo "==> 2/5 生成 macOS 应用图标 (AppIcon.icns)..."
ICNS_PATH="$APP_BUNDLE/Contents/Resources/AppIcon.icns"

swift - "$ICNS_PATH" << 'SWIFT_EOF'
import AppKit
import Foundation

let icnsPath = CommandLine.arguments[1]

func renderIconPNG(size px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS squircle background with blue-indigo gradient
    let inset = s * 0.08
    let bgRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.21, yRadius: s * 0.21)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.14, green: 0.45, blue: 0.98, alpha: 1.0),
        NSColor(calibratedRed: 0.28, green: 0.22, blue: 0.86, alpha: 1.0)
    ])!
    gradient.draw(in: bgPath, angle: -55)

    // Stylized iPhone outline
    let phoneW = s * 0.34
    let phoneH = s * 0.56
    let phoneRect = NSRect(x: (s - phoneW) / 2, y: (s - phoneH) / 2, width: phoneW, height: phoneH)
    let phonePath = NSBezierPath(roundedRect: phoneRect, xRadius: s * 0.06, yRadius: s * 0.06)
    NSColor.white.withAlphaComponent(0.16).setFill()
    phonePath.fill()
    NSColor.white.withAlphaComponent(0.95).setStroke()
    phonePath.lineWidth = max(1.5, s * 0.032)
    phonePath.stroke()

    // Dynamic island pill
    let islandW = phoneW * 0.34
    let islandH = max(1.5, s * 0.022)
    let islandRect = NSRect(
        x: (s - islandW) / 2,
        y: phoneRect.maxY - s * 0.075,
        width: islandW,
        height: islandH
    )
    NSColor.white.withAlphaComponent(0.9).setFill()
    NSBezierPath(roundedRect: islandRect, xRadius: islandH / 2, yRadius: islandH / 2).fill()

    // Downward install arrow in center
    let arrowPath = NSBezierPath()
    let cx = s * 0.5
    let topY = s * 0.58
    let botY = s * 0.36
    let headSize = s * 0.085
    arrowPath.move(to: NSPoint(x: cx, y: topY))
    arrowPath.line(to: NSPoint(x: cx, y: botY))
    arrowPath.move(to: NSPoint(x: cx - headSize, y: botY + headSize))
    arrowPath.line(to: NSPoint(x: cx, y: botY))
    arrowPath.line(to: NSPoint(x: cx + headSize, y: botY + headSize))
    arrowPath.lineCapStyle = .round
    arrowPath.lineJoinStyle = .round
    arrowPath.lineWidth = max(1.5, s * 0.042)
    NSColor(calibratedRed: 0.45, green: 0.96, blue: 0.72, alpha: 1.0).setStroke()
    arrowPath.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// Assemble standard Apple ICNS container with PNG icon chunks
let chunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

var body = Data()
for (fourCC, px) in chunks {
    let png = renderIconPNG(size: px)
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

# Update Info.plist with icon & app category
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconFile" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :LSApplicationCategoryType" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :LSApplicationCategoryType string public.app-category.developer-tools" "$APP_BUNDLE/Contents/Info.plist"

echo "==> 3/5 对应用包进行代码签名 ($SIGN_IDENTITY)..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> 4/5 生成 PKG 向导安装包 ($PKG_PATH)..."
PKG_ROOT="/tmp/${APP_NAME}_pkg_root_$$"
rm -rf "$PKG_ROOT" "$PKG_COMPONENT_PATH" "$PKG_PATH"
mkdir -p "$PKG_ROOT"
cp -R "$APP_BUNDLE" "$PKG_ROOT/"

pkgbuild \
  --root "$PKG_ROOT" \
  --install-location "/Applications" \
  --identifier "$BUNDLE_ID" \
  --version "$VERSION" \
  "$PKG_COMPONENT_PATH"
rm -rf "$PKG_ROOT"

productbuild \
  --package "$PKG_COMPONENT_PATH" \
  "$PKG_PATH"
rm -f "$PKG_COMPONENT_PATH"

echo "==> 5/5 生成 DMG 拖拽安装包 ($DMG_PATH)..."
DMG_STAGING="/tmp/${APP_NAME}_dmg_staging_$$"
rm -rf "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

if hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$DMG_STAGING" \
  -ov \
  -format UDZO \
  "$DMG_PATH" 2>/dev/null; then
  DMG_CREATED=1
else
  DMG_CREATED=0
  echo "提示：当前沙盒环境不支持挂载虚拟磁盘创建 DMG，若需 .dmg 请在本机终端执行：bash \"$PROJECT_DIR/scripts/package_installer.sh\""
fi
rm -rf "$DMG_STAGING"

echo ""
echo "✅ 打包完成："
ls -lh "$PKG_PATH"
if [[ "$DMG_CREATED" -eq 1 ]]; then
  ls -lh "$DMG_PATH"
fi
