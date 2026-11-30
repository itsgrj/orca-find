#!/bin/zsh
# Puts every Paper design screen next to the same screen in the app, to catch drift between the two
# (a Paper copy someone forgot to update, or an app change the design never got).
#
#   tools/paper-check.sh            take the app's normal screenshots, then build the side-by-side pages
#   tools/paper-check.sh --no-shots reuse the last app screenshots
#
# The Paper side has to be exported first (by Claude, through the Paper connection; a script can't reach
# Paper): export every screen on pages "10 Screens · Light", "11 Screens · Dark" and "12 Screens · Smallest
# window" as PNG at 1x. Paper writes exports into ~/Downloads, so move each one straight away into
# build/paper-check/paper/<page name>/<screen name>.png (OrcaFind watches Downloads; don't leave them there).
#
# Like tools/ui-check.sh it never touches the real app, settings, index or captures: it runs the separate
# test copy (com.orcafind.uicheck) with a fake home folder and scratch captures, off screen.
# Which design screen goes with which app screenshot: tools/paper-check/pairs.json.
# Result: build/paper-check/index.html (design left, app right) and a list of anything missing.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
WORK="$ROOT/build/paper-check"
APP="$ROOT/build/ui-check/OrcaFindUICheck.app"
SHOTS=1
[[ "${1:-}" == "--no-shots" ]] && SHOTS=0

# The smallest-window pairs use the stress screenshots, and the test copy is assembled by ui-check.
if [[ ! -x "$APP/Contents/MacOS/OrcaFind" || ! -d "$ROOT/build/ui-check/latest" ]]; then
  echo "▸ No test copy yet: running tools/ui-check.sh first…"
  tools/ui-check.sh
fi

if (( SHOTS )); then
  echo "▸ Taking the app's normal screenshots off screen (a few minutes)…"
  python3 tools/ui-check/make_fake_home.py "$WORK/home" >/dev/null
  rm -rf "$WORK/captures" "$WORK/app"; mkdir -p "$WORK/captures" "$WORK/app"
  CFFIXED_USER_HOME="$WORK/home" ORCA_CAPTURES_DIR="$WORK/captures" SWIFT_DETERMINISTIC_HASHING=1 \
    "$APP/Contents/MacOS/OrcaFind" --snapshot "$WORK/app" --root "$WORK/home" --design --dark-all 2>&1 | grep -E "error" || true
  echo "▸ $(ls "$WORK/app" | wc -l | tr -d ' ') app screenshots in $WORK/app"
fi

[[ -d "$WORK/paper" ]] || { echo "No Paper exports in $WORK/paper yet (see the top of this file)."; exit 1; }
python3 tools/paper-check/compose.py tools/paper-check/pairs.json "$WORK/paper" "$WORK" "$WORK/app" "$ROOT/build/ui-check/latest"
echo "▸ Side by side: $WORK/index.html"
