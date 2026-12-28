#!/bin/bash
# Checks the animations frame by frame (Sources/Breeze/MotionCheck.swift): a separate build with its own bundle id, so
# the settings and the request of the installed Breeze stay untouched, and nothing is written to the SMC.
#   ./scripts/motion_check.sh <folder> [--only panel,editor] [--load closed/panel/panel,sensors]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$1"; shift
cd "$ROOT"
SCRATCH="$ROOT/.build/motion"
swift build -c release --scratch-path "$SCRATCH" --product Breeze -Xswiftc -DMOTION_CHECK 2>&1 | grep -E "error|Compiling|Build complete" | tail -5
BIN="$(swift build -c release --scratch-path "$SCRATCH" --product Breeze --show-bin-path)/Breeze"
APP="$SCRATCH/BreezeMotion.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/ru.lproj"
# Both languages, as in the real app: it speaks the one of the Mac, or `-AppleLanguages "(ru)"`.
python3 scripts/l10n/make_strings.py >/dev/null
cp Resources/en.lproj/Localizable.strings "$APP/Contents/Resources/en.lproj/"
echo 'CFBundleName = "Breeze";' > "$APP/Contents/Resources/ru.lproj/InfoPlist.strings"
vtool -set-build-version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace -output "$APP/Contents/MacOS/Breeze" "$BIN" 2>/dev/null
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
<key>CFBundleExecutable</key><string>Breeze</string>
<key>CFBundleIdentifier</key><string>com.breeze.app.motion</string>
<key>CFBundleName</key><string>Breeze</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP" 2>/dev/null
[ "${BUILD_ONLY:-}" = 1 ] || "$APP/Contents/MacOS/Breeze" --motion-check "$OUT" "$@"
