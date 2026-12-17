#!/usr/bin/env python3
"""lock.py shared|exclusive [--timeout S] [--lock-file PATH] -- cmd...

Builds take the lock SHARED; timed runs take it EXCLUSIVE so a timed measurement
never overlaps a build or another timed run. A gate lock prevents waiting
exclusive runs from being starved by continuous shared builds.
"""

from __future__ import annotations

import fcntl
import os
import signal
import subprocess
import sys
import time


DEFAULT_LOCK_FILE = os.environ.get("PERF_LOCK_FILE", "/tmp/type-perf.lock")


def _take(fh, mode: int, started: float, timeout: float) -> None:
    while True:
        try:
            fcntl.flock(fh, mode | fcntl.LOCK_NB)
            return
        except BlockingIOError:
            if time.time() - started > timeout:
                print("lock timeout", file=sys.stderr)
                raise SystemExit(75)
            time.sleep(0.3)


def _run_forwarding_signals(cmd: list[str]) -> int:
    """Run `cmd` holding the lock; INT/TERM/HUP go to it, and the lock is kept until it has cleaned up."""
    child: subprocess.Popen | None = None
    pending: list[int] = []

    def forward(signum, _frame) -> None:
        if child is None:
            pending.append(signum)
        elif child.poll() is None:
            child.send_signal(signum)

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, forward)
    child = subprocess.Popen(cmd)
    for signum in pending:
        child.send_signal(signum)
    rc = child.wait()
    return 128 - rc if rc < 0 else rc


def main(argv: list[str]) -> int:
    if len(argv) < 3 or "--" not in argv:
        print(
            "usage: lock.py shared|exclusive [--timeout S] [--lock-file PATH] -- cmd...",
            file=sys.stderr,
        )
        return 2

    mode = argv[0]
    if mode not in ("shared", "exclusive"):
        print(f"invalid lock mode: {mode!r} (expected 'shared' or 'exclusive')", file=sys.stderr)
        return 2

    sep = argv.index("--")
    opts = argv[1:sep]
    cmd = argv[sep + 1 :]
    if not cmd:
        print("missing command after '--'", file=sys.stderr)
        return 2

    timeout = 1500.0
    lock_path = DEFAULT_LOCK_FILE
    i = 0
    while i < len(opts):
        opt = opts[i]
        if opt == "--timeout" and i + 1 < len(opts):
            timeout = float(opts[i + 1])
            i += 2
        elif opt == "--lock-file" and i + 1 < len(opts):
            lock_path = opts[i + 1]
            i += 2
        else:
            print(f"unknown option: {opt}", file=sys.stderr)
            return 2

    lock_dir = os.path.dirname(os.path.abspath(lock_path))
    if lock_dir:
        os.makedirs(lock_dir, exist_ok=True)
    gate_path = lock_path + ".gate"

    started = time.time()
    with open(lock_path, "a+") as lock_fh, open(gate_path, "a+") as gate_fh:
        _take(gate_fh, fcntl.LOCK_EX, started, timeout)
        _take(
            lock_fh,
            fcntl.LOCK_EX if mode == "exclusive" else fcntl.LOCK_SH,
            started,
            timeout,
        )
        fcntl.flock(gate_fh, fcntl.LOCK_UN)
        print(
            f"[lock {mode} after {time.time() - started:.1f}s, load {os.getloadavg()[0]:.1f}]",
            file=sys.stderr,
        )
        return _run_forwarding_signals(cmd)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
