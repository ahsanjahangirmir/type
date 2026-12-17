#!/bin/zsh
# run-live.sh <library-dir> <script.json> <out.json> [options]
#
# Runs an isolated perf Type.app on a fresh writable copy of <library-dir> under
# the exclusive lock, ALWAYS passing -libraryPath <run_lib> on the command line
# and enforcing LIVE_ALPHA <= 0.05 and bundle ID com.ajm.type.perf.*.
#
# Options (or corresponding environment variables):
#   --app PATH          (LIVE_APP)    Built perf Type.app (required)
#   --prefs PATH        (LIVE_PREFS)  Optional scratch prefs.plist to clone
#   --alpha FLOAT       (LIVE_ALPHA)  Window opacity, default 0.02, max 0.05
#   --runs N            (LIVE_RUNS)   Launches on same copy (default 1)
#   --limit SEC         (LIVE_LIMIT)  Hang guard timeout in seconds (default 420)
#   --small NAME                      Small notebook name override
#   --large NAME                      Large notebook name override
#   --extra NAME                      Extra notebook name override
#   --page-small REL                  Small page relative path override
#   --page-large REL                  Large page relative path override
#   --page-200kb REL                  200 KB page relative path override
#   --200kb-from NAME                 Synthesize 200 KB page from pages in NAME (inside run copy)
#   --no-lock           (LIVE_NOLOCK) Skip lock (smoke tests only)

set -euo pipefail

HERE="${0:A:h}"

if [[ $# -lt 3 ]]; then
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
fi

LIB_ARG="$1"
SCRIPT_ARG="$2"
OUT_ARG="$3"
shift 3

APP="${LIVE_APP:-}"
PREFS="${LIVE_PREFS:-}"
ALPHA="${LIVE_ALPHA:-0.02}"
RUNS="${LIVE_RUNS:-1}"
LIMIT="${LIVE_LIMIT:-420}"
NOLOCK="${LIVE_NOLOCK:-}"
SMALL_NB=""
LARGE_NB=""
EXTRA_NB=""
PAGE_SMALL=""
PAGE_LARGE=""
PAGE_200KB=""
FROM_200KB=""

RAW_ARGS=("$LIB_ARG" "$SCRIPT_ARG" "$OUT_ARG" "$@")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:?missing --app}"; shift 2 ;;
    --prefs) PREFS="${2:?missing --prefs}"; shift 2 ;;
    --alpha) ALPHA="${2:?missing --alpha}"; shift 2 ;;
    --runs) RUNS="${2:?missing --runs}"; shift 2 ;;
    --limit) LIMIT="${2:?missing --limit}"; shift 2 ;;
    --small) SMALL_NB="${2:?missing --small}"; shift 2 ;;
    --large) LARGE_NB="${2:?missing --large}"; shift 2 ;;
    --extra) EXTRA_NB="${2:?missing --extra}"; shift 2 ;;
    --page-small) PAGE_SMALL="${2:?missing --page-small}"; shift 2 ;;
    --page-large) PAGE_LARGE="${2:?missing --page-large}"; shift 2 ;;
    --page-200kb) PAGE_200KB="${2:?missing --page-200kb}"; shift 2 ;;
    --200kb-from) FROM_200KB="${2:?missing --200kb-from}"; shift 2 ;;
    --no-lock) NOLOCK=1; shift ;;
    *)
      echo "unknown option: $1" >&2
      exit 2
      ;;
  esac
done

# Fail-closed safety checks before taking the lock or touching any files.
ALPHA="$(python3 "$HERE/safety.py" alpha "$ALPHA")"
LIB="$(python3 "$HERE/safety.py" scratch-path "$LIB_ARG" --label "library")"
OUT="$(python3 "$HERE/safety.py" scratch-path "$OUT_ARG" --label "output json")"
SCRIPT="${SCRIPT_ARG:A}"

if [[ ! -d "$LIB" ]]; then
  echo "error: library directory not found: $LIB" >&2
  exit 1
fi
if [[ ! -f "$SCRIPT" ]]; then
  echo "error: script not found: $SCRIPT" >&2
  exit 1
fi
if [[ -z "$APP" ]]; then
  echo "error: --app or LIVE_APP is required" >&2
  exit 2
fi
APP="$(python3 "$HERE/safety.py" app-path "$APP")"
if [[ ! -f "$APP/Contents/Info.plist" ]]; then
  echo "error: perf app Info.plist not found: $APP/Contents/Info.plist" >&2
  exit 1
fi

BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
BID="$(python3 "$HERE/safety.py" bundle-id "$BID")"
if /usr/libexec/PlistBuddy -c 'Print :CFBundleDocumentTypes' "$APP/Contents/Info.plist" >/dev/null 2>&1; then
  echo "SAFETY REFUSAL: $APP still declares CFBundleDocumentTypes" >&2
  exit 2
fi

if [[ -n "$PREFS" ]]; then
  PREFS="$(python3 "$HERE/safety.py" scratch-path "$PREFS" --label "prefs plist")"
fi

if [[ -z "${LIVE_INNER:-}" ]]; then
  if [[ -n "$NOLOCK" ]]; then
    LIVE_INNER=1 exec "$0" "${RAW_ARGS[@]}"
  fi
  LIVE_INNER=1 exec python3 "$HERE/lock.py" "${LIVE_LOCK:-exclusive}" --timeout 7200 -- "$0" "${RAW_ARGS[@]}"
fi

RUN="/tmp/type-perf-run/${BID##*.}.$$"
RUN="$(python3 "$HERE/safety.py" scratch-path "$RUN" --require-tmp --label "run dir")"

cleanup_run() {
  setopt localoptions nonomatch
  rm -rf "$RUN" "$OUT.trash" "${OUT:r}".run*.json.trash 2>/dev/null || true
}
trap cleanup_run EXIT

rm -rf "$RUN"
mkdir -p "$RUN" "${OUT:h}"
cp -Rc "$LIB" "$RUN/lib"
chmod -R u+w "$RUN/lib"

# Render parameterized benchmark script into the run directory.
RENDER_ARGS=("$HERE/render-script.py" "$SCRIPT" "$RUN/lib" "$RUN/script.json" "--print-200kb")
[[ -n "$SMALL_NB" ]] && RENDER_ARGS+=(--small "$SMALL_NB")
[[ -n "$LARGE_NB" ]] && RENDER_ARGS+=(--large "$LARGE_NB")
[[ -n "$EXTRA_NB" ]] && RENDER_ARGS+=(--extra "$EXTRA_NB")
[[ -n "$PAGE_SMALL" ]] && RENDER_ARGS+=(--page-small "$PAGE_SMALL")
[[ -n "$PAGE_LARGE" ]] && RENDER_ARGS+=(--page-large "$PAGE_LARGE")
[[ -n "$PAGE_200KB" ]] && RENDER_ARGS+=(--page-200kb "$PAGE_200KB")
RESOLVED_200KB="$(python3 "${RENDER_ARGS[@]}")"

# Ensure the 200 KB page exists inside the scratch run copy (never touching source LIB).
if [[ ! -f "$RUN/lib/$RESOLVED_200KB" ]]; then
  python3 - "$HERE" "$RUN/lib" "$RESOLVED_200KB" "$FROM_200KB" <<'PY'
import os, sys
here, root, rel_target, from_nb = sys.argv[1:5]
sys.path.insert(0, here)
import mklib

target = os.path.join(root, rel_target)
os.makedirs(os.path.dirname(target), exist_ok=True)
if from_nb and os.path.isdir(os.path.join(root, from_nb)):
    src = os.path.join(root, from_nb)
    parts, total = [], 0
    for fname in sorted(os.listdir(src)):
        if fname.endswith(".md") and total < 200_000:
            with open(os.path.join(src, fname), encoding="utf-8") as fh:
                lines = [l for l in fh.read().split("\n") if "![" not in l]
            chunk = "\n".join(lines)
            parts.append(chunk)
            total += len(chunk)
    if total >= 50_000:
        with open(target, "w", encoding="utf-8") as fh:
            fh.write("# Perf 200 KB\n\n" + "\n\n".join(parts)[:200_000])
        raise SystemExit(0)
mklib.write_200kb_page(target)
PY
fi

# Configure isolated preference domain (verified com.ajm.type.perf.* above).
defaults delete "$BID" >/dev/null 2>&1 || true
if [[ -n "$PREFS" ]]; then
  python3 "$HERE/mkprefs.py" "$BID" "$RUN/lib" --prefs "$PREFS" >/dev/null
  python3 "$HERE/windowprefs.py" "$BID" --prefs "$PREFS"
else
  python3 "$HERE/mkprefs.py" "$BID" "$RUN/lib" >/dev/null
  python3 "$HERE/windowprefs.py" "$BID"
fi

if [[ "${LIVE_FONTS:-}" == "cold" ]]; then
  rm -rf "$HOME/Library/Caches/$BID"
fi

for run in $(seq "$RUNS"); do
  o="$OUT"
  [[ "$RUNS" -gt 1 ]] && o="${OUT:r}.run$run.json"
  rm -f "$o" "${o:r}.err"

  load="$(date +%T) yes=$(pgrep -x yes | wc -l | tr -d ' ') load=$(sysctl -n vm.loadavg | tr -d '{}')"
  echo "$load" > "${o:r}.load"
  echo "before: $load"

  # ALWAYS pass -libraryPath "$RUN/lib" explicitly on the command line.
  open -g -n -W --stderr "${o:r}.err" "$APP" --args \
    -ApplePersistenceIgnoreState YES \
    -libraryPath "$RUN/lib" \
    -TypePerfScript "$RUN/script.json" \
    -TypePerfOut "$o" \
    -TypePerfAlpha "$ALPHA" \
    -TypePerfKey "${LIVE_KEY:-YES}" &
  waiter=$!

  # Hang guard: kill ONLY this exact perf binary, never /Applications/Type.app.
  (
    sleep "$LIMIT"
    echo "stopped after ${LIMIT} s" >&2
    pkill -f "^$APP/Contents/MacOS/Type" 2>/dev/null || true
  ) &
  guard=$!

  if [[ -n "${LIVE_PROFILE:-}" || -n "${LIVE_SAMPLE:-}" ]]; then
    pid=""
    while [[ -z "$pid" ]]; do
      sleep 0.1
      pid="$(pgrep -f "^$APP/Contents/MacOS/Type" | head -1 || true)"
    done
    while [[ ! -f "$o" ]]; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    if [[ -n "${LIVE_PROFILE:-}" ]]; then
      rm -rf "$LIVE_PROFILE"
      xcrun xctrace record --template 'Time Profiler' --attach "$pid" --output "$LIVE_PROFILE" --time-limit "${LIVE_PROFILE_SECONDS:-60}s" >/dev/null 2>&1 || true
    else
      sample "$pid" "${LIVE_SAMPLE_SECONDS:-20}" 1 -mayDie -file "$LIVE_SAMPLE" >/dev/null 2>&1 || true
    fi
  fi

  wait "$waiter" || true
  pkill -P "$guard" 2>/dev/null || true
  kill "$guard" 2>/dev/null || true

  load="$(date +%T) yes=$(pgrep -x yes | wc -l | tr -d ' ') load=$(sysctl -n vm.loadavg | tr -d '{}')"
  echo "$load" >> "${o:r}.load"
  echo "after: $load"

  if [[ -f "$o" ]]; then
    python3 "$HERE/table.py" "$o"
  else
    echo "error: perf driver produced no output at $o (stderr: ${o:r}.err)" >&2
    [[ -f "${o:r}.err" ]] && tail -n 20 "${o:r}.err" >&2
    exit 1
  fi
done
