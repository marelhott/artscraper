#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="ArtScraper"
BUNDLE_ID="cz.mulenmara.ArtScraper"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"

if [[ "$MODE" != "--build" ]]; then pkill -x "$APP_NAME" >/dev/null 2>&1 || true; fi
swift build --package-path "$ROOT_DIR"
BUILD_BINARY="$(swift build --package-path "$ROOT_DIR" --show-bin-path)/$APP_NAME"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$BUILD_BINARY" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/macos/Assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
# Samostatný lokální backend pro instalovanou aplikaci. Nepoužívá se cesta do
# pracovního repozitáře; ArtScraper.app lze spustit přímo z /Applications.
mkdir -p "$APP_BUNDLE/Contents/Resources/Backend" "$APP_BUNDLE/Contents/Resources/Python"
rsync -a --delete "$ROOT_DIR/gui_app.py" "$APP_BUNDLE/Contents/Resources/Backend/gui_app.py"
rsync -a --delete "$ROOT_DIR/pinterest_dl/" "$APP_BUNDLE/Contents/Resources/Backend/pinterest_dl/"
rsync -a --delete "$ROOT_DIR/templates/" "$APP_BUNDLE/Contents/Resources/Backend/templates/"
# Použijeme jen Python 3.13 site-packages. Interpreter zůstává stabilní
# Homebrew Python na tomto Macu; do signed bundle se tak nedostanou absolutní
# symlinky virtualenvu, které by porušily codesign.
rsync -a --delete "$ROOT_DIR/.venv/lib/python3.13/" "$APP_BUNDLE/Contents/Resources/Python/lib/python3.13/"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
/usr/libexec/PlistBuddy -c "Add :CFBundleExecutable string $APP_NAME" -c "Add :CFBundleIdentifier string $BUNDLE_ID" -c "Add :CFBundleName string $APP_NAME" -c "Add :CFBundleDisplayName string $APP_NAME" -c "Add :CFBundlePackageType string APPL" -c "Add :CFBundleIconFile string AppIcon.icns" -c "Add :LSMinimumSystemVersion string 15.0" -c "Add :NSPrincipalClass string NSApplication" -c "Add :NSHumanReadableCopyright string 'Unofficial Pinterest utility'" "$APP_BUNDLE/Contents/Info.plist"
codesign --force --deep --sign - "$APP_BUNDLE"

case "$MODE" in
  --build) ;;
  run) /usr/bin/open -n "$APP_BUNDLE" ;;
  --debug|debug) lldb -- "$APP_BUNDLE/Contents/MacOS/$APP_NAME" ;;
  --logs|logs) /usr/bin/open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate "process == '$APP_NAME'" ;;
  --telemetry|telemetry) /usr/bin/open -n "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate "subsystem == '$BUNDLE_ID'" ;;
  --verify|verify) /usr/bin/open -n "$APP_BUNDLE"; sleep 2; pgrep -x "$APP_NAME" >/dev/null ;;
  *) echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
