#!/bin/bash
# 构建 Netlas.app：swift build -c release + 组装 app bundle + ad-hoc 签名。
set -e
cd "$(dirname "$0")/.."
swift build -c release
BIN=".build/release/Netlas"
APP="Netlas.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Netlas"
cp AppResources/Info.plist "$APP/Contents/Info.plist"
if [ -f "AppResources/AppIcon.icns" ]; then
  cp AppResources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
for lproj in AppResources/*.lproj; do
  [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done
codesign -s - --force "$APP"
echo "Built $APP"
ls -la "$APP/Contents/MacOS/Netlas"
