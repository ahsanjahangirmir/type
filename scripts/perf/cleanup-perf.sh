#!/bin/zsh
# cleanup-perf.sh <name> [app-path]
#
# Unregisters an isolated perf Type.app from LaunchServices, deletes its
# com.ajm.type.perf.<name> UserDefaults domain, leftover plist file, and caches,
# and removes its temporary build and DerivedData directories under /tmp.

set -euo pipefail
setopt nullglob

HERE="${0:A:h}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: cleanup-perf.sh <name> [app-path]" >&2
  exit 2
fi

NAME="$(python3 "$HERE/safety.py" name -- "$1")"
BID="$(python3 "$HERE/safety.py" bundle-id -- "com.ajm.type.perf.$NAME")"

APP="${2:-/tmp/type-perf-dd/$NAME/Build/Products/Release/Type.app}"
APP="$(python3 "$HERE/safety.py" app-path -- "$APP")"

if [[ -d "$APP" ]]; then
  APP_BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
  if [[ "$APP_BID" != "$BID" ]]; then
    echo "SAFETY REFUSAL: $APP has bundle ID '$APP_BID', expected '$BID'" >&2
    exit 2
  fi
  echo "Unregistering $APP from LaunchServices..." >&2
  "$LSREGISTER" -u "$APP" || true
fi

echo "Deleting UserDefaults domain $BID..." >&2
defaults delete "$BID" >/dev/null 2>&1 || true

# Remove empty leftover plist files left behind by `defaults delete`.
rm -f "$HOME/Library/Preferences/$BID.plist"
byhost=("$HOME/Library/Preferences/ByHost/$BID."*.plist)
if (( ${#byhost[@]} > 0 )); then
  rm -f "${byhost[@]}"
fi

# Names hold no dots, so "<name>.XXXXXX" (mktemp) can only be a staging directory of this name.
# Only ever touch caches/tmp belonging to this verified com.ajm.type.perf.<name>.
if [[ ! -L "$HOME/Library/Caches/$BID" ]]; then
  rm -rf "$HOME/Library/Caches/$BID"
fi

for target in "/tmp/type-perf-build/$NAME" "/tmp/type-perf-build/$NAME".[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9] "/tmp/type-perf-dd/$NAME"; do
  if [[ -e "$target" || -L "$target" ]]; then
    target="$(python3 "$HERE/safety.py" removable-scratch-dir --label "perf build dir" -- "$target")"
    rm -rf "$target"
  fi
done
if [[ -f "/tmp/type-perf-dd/$NAME.log" && ! -L "/tmp/type-perf-dd/$NAME.log" && -O "/tmp/type-perf-dd/$NAME.log" ]]; then
  rm -f "/tmp/type-perf-dd/$NAME.log"
fi

echo "Cleaned up $BID"
