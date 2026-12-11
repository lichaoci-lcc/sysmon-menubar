#!/bin/bash
# Builds the "系统状态" menu bar app, then installs it to /Applications.
# No Xcode project, no signing certificate: swiftc + clang + ad-hoc codesign.
#
# Usage:
#   ./build.sh                build + install to /Applications + relaunch
#   ./build.sh --no-install   build only, keeps build/系统状态.app (Launchpad will list it twice)
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
APP_NAME="系统状态"
APP="$ROOT/build/$APP_NAME.app"
INSTALL_APP="/Applications/$APP_NAME.app"
MACOS_DIR="$APP/Contents/MacOS"
RES_DIR="$APP/Contents/Resources"

INSTALL=1
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    -h|--help) sed -n '1,9p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "==> cleaning"
rm -rf "$APP"
mkdir -p "$MACOS_DIR" "$RES_DIR"

echo "==> compiling status bar app"
swiftc -O -swift-version 5 \
  -module-cache-path "$ROOT/build/mcache" \
  -framework AppKit -framework SwiftUI -framework Combine \
  -o "$MACOS_DIR/SysMon" \
  "$ROOT/Sources/main.swift"

echo "==> compiling SMC temperature helper"
clang -O2 -o "$RES_DIR/smc-temp" "$ROOT/Sources/smc-helper.c" \
  -framework IOKit -framework CoreFoundation

echo "==> writing Info.plist"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>SysMon</string>
    <key>CFBundleIconFile</key><string>icon.icns</string>
    <key>CFBundleIdentifier</key><string>local.lichaoci.sysmon</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>系统状态</string>
    <key>CFBundleDisplayName</key><string>系统状态</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "==> copying app icon"
if [ -f "$ROOT/Resources/icon.icns" ]; then
  cp "$ROOT/Resources/icon.icns" "$RES_DIR/icon.icns"
else
  echo "warning: Resources/icon.icns missing, the app will show a blank icon"
fi

echo "==> ad-hoc signing"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "warning: codesign failed, the app still runs locally"

if [ "$INSTALL" = 1 ]; then
  echo "==> installing to /Applications"
  pkill -x SysMon >/dev/null 2>&1 || true
  sleep 0.3
  rm -rf "$INSTALL_APP"
  ditto "$APP" "$INSTALL_APP"

  echo "==> archiving build artifact"
  # Only one copy of an app may live on disk, otherwise Spotlight/Launchpad
  # list it twice. The build output is kept as a zip instead of a bundle.
  rm -f "$ROOT/build/$APP_NAME.app.zip"
  ditto -c -k --sequesterRsrc "$APP" "$ROOT/build/$APP_NAME.app.zip"
  rm -rf "$APP"
  touch "$ROOT/build/.metadata_never_index"

  # Drop the LaunchServices record left behind by the bundle we just deleted.
  LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  if [ -x "$LSREG" ]; then
    "$LSREG" -u "$APP" >/dev/null 2>&1 || true
  fi

  echo "==> relaunching"
  open "$INSTALL_APP"
  echo "==> done"
  echo "$INSTALL_APP"
else
  echo "==> keeping local build artifact (--no-install)"
  echo "warning: $APP is an app bundle outside /Applications; Launchpad may list it twice."
  echo "$APP"
fi
