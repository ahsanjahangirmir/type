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
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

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
ALPHA="$(python3 "$HERE/safety.py" alpha -- "$ALPHA")"
LIB="$(python3 "$HERE/safety.py" scratch-path --label "library" -- "$LIB_ARG")"
SCRIPT="${SCRIPT_ARG:A}"
OUT="$(python3 "$HERE/safety.py" output-json --library "$LIB" --input "$SCRIPT" --input "$PREFS" -- "$OUT_ARG")"
for pair in "runs=$RUNS" "limit=$LIMIT" "profile seconds=${LIVE_PROFILE_SECONDS:-60}" "sample seconds=${LIVE_SAMPLE_SECONDS:-20}"; do
  if [[ ! "${pair#*=}" =~ '^[1-9][0-9]{0,4}$' ]]; then
    echo "error: ${pair%%=*} must be a whole number from 1 to 99999" >&2
    exit 2
  fi
done

if [[ ! -d "$LIB" ]]; then
  echo "error: library directory not found: $LIB" >&2
  exit 1
fi
python3 "$HERE/safety.py" library-tree -- "$LIB" >/dev/null
if [[ ! -f "$SCRIPT" ]]; then
  echo "error: script not found: $SCRIPT" >&2
  exit 1
fi
if [[ -z "$APP" ]]; then
  echo "error: --app or LIVE_APP is required" >&2
  exit 2
fi
APP="$(python3 "$HERE/safety.py" app-path --verify-executable -- "$APP")"
BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
BID="$(python3 "$HERE/safety.py" bundle-id -- "$BID")"
APP_BIN="$APP/Contents/MacOS/Type"

if [[ -n "$PREFS" ]]; then
  PREFS="$(python3 "$HERE/safety.py" scratch-path --label "prefs plist" -- "$PREFS")"
fi

[[ -n "$SMALL_NB" ]] && SMALL_NB="$(python3 "$HERE/safety.py" notebook-name --label "small notebook" -- "$SMALL_NB")"
[[ -n "$LARGE_NB" ]] && LARGE_NB="$(python3 "$HERE/safety.py" notebook-name --label "large notebook" -- "$LARGE_NB")"
[[ -n "$EXTRA_NB" ]] && EXTRA_NB="$(python3 "$HERE/safety.py" notebook-name --label "extra notebook" -- "$EXTRA_NB")"
[[ -n "$FROM_200KB" ]] && FROM_200KB="$(python3 "$HERE/safety.py" notebook-name --label "200kb-from notebook" -- "$FROM_200KB")"
[[ -n "$PAGE_SMALL" ]] && PAGE_SMALL="$(python3 "$HERE/safety.py" relative-page --root "$LIB" --label "page-small" -- "$PAGE_SMALL")"
[[ -n "$PAGE_LARGE" ]] && PAGE_LARGE="$(python3 "$HERE/safety.py" relative-page --root "$LIB" --label "page-large" -- "$PAGE_LARGE")"
[[ -n "$PAGE_200KB" ]] && PAGE_200KB="$(python3 "$HERE/safety.py" relative-page --root "$LIB" --label "page-200kb" -- "$PAGE_200KB")"

if [[ -n "${LIVE_PROFILE:-}" ]]; then
  LIVE_PROFILE="$(python3 "$HERE/safety.py" removable-scratch-dir --label "LIVE_PROFILE" -- "$LIVE_PROFILE")"
fi
if [[ -n "${LIVE_SAMPLE:-}" ]]; then
  LIVE_SAMPLE="$(python3 "$HERE/safety.py" scratch-path --require-tmp --label "LIVE_SAMPLE" -- "$LIVE_SAMPLE")"
fi

if [[ -z "${LIVE_INNER:-}" ]]; then
  if [[ -n "$NOLOCK" ]]; then
    LIVE_INNER=1 exec "$0" "${RAW_ARGS[@]}"
  fi
  LIVE_INNER=1 exec python3 "$HERE/lock.py" "${LIVE_LOCK:-exclusive}" --timeout 7200 -- "$0" "${RAW_ARGS[@]}"
fi

mkdir -p /tmp/type-perf-run "${OUT:h}"
RUN="$(mktemp -d "/tmp/type-perf-run/${BID##*.}.XXXXXX")"
RUN="$(python3 "$HERE/safety.py" scratch-path "$RUN" --require-tmp --label "run dir")"

APP_PID=""
GUARD_PID=""
PROFILER_PID=""
CLEANED_UP=0
typeset -a CREATED_TRASH_DIRS
CREATED_TRASH_DIRS=()

# Stops one tracked child: TERM, up to 2 s to leave, then KILL.
stop_child() {
  local pid="$1"
  kill -TERM "$pid" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.2
  done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

cleanup_run() {
  # A second Ctrl-C must not cut the cleanup short.
  trap '' INT TERM HUP
  if [[ "$CLEANED_UP" -ne 0 ]]; then
    return
  fi
  CLEANED_UP=1
  setopt localoptions nullglob

  if [[ -n "${GUARD_PID:-}" ]]; then
    kill -TERM "$GUARD_PID" 2>/dev/null || true
    wait "$GUARD_PID" 2>/dev/null || true
    GUARD_PID=""
  fi

  if [[ -n "${APP_PID:-}" ]]; then
    stop_child "$APP_PID"
    APP_PID=""
  fi
  if [[ -n "${PROFILER_PID:-}" ]]; then
    stop_child "$PROFILER_PID"
    PROFILER_PID=""
  fi

  for tdir in "${CREATED_TRASH_DIRS[@]}"; do
    if [[ -n "$tdir" && -d "$tdir" && ! -L "$tdir" ]]; then
      rm -rf "$tdir" 2>/dev/null || true
    fi
  done

  if [[ -n "${RUN:-}" && -d "$RUN" && ! -L "$RUN" ]]; then
    rm -rf "$RUN" 2>/dev/null || true
  fi

  # Clean isolated perf preferences domain + empty leftover plist + LaunchServices entry.
  if [[ "${BID:-}" == com.ajm.type.perf.* ]]; then
    defaults delete "$BID" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/Preferences/$BID.plist" 2>/dev/null || true
    local byhost=("$HOME/Library/Preferences/ByHost/$BID."*.plist)
    if (( ${#byhost[@]} > 0 )); then
      rm -f "${byhost[@]}" 2>/dev/null || true
    fi
  fi

  if [[ -n "${APP:-}" && -d "$APP" && -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  fi
}

trap cleanup_run EXIT
trap 'cleanup_run; exit 130' INT
trap 'cleanup_run; exit 143' TERM HUP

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
from safety import SafetyError, validate_contained_path, validate_notebook_name, validate_relative_page_path

try:
    _, target = validate_relative_page_path(rel_target, root, label="PAGE_200KB", reject_symlinks=True)
    if from_nb:
        from_nb = validate_notebook_name(from_nb, label="--200kb-from")
except SafetyError as exc:
    print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
    raise SystemExit(2)

os.makedirs(os.path.dirname(target), exist_ok=True)
validate_contained_path(target, root, label="PAGE_200KB", reject_symlinks=True)
if from_nb:
    src = validate_contained_path(os.path.join(root, from_nb), root, label="--200kb-from", reject_symlinks=True)
    if os.path.isdir(src):
        parts, total = [], 0
        for fname in sorted(os.listdir(src)):
            if fname.endswith(".md") and total < 200_000:
                fpath = validate_contained_path(os.path.join(src, fname), root, label="source page", reject_symlinks=True)
                with open(fpath, encoding="utf-8") as fh:
                    lines = [l for l in fh.read().split("\n") if "![" not in l]
                chunk = "\n".join(lines)
                parts.append(chunk)
                total += len(chunk)
        if total >= 50_000:
            with open(target, "w", encoding="utf-8") as fh:
                fh.write("# Perf 200 KB\n\n" + "\n\n".join(parts)[:200_000])
            raise SystemExit(0)
mklib.write_200kb_page(target, root=root)
PY
fi

# Configure isolated preference domain (verified com.ajm.type.perf.* above).
defaults delete "$BID" >/dev/null 2>&1 || true
rm -f "$HOME/Library/Preferences/$BID.plist" 2>/dev/null || true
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

  RUN_TRASH="$RUN/trash-$run"
  mkdir -p "$RUN_TRASH"
  CREATED_TRASH_DIRS+=("$RUN_TRASH")

  load="$(date +%T) yes=$(pgrep -x yes | wc -l | tr -d ' ') load=$(sysctl -n vm.loadavg | tr -d '{}')"
  echo "$load" > "${o:r}.load"
  echo "before: $load"

  # Launch the verified perf binary directly so we track its exact PID (never stealing focus).
  "$APP_BIN" \
    -ApplePersistenceIgnoreState YES \
    -libraryPath "$RUN/lib" \
    -TypePerfScript "$RUN/script.json" \
    -TypePerfOut "$o" \
    -TypePerfTrash "$RUN_TRASH" \
    -TypePerfAlpha "$ALPHA" \
    -TypePerfKey "${LIVE_KEY:-YES}" \
    >/dev/null 2>"${o:r}.err" &
  APP_PID=$!

  # Hang guard: terminate ONLY the exact tracked child PID (and never hold pipes open).
  (
    sleep "$LIMIT" </dev/null >/dev/null 2>&1 &
    SLEEP_PID=$!
    trap 'kill "$SLEEP_PID" 2>/dev/null || true; exit 0' TERM INT
    wait "$SLEEP_PID" 2>/dev/null || exit 0
    if kill -0 "$APP_PID" 2>/dev/null; then
      echo "stopped pid $APP_PID after ${LIMIT} s" >&2
      kill -TERM "$APP_PID" 2>/dev/null || true
      sleep 1
      kill -KILL "$APP_PID" 2>/dev/null || true
    fi
  ) </dev/null >/dev/null &
  GUARD_PID=$!

  if [[ -n "${LIVE_PROFILE:-}" || -n "${LIVE_SAMPLE:-}" ]]; then
    waited=0
    while [[ ! -f "$o" && "$waited" -lt $((LIMIT * 5)) ]]; do
      kill -0 "$APP_PID" 2>/dev/null || break
      sleep 0.2
      waited=$((waited + 1))
    done
    if kill -0 "$APP_PID" 2>/dev/null; then
      if [[ -n "${LIVE_PROFILE:-}" ]]; then
        rm -rf "$LIVE_PROFILE"
        xcrun xctrace record --template 'Time Profiler' --attach "$APP_PID" --output "$LIVE_PROFILE" --time-limit "${LIVE_PROFILE_SECONDS:-60}s" >/dev/null 2>&1 &
        profiler_limit=$((${LIVE_PROFILE_SECONDS:-60} + 60))
      else
        sample "$APP_PID" "${LIVE_SAMPLE_SECONDS:-20}" 1 -mayDie -file "$LIVE_SAMPLE" >/dev/null 2>&1 &
        profiler_limit=$((${LIVE_SAMPLE_SECONDS:-20} + 60))
      fi
      PROFILER_PID=$!
      # In the background and bounded: a stuck profiler can neither hang the run nor delay a signal.
      waited=0
      while kill -0 "$PROFILER_PID" 2>/dev/null && [[ "$waited" -lt $((profiler_limit * 5)) ]]; do
        sleep 0.2
        waited=$((waited + 1))
      done
      stop_child "$PROFILER_PID"
      PROFILER_PID=""
    fi
  fi

  APP_RC=0
  wait "$APP_PID" || APP_RC=$?
  APP_PID=""

  if [[ -n "$GUARD_PID" ]]; then
    kill -TERM "$GUARD_PID" 2>/dev/null || true
    wait "$GUARD_PID" 2>/dev/null || true
    GUARD_PID=""
  fi

  load="$(date +%T) yes=$(pgrep -x yes | wc -l | tr -d ' ') load=$(sysctl -n vm.loadavg | tr -d '{}')"
  echo "$load" >> "${o:r}.load"
  echo "after: $load"

  if [[ "$APP_RC" -ne 0 ]]; then
    echo "error: perf app exited with code $APP_RC (stderr: ${o:r}.err)" >&2
    [[ -f "${o:r}.err" ]] && tail -n 20 "${o:r}.err" >&2
    exit "$APP_RC"
  fi

  if [[ ! -f "$o" ]]; then
    echo "error: perf driver produced no output at $o (stderr: ${o:r}.err)" >&2
    [[ -f "${o:r}.err" ]] && tail -n 20 "${o:r}.err" >&2
    exit 1
  fi

  # Strict validation via table.py: fails non-zero if malformed, done!=true, covered>0, or hidden samples.
  python3 "$HERE/table.py" "$o"
done
