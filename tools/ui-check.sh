#!/bin/zsh
# Stress-tests the app's screens with worst-case content and compares them with the last approved pictures.
#
#   tools/ui-check.sh                 build, take every stress screenshot, compare with the approved set
#   tools/ui-check.sh --only st-capture,st-home   just the screens whose names start with these
#   tools/ui-check.sh --no-build      reuse the last compiled app
#   tools/ui-check.sh --approve       accept the latest screenshots as the new approved set
#
# It never touches the real app, its settings, index or captures: it runs a separate copy
# (bundle id com.orcafind.uicheck) with a fake home folder and a scratch captures folder, off screen.
# Everything lives in build/ui-check/ (not committed): latest/, approved/, sheets/ (overview pages), report/report.html.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
WORK="$ROOT/build/ui-check"
APP="$WORK/OrcaFindUICheck.app"

if [[ "${1:-}" == "--approve" ]]; then
  [[ -d "$WORK/latest" ]] || { echo "No screenshots yet: run tools/ui-check.sh first."; exit 1; }
  rm -rf "$WORK/approved"; cp -R "$WORK/latest" "$WORK/approved"
  echo "Approved $(ls "$WORK/approved" | wc -l | tr -d ' ') screenshots."; exit 0
fi

BUILD=1; ONLY=()
while (( $# )); do
  case "$1" in
    --no-build) BUILD=0 ;;
    --only) ONLY=(--only "$2"); shift ;;
    *) echo "Unknown option $1"; exit 1 ;;
  esac
  shift
done

if (( BUILD )); then
  echo "▸ Compiling…"
  # Same flags as build.sh, so both share one compile.
  swift build -c release -Xswiftc -emit-const-values \
    -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file -Xswiftc -Xfrontend -Xswiftc "$ROOT/tools/appintents-protocols.json" \
    2>&1 | grep -E "error:|Build complete" || true
fi
BIN="$ROOT/.build/release/OrcaFind"
[[ -x "$BIN" ]] || { echo "Build failed"; exit 1; }

echo "▸ Assembling the test copy of the app…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/OrcaFind"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.orcafind.uicheck "$APP/Contents/Info.plist"
plutil -replace CFBundleName -string "OrcaFind UI check" "$APP/Contents/Info.plist"
cp -R Resources/Fonts Resources/Backgrounds "$APP/Contents/Resources/"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$APP/Contents/Resources/" 2>/dev/null || true
cp Resources/WhatsNew.json "$APP/Contents/Resources/" 2>/dev/null || true
cp -R .build/release/Sparkle.framework .build/release/llama.framework "$APP/Contents/Frameworks/"
codesign --force --deep -s - "$APP" >/dev/null 2>&1

echo "▸ Making a fake home full of nasty files…"
python3 tools/ui-check/make_fake_home.py "$WORK/home" >/dev/null
rm -rf "$WORK/captures"; mkdir -p "$WORK/captures"
# A full run starts clean; a partial one (--only) replaces just its own screens.
if (( ${#ONLY[@]} )); then mkdir -p "$WORK/latest"; else rm -rf "$WORK/latest"; mkdir -p "$WORK/latest"; fi

echo "▸ Taking screenshots off screen (a few minutes)…"
# CFFIXED_USER_HOME: settings and caches go into the fake home, never the real one.
# SWIFT_DETERMINISTIC_HASHING: things that tie (same date, same size) come out in the same order every run.
CFFIXED_USER_HOME="$WORK/home" ORCA_CAPTURES_DIR="$WORK/captures" SWIFT_DETERMINISTIC_HASHING=1 \
  "$APP/Contents/MacOS/OrcaFind" --snapshot "$WORK/latest" --root "$WORK/home" --stress "${ONLY[@]}" 2>&1 \
  | grep -E "written|error|Set ORCA" || true
COUNT=$(ls "$WORK/latest" | wc -l | tr -d ' ')
echo "▸ $COUNT screenshots in $WORK/latest"
python3 tools/ui-check/contact_sheet.py "$WORK/latest" "$WORK/sheets" 6 >/dev/null 2>&1 || true
echo "▸ Overview pages (6 screens each) in $WORK/sheets"

if [[ -d "$WORK/approved" ]]; then
  rm -rf "$WORK/report"
  # With --only, compare just those screens.
  python3 tools/ui-check/compare.py "$WORK/approved" "$WORK/latest" "$WORK/report"
else
  echo "No approved set yet. Look through the screenshots, then run: tools/ui-check.sh --approve"
fi
