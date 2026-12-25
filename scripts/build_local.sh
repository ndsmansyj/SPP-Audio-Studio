#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-1.0.8}"
BUILD_NUMBER="${BUILD_NUMBER:-131}"
SOURCE_COMMIT="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
SOURCE_DESCRIBE="$(git -C "$ROOT" describe --tags --always 2>/dev/null || echo unknown)"
SOURCE_STATE="dirty"
if [ -z "$(git -C "$ROOT" status --porcelain --untracked-files=normal 2>/dev/null)" ]; then SOURCE_STATE="clean"; fi
BUILD_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
STAMP="$(date +%Y%m%d-%H%M%S)"
MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export MACOSX_DEPLOYMENT_TARGET
TARGET="arm64-apple-macos${MACOSX_DEPLOYMENT_TARGET}"
BUILD="$ROOT/build/$STAMP"
APP_NAME="SPP Audio Studio"
BUNDLE_ID="com.spp.audio-studio"
if [[ "${SPP_INTERVAL_PREVIEW:-0}" == 1 ]]; then
  APP_NAME="SPP Audio Studio 101 Pulse"
  BUNDLE_ID="com.spp.audio-studio.interval-pulse"
fi
APP="$BUILD/$APP_NAME.app"
PYTHON_CORE_SOURCE="${SPP_PYTHON_CORE_SOURCE:-$HOME/.local/share/uv/python/cpython-3.11.15-macos-aarch64-none}"

if [ ! -x "$PYTHON_CORE_SOURCE/bin/python3.11" ]; then
  echo "Missing relocatable Python 3.11 core: $PYTHON_CORE_SOURCE" >&2
  echo "Set SPP_PYTHON_CORE_SOURCE to a relocatable Apple Silicon Python 3.11 directory." >&2
  exit 2
fi

mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources/worker"
mkdir -p "$APP/Contents/Resources/bin"
mkdir -p "$APP/Contents/Resources/runtime"
printf 'version=%s\nbuild=%s\nsource_commit=%s\nsource_describe=%s\nsource_state=%s\nbuilt_at_utc=%s\n' \
  "$VERSION" "$BUILD_NUMBER" "$SOURCE_COMMIT" "$SOURCE_DESCRIBE" "$SOURCE_STATE" "$BUILD_UTC" \
  > "$APP/Contents/Resources/BUILD-INFO.txt"

# 101interval · Studio 03. Keep the original pixel-art icon for legacy builds.
cp "$ROOT/assets/icon/101interval-Studio.icns" "$APP/Contents/Resources/AppIcon.icns"

cp "$ROOT/assets/interval/interval-wave.cjs" "$APP/Contents/Resources/interval-wave.cjs"
cp "$ROOT/assets/interval/wide-ink.png" "$APP/Contents/Resources/IntervalMark.png"

SPARKLE=$("$ROOT/scripts/sparkle.sh")
mkdir -p "$APP/Contents/Frameworks"
ditto --noextattr --noqtn "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$SPARKLE/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"

swiftc -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -swift-version 5 -parse-as-library -target "$TARGET" "$ROOT"/app/*.swift "$ROOT/resolve_audio/Audio.swift" \
  -framework SwiftUI -framework AppKit -framework AVFoundation -framework UniformTypeIdentifiers \
  -o "$APP/Contents/MacOS/SPPAudioStudio"

cp "$ROOT/worker/spp_worker.py" "$ROOT/worker/qwen_bridge.py" "$ROOT/worker/mel_bridge.py" "$ROOT/worker/local_api.py" "$APP/Contents/Resources/worker/"

# Bundle a relocatable Python core so clean Macs never need /usr/bin/python3 or Xcode Command Line Tools.
ditto --noextattr --noqtn "$PYTHON_CORE_SOURCE" "$APP/Contents/Resources/runtime/python"
chmod 755 "$APP/Contents/Resources/runtime/python/bin/python3.11"
python3 -B "$ROOT/scripts/prepare_runtime.py" prepare "$APP/Contents/Resources/runtime/python"

swiftc -O -target "$TARGET" "$ROOT/format_converter/main.swift" \
  -framework AppKit -framework UniformTypeIdentifiers \
  -o "$APP/Contents/Resources/bin/format_converter"

chmod 755 "$APP/Contents/MacOS/SPPAudioStudio" "$APP/Contents/Resources/bin/format_converter"

verify_minos() {
  local binary="$1"
  local actual
  actual="$(otool -l "$binary" | awk '$1 == "minos" { print $2; exit }')"
  if [ "$actual" != "$MACOSX_DEPLOYMENT_TARGET" ]; then
    echo "Deployment target mismatch: $binary has minos $actual, expected $MACOSX_DEPLOYMENT_TARGET" >&2
    exit 3
  fi
}

verify_minos "$APP/Contents/MacOS/SPPAudioStudio"
verify_minos "$APP/Contents/Resources/bin/format_converter"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDisplayName</key><string>$APP_NAME</string>
<key>CFBundleExecutable</key><string>SPPAudioStudio</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>$APP_NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>$BUNDLE_ID.resolve</string>
<key>CFBundleURLSchemes</key><array><string>spp-audio-studio</string></array>
</dict></array>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>SPPSourceCommit</key><string>$SOURCE_COMMIT</string>
<key>SPPSourceDescribe</key><string>$SOURCE_DESCRIBE</string>
<key>SPPSourceTreeState</key><string>$SOURCE_STATE</string>
<key>SPPBuildUTC</key><string>$BUILD_UTC</string>
<key>SUFeedURL</key><string>https://raw.githubusercontent.com/ndsmansyj/SPP-Audio-Studio/main/updates/macos.xml</string>
<key>SUPublicEDKey</key><string>XsowALeJ5kK6TVeGRz1ER7n5cjw1phuxwT9JMFYdbTo=</string>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SURequireSignedFeed</key><true/>
<key>SURequireFeedBundleIdentifier</key><true/>
<key>SUEnableAutomaticChecks</key><true/>
<key>SUScheduledCheckInterval</key><integer>86400</integer>
<key>SUAllowsAutomaticUpdates</key><false/>
<key>SUAllowsPackageUpdates</key><false/>
<key>LSMinimumSystemVersion</key><string>$MACOSX_DEPLOYMENT_TARGET</string>
<key>NSMicrophoneUsageDescription</key><string>用 Mac 麦克风录制你朗读的声音，作为本机声音克隆或人声模板的参考音。仅在点击开始录音后录制。</string>
<key>NSAudioCaptureUsageDescription</key><string>使 101interval 波形跟随 Mac 播放的声音变化。仅在本机计算频段，不保存或上传音频。</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

mkdir -p "$APP/Contents/Resources/resolve"
cp "$ROOT/resolve_audio/"{bridge.py,synth.py,reference.py,"Resolve Tools.py"} "$APP/Contents/Resources/resolve/"
RES="$APP/Contents/Resources"
mkdir -p "$RES/agent/spp-audio-studio"
cp "$ROOT/agent/spp" "$RES/bin/spp"
chmod 755 "$RES/bin/spp"
cp "$ROOT/agent/spp-audio-studio/SKILL.md" "$RES/agent/spp-audio-studio/"
cp "$ROOT/AGENTS.md" "$RES/"
cp "$ROOT/resolve_audio/spp-audio/SKILL.md" "$RES/agent/resolve.md"
cp "$ROOT/resolve_audio/spp-audio/scripts/spp.py" "$RES/resolve/spp.py"
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
python3 -B "$ROOT/scripts/prepare_runtime.py" verify "$APP"

DMG_ROOT="$BUILD/dmg-root"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/$APP_NAME.app"
ln -s /Applications "$DMG_ROOT/Applications"

DMG="$BUILD/SPP-Audio-Studio-$VERSION.dmg"
hdiutil create -volname "SPP Audio Studio" -srcfolder "$DMG_ROOT" -format UDZO "$DMG"

codesign --verify --deep --strict "$APP"
hdiutil verify "$DMG" >/dev/null
(cd "$BUILD" && shasum -a 256 "${DMG:t}" > "${DMG:t}.sha256")

echo "$APP"
echo "$DMG"
echo "$DMG.sha256"
