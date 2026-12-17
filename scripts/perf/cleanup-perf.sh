#!/bin/zsh
# cleanup-perf.sh <name> [app-path]
#
# Unregisters an isolated perf Type.app from LaunchServices, deletes its
# com.ajm.type.perf.<name> UserDefaults domain and caches, and removes its
# temporary build and DerivedData directories under /tmp.

set -euo pipefail

HERE="${0:A:h}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: cleanup-perf.sh <name> [app-path]" >&2
  exit 2
fi

NAME="$(python3 "$HERE/safety.py" name "$1")"
BID="$(python3 "$HERE/safety.py" bundle-id "com.ajm.type.perf.$NAME")"

APP="${2:-/tmp/type-perf-dd/$NAME/Build/Products/Release/Type.app}"
APP="$(python3 "$HERE/safety.py" app-path "$APP")"

if [[ -d "$APP" ]]; then
  echo "Unregistering $APP from LaunchServices..." >&2
  "$LSREGISTER" -u "$APP" || true
fi

echo "Deleting UserDefaults domain $BID..." >&2
defaults delete "$BID" >/dev/null 2>&1 || true

# Only ever touch caches/tmp belonging to this verified com.ajm.type.perf.<name>.
rm -rf "$HOME/Library/Caches/$BID"
rm -rf "/tmp/type-perf-build/$NAME" "/tmp/type-perf-dd/$NAME" "/tmp/type-perf-dd/$NAME.log"

echo "Cleaned up $BID"
