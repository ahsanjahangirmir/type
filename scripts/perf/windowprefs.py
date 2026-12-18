#!/usr/bin/env python3
"""Apply full-window geometry preferences to an isolated com.ajm.type.perf.<name> domain.

If --prefs <plist> is given, copies the saved `library-AppWindow-1` window size
and sidebar width from that scratch plist. Otherwise writes a clean default
window frame so synthetic runs open at a realistic desktop window size.
"""

from __future__ import annotations

import argparse
import os
import plistlib
import subprocess
import sys
import tempfile

from safety import SafetyError, validate_bundle_id, validate_scratch_path

DEFAULT_FRAME = "40 40 1440 900 0 0 1512 982"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Import window frame prefs for a perf Type build.")
    parser.add_argument("bundle_id", help="Target bundle ID (must start with com.ajm.type.perf.).")
    parser.add_argument("--prefs", help="Optional scratch plist containing library-AppWindow-1 keys.")
    parser.add_argument("--frame", default=DEFAULT_FRAME, help="Fallback NSWindow Frame string.")
    args = parser.parse_args(argv)

    try:
        bid = validate_bundle_id(args.bundle_id)
        prefs_path = (
            validate_scratch_path(args.prefs, label="prefs plist", require_tmp=False)
            if args.prefs
            else None
        )
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2

    keep: dict = {}
    if prefs_path:
        with open(prefs_path, "rb") as fh:
            raw = plistlib.load(fh)
        keep = {k: v for k, v in raw.items() if "library-AppWindow-1" in k}

    if not keep:
        keep = {"NSWindow Frame library-AppWindow-1": args.frame}

    with tempfile.NamedTemporaryFile(prefix=f"{bid}.win.", suffix=".plist", dir="/tmp", delete=False) as tf:
        tmp_plist = tf.name
        plistlib.dump(keep, tf)

    try:
        subprocess.check_call(["defaults", "import", bid, tmp_plist])
    finally:
        if os.path.exists(tmp_plist):
            os.remove(tmp_plist)

    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
