#!/usr/bin/env bash
set -euo pipefail

APP_NAME="SoundWave"
BUNDLE_DIR="${APP_NAME}.app"
CONTENTS_DIR="${BUNDLE_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Generating AppIcon.icns..."
mkdir -p assets
go run scripts/gen_icon.go assets/icon_1024.png

ICONSET_DIR=$(mktemp -d)/AppIcon.iconset
mkdir -p "${ICONSET_DIR}"
for sz in 16 32 128 256 512; do
  sips -z "${sz}" "${sz}" assets/icon_1024.png --out "${ICONSET_DIR}/icon_${sz}x${sz}.png" >/dev/null
  dbl=$((sz * 2))
  sips -z "${dbl}" "${dbl}" assets/icon_1024.png --out "${ICONSET_DIR}/icon_${sz}x${sz}@2x.png" >/dev/null
done

echo "==> Building ${APP_NAME} (Go + MyGo + Core Audio)..."
rm -rf "${BUNDLE_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "$(dirname "${ICONSET_DIR}")"

CGO_ENABLED=1 go build -ldflags="-s -w" -o "${MACOS_DIR}/${APP_NAME}" .

cat > "${CONTENTS_DIR}/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>SoundWave</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.soundwave.mixer</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SoundWave</string>
    <key>CFBundleDisplayName</key>
    <string>SoundWave</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.2</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>SoundWave 需要系统音频捕获权限，以便按应用独立调节音量并渲染实时声波特效。</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing ${BUNDLE_DIR}..."
codesign --force --deep --sign - "${BUNDLE_DIR}"

if [[ "${1:-}" == "--install" ]]; then
  echo "==> Installing to /Applications/${BUNDLE_DIR}..."
  pkill -x "${APP_NAME}" 2>/dev/null || true
  rm -rf "/Applications/${BUNDLE_DIR}"
  cp -R "${BUNDLE_DIR}" "/Applications/${BUNDLE_DIR}"
  echo "==> Installed to /Applications/${BUNDLE_DIR}"
fi

echo "==> Done! Built ${BUNDLE_DIR} ($(du -sh "${BUNDLE_DIR}" | awk '{print $1}'))"
