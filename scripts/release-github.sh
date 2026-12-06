#!/bin/bash
# 一键打包并发布到 GitHub Releases（rheatin/Netlas）：
# 用法：./scripts/release-github.sh 0.1.0 "版本更新说明"
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?Usage: ./scripts/release-github.sh <version> [notes]}"
NOTES="${2:-Release v${VERSION}}"
TAG="v${VERSION}"

# 同步更新 Info.plist 版本号
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" AppResources/Info.plist

# 编译正式版并组装签名 Netlas.app
./scripts/build-app.sh

mkdir -p dist
ZIP_PATH="dist/Netlas-${VERSION}.zip"
rm -f "$ZIP_PATH"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent Netlas.app "$ZIP_PATH"
SHA256=$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')

echo "Packaged: $ZIP_PATH"
echo "SHA-256:  $SHA256"

DOWNLOAD_URL="https://github.com/rheatin/Netlas/releases/download/${TAG}/Netlas-${VERSION}.zip"
APPCAST_PATH="dist/appcast.json"
jq -n \
  --arg version "$VERSION" \
  --arg notes "$NOTES" \
  --arg downloadURL "$DOWNLOAD_URL" \
  --arg sha256 "$SHA256" \
  '{version: $version, notes: $notes, downloadURL: $downloadURL, sha256: $sha256}' > "$APPCAST_PATH"

BODY=$(cat <<EOF
${NOTES}

### 安装与校验
- 下载下方 \`Netlas-${VERSION}.zip\` 解压后拖入 \`应用程序\` 文件夹，或在应用内点击「Netlas → 检查更新」一键升级。
- SHA-256: \`${SHA256}\`
EOF
)

if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" "$ZIP_PATH" "$APPCAST_PATH" --clobber
  gh release edit "$TAG" --notes "$BODY"
else
  gh release create "$TAG" "$ZIP_PATH" "$APPCAST_PATH" --title "Netlas ${TAG}" --notes "$BODY"
fi

echo "Published GitHub Release: https://github.com/rheatin/Netlas/releases/tag/${TAG}"
