#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="iOSDeployer"
VERSION="1.0.0"
APP_BUNDLE="$PROJECT_DIR/dist/$APP_NAME.app"
DMG_PATH="$PROJECT_DIR/dist/${APP_NAME}-${VERSION}.dmg"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "==> 未找到 $APP_BUNDLE，正在先执行完整编译打包..."
  bash "$PROJECT_DIR/scripts/package_installer.sh"
fi

if [[ ! -f "$DMG_PATH" ]]; then
  echo "==> 正在生成 DMG 拖拽镜像安装包..."
  DMG_STAGING="/tmp/${APP_NAME}_dmg_staging_$$"
  rm -rf "$DMG_STAGING" "$DMG_PATH"
  mkdir -p "$DMG_STAGING"
  cp -R "$APP_BUNDLE" "$DMG_STAGING/"
  ln -s /Applications "$DMG_STAGING/Applications"

  if ! diskutil image create from "$DMG_STAGING" --volumeName "$APP_NAME $VERSION" --format UDZO "$DMG_PATH"; then
    hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"
  fi
  rm -rf "$DMG_STAGING"
fi

echo ""
echo "✅ DMG 安装包已生成："
ls -lh "$DMG_PATH"
open -R "$DMG_PATH"
