#!/bin/bash
# Builds "822.YT.app" (universal: Apple Silicon + Intel) with yt-dlp, deno, ffmpeg and ffprobe inside.
# Expects in build/: yt-dlp, deno-arm64, deno-x86_64, ffmpeg-arm64, ffmpeg-x86_64, ffprobe-arm64, ffprobe-x86_64
# (the workflow downloads them).
set -euo pipefail

APP_NAME="822.YT"
BUNDLE_ID="com.passalacqua822.yt"
VERSION="${VERSION:-1.0}"
MIN_MACOS="13.0"

cd "$(dirname "$0")"
rm -rf "build/$APP_NAME.app"
mkdir -p build

for ARCH in arm64 x86_64; do
  swiftc -parse-as-library -O \
    -target "$ARCH-apple-macos$MIN_MACOS" \
    Sources/*.swift -o "build/app-$ARCH"
done

APP="build/$APP_NAME.app"
R="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$R"
lipo -create build/app-arm64 build/app-x86_64 -output "$APP/Contents/MacOS/$APP_NAME"
for T in ffmpeg ffprobe deno; do
  lipo -create "build/$T-arm64" "build/$T-x86_64" -output "$R/$T"
done
cp build/yt-dlp "$R/yt-dlp"
chmod +x "$APP/Contents/MacOS/$APP_NAME" "$R/ffmpeg" "$R/ffprobe" "$R/deno" "$R/yt-dlp"
[ -f Resources/crow.png ] && cp Resources/crow.png "$R/crow.png"

YTDLP_VERSION="$("$R/yt-dlp" --version | tr -d '[:space:]')"

ICON_LINE=""
if [ -f Resources/AppIcon.png ]; then
  ICONSET=build/AppIcon.iconset
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for S in 16 32 128 256 512; do
    sips -z $S $S Resources/AppIcon.png --out "$ICONSET/icon_${S}x${S}.png" >/dev/null
    D=$((S * 2))
    sips -z $D $D Resources/AppIcon.png --out "$ICONSET/icon_${S}x${S}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$R/AppIcon.icns"
  ICON_LINE="<key>CFBundleIconFile</key><string>AppIcon</string>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>YTDLPVersion</key><string>$YTDLP_VERSION</string>
  $ICON_LINE
</dict>
</plist>
PLIST

# Ad-hoc signature (required for Apple Silicon; not an Apple notarization).
for T in ffmpeg ffprobe deno; do codesign --force -s - "$R/$T"; done
codesign --force -s - "$APP"

(cd build && ditto -c -k --keepParent "$APP_NAME.app" "$APP_NAME.zip")
echo "OK -> build/$APP_NAME.zip (yt-dlp $YTDLP_VERSION)"
