#!/usr/bin/env bash
#
# build.sh - Build portkey-mac-tray as a macOS .app bundle ready for install.
#
# Usage:
#   ./script/build.sh              # debug build
#   ./script/build.sh --release    # release build (optimised)
#   ./script/build.sh --sign       # release + ad-hoc sign for local use
#   ./script/build.sh --dmg        # release + build a .dmg installer
#
# Options:
#   --arch arm64|x86_64            # build for a specific architecture
#                                  # (defaults to the host architecture;
#                                  #  cross-compiles when they differ)
#
set -euo pipefail

# ---- config ---------------------------------------------------------------
APP_NAME="PortkeyMacTray"
BINARY_NAME="portkey-mac-tray"
BUNDLE_ID="com.frank-lan.portkey-mac-tray"
BUNDLE_VERSION="0.3.0"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

RELEASE_FLAG=""
BUILD_DIR_NAME="debug"
CARGO_FLAGS=""
DO_RELEASE=false
DO_DMG=false
DO_SIGN=false
ARCH="$(uname -m)"   # host arch: arm64 or x86_64
NEXT_IS_ARCH=false

# ---- parse args -----------------------------------------------------------
if [ $# -eq 0 ]; then
  # default: release + sign + dmg
  DO_RELEASE=true
  DO_SIGN=true
  DO_DMG=true
else
  for arg in "$@"; do
    case "$arg" in
      --release) DO_RELEASE=true ;;
      --dmg)     DO_DMG=true ; DO_RELEASE=true ;;
      --sign)    DO_SIGN=true ; DO_RELEASE=true ;;
      --debug)   ;;  # explicit debug build, no extra flags
      --arch)    NEXT_IS_ARCH=true ;;
      --arch=*)  ARCH="${arg#--arch=}" ;;      *)
        if [ "${NEXT_IS_ARCH:-}" = true ]; then
          ARCH="$arg"
          NEXT_IS_ARCH=false
        else
          echo "Unknown option: $arg"
          echo "Usage: $0 [--release] [--sign] [--dmg] [--debug] [--arch arm64|x86_64]"
          exit 1
        fi
        ;;
    esac
  done
fi

case "$ARCH" in
  arm64|aarch64)      ARCH="arm64";       CARGO_TARGET="aarch64-apple-darwin" ;;
  x86_64|amd64)       ARCH="x86_64";      CARGO_TARGET="x86_64-apple-darwin" ;;
  aarch64-apple-darwin) ARCH="arm64";     CARGO_TARGET="aarch64-apple-darwin" ;;
  x86_64-apple-darwin)  ARCH="x86_64";    CARGO_TARGET="x86_64-apple-darwin" ;;
  *)
    echo "Unsupported arch: $ARCH (expected arm64 or x86_64)"
    exit 1
    ;;
esac

if [ "$DO_RELEASE" = true ]; then
  RELEASE_FLAG="--release"
  BUILD_DIR_NAME="release"
fi

# ---- step 1: cargo build --------------------------------------------------
echo "==> Building $BINARY_NAME for $CARGO_TARGET (${BUILD_DIR_NAME}) …"
cd "$PROJECT_DIR"
cargo build $RELEASE_FLAG --target "$CARGO_TARGET"

BINARY_PATH="$PROJECT_DIR/target/$CARGO_TARGET/$BUILD_DIR_NAME/$BINARY_NAME"

if [ ! -x "$BINARY_PATH" ]; then
  echo "ERROR: Binary not found"
  exit 1
fi

# ---- step 2: create .app bundle ------------------------------------------
APP_BUNDLE="$PROJECT_DIR/target/$CARGO_TARGET/$BUILD_DIR_NAME/$APP_NAME.app"
echo "==> Creating app bundle at $APP_BUNDLE …"
rm -rf "$APP_BUNDLE"

mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# Copy binary
cp "$BINARY_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# ---- step 3: Info.plist --------------------------------------------------
cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleVersion</key>
    <string>$BUNDLE_VERSION</string>
    <key>CFBundleShortVersionString</key>
    <string>$BUNDLE_VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>11.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

echo "  Info.plist written (LSUIElement = true → no dock icon)"

# ---- step 4: ad-hoc code sign (optional) ----------------------------------
if [ "$DO_SIGN" = true ]; then
  echo "==> Ad-hoc signing $APP_NAME.app …"
  codesign --force --deep --sign - "$APP_BUNDLE"
  echo "  Signed (ad-hoc)."
fi

echo ""
echo "==> Bundle ready: $APP_BUNDLE"
echo "  Run with: open '$APP_BUNDLE'"
echo "  Or drag to /Applications:  cp -R '$APP_BUNDLE' /Applications/"

# ---- step 5: .dmg installer (optional) ------------------------------------
if [ "$DO_DMG" = true ]; then
  # Name DMGs per-arch so arm64 and x86_64 builds are distinguishable
  ARCH_TAG="$ARCH"
  DMG_PATH="$PROJECT_DIR/target/$CARGO_TARGET/$BUILD_DIR_NAME/$APP_NAME-$BUNDLE_VERSION-$ARCH_TAG.dmg"
  DMG_STAGING="$PROJECT_DIR/target/$CARGO_TARGET/$BUILD_DIR_NAME/dmg-staging"

  echo "==> Creating .dmg at $DMG_PATH …"
  rm -rf "$DMG_STAGING"
  mkdir -p "$DMG_STAGING"
  cp -R "$APP_BUNDLE" "$DMG_STAGING/"
  ln -s /Applications "$DMG_STAGING/Applications"

  # Determine the volume icon (AppKit icon) if available
  if [ -f "$PROJECT_DIR/assets/icon.icns" ]; then
    cp "$PROJECT_DIR/assets/icon.icns" "$DMG_STAGING/.VolumeIcon.icns"
  fi

  cat > "$DMG_STAGING/Install.command" <<'EOF'
#!/usr/bin/env osascript
tell application "Finder"
  try
    duplicate file "PortkeyMacTray.app" of disk "PortkeyMacTray" to folder "Applications" of startup disk with replacing
    eject disk "PortkeyMacTray"
  on error errMsg
    display dialog "Installation failed: " & errMsg buttons {"OK"} default button "OK"
  end try
end tell
EOF
  chmod +x "$DMG_STAGING/Install.command"
  
  hdiutil create -volname "$APP_NAME" \
    -srcfolder "$DMG_STAGING" \
    -ov -format UDZO \
    "$DMG_PATH"

  rm -rf "$DMG_STAGING"

  if [ "$DO_SIGN" = true ]; then
    echo "==> Signing .dmg …"
    codesign --force --sign - "$DMG_PATH"
  fi

  echo ""
  echo "==> DMG (size: $(du -sh "$DMG_PATH" | cut -f1)) ready: $DMG_PATH"
fi

echo ""
echo "==> Done."