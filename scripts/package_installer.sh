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
import CoreGraphics
import Foundation
import ImageIO

let icnsPath = CommandLine.arguments[1]

func renderIconPNG(size px: Int) -> Data {
    let s = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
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
    ctx.setLineWidth(max(1.5, s * 0.032))
    ctx.addPath(phonePath)
    ctx.strokePath()

    // Dynamic island pill
    let islandW = phoneW * 0.34
    let islandH = max(1.5, s * 0.022)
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
    ctx.setLineWidth(max(1.5, s * 0.042))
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

# Update Info.plist with version, icon & app category
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconFile" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :LSApplicationCategoryType" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :LSApplicationCategoryType string public.app-category.developer-tools" "$APP_BUNDLE/Contents/Info.plist"

echo "==> 3/5 对应用包进行代码签名 ($SIGN_IDENTITY)..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> 4/5 生成 PKG 向导安装包 ($PKG_PATH)..."
PKG_ROOT="/tmp/${APP_NAME}_pkg_root_$$"
COMPONENT_PLIST="/tmp/${APP_NAME}_component_$$.plist"
DISTRIBUTION_XML="/tmp/${APP_NAME}_distribution_$$.xml"
rm -rf "$PKG_ROOT" "$COMPONENT_PLIST" "$DISTRIBUTION_XML" "$PKG_COMPONENT_PATH" "$PKG_PATH"
mkdir -p "$PKG_ROOT"
COPYFILE_DISABLE=1 cp -R "$APP_BUNDLE" "$PKG_ROOT/"
find "$PKG_ROOT" -name '._*' -delete 2>/dev/null || true

# Explicit component plist: strictly disable relocation so Installer ALWAYS installs to /Applications/iOSDeployer.app
cat > "$COMPONENT_PLIST" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
    <dict>
        <key>BundleHasStrictIdentifier</key>
        <true/>
        <key>BundleIsRelocatable</key>
        <false/>
        <key>BundleIsVersionChecked</key>
        <true/>
        <key>BundleOverwriteAction</key>
        <string>upgrade</string>
        <key>RootRelativeBundlePath</key>
        <string>${APP_NAME}.app</string>
    </dict>
</array>
</plist>
EOF

pkgbuild \
  --root "$PKG_ROOT" \
  --component-plist "$COMPONENT_PLIST" \
  --install-location "/Applications" \
  --identifier "$BUNDLE_ID" \
  --version "$VERSION" \
  "$PKG_COMPONENT_PATH"
rm -rf "$PKG_ROOT" "$COMPONENT_PLIST"

# Explicit distribution XML: lock installation domain to local system (/Applications)
cat > "$DISTRIBUTION_XML" << EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>${APP_NAME} ${VERSION}</title>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <choices-outline>
        <line choice="default">
            <line choice="${BUNDLE_ID}"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="${BUNDLE_ID}" visible="false">
        <pkg-ref id="${BUNDLE_ID}"/>
    </choice>
    <pkg-ref id="${BUNDLE_ID}" version="${VERSION}" onConclusion="none">$(basename "$PKG_COMPONENT_PATH")</pkg-ref>
</installer-gui-script>
EOF

productbuild \
  --distribution "$DISTRIBUTION_XML" \
  --package-path "$(dirname "$PKG_COMPONENT_PATH")" \
  "$PKG_PATH"
rm -f "$PKG_COMPONENT_PATH" "$DISTRIBUTION_XML"

echo "==> 5/5 生成 DMG 拖拽安装包 ($DMG_PATH)..."
DMG_STAGING="/tmp/${APP_NAME}_dmg_staging_$$"
rm -rf "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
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
  echo "✅ 安装包全部生成完成："
  ls -lh "$PKG_PATH" "$DMG_PATH"
else
  echo "⚠️ 当前环境无法创建 DMG（如在沙盒内），已生成 PKG："
  ls -lh "$PKG_PATH"
  if [[ "${CI:-}" == "true" ]]; then
    echo "错误：CI 环境下 DMG 生成失败" >&2
    exit 1
  fi
fi
