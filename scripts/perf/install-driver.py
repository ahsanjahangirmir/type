#!/usr/bin/env python3
"""Inject PerfDriver.swift into a temporary Type build staging directory.

Usage:
  install-driver.py <staging-dir> <name>

Safety:
  - Refuses /Users/ajm/Code/type, ~/Documents, any directory outside /tmp or
    $TMPDIR, and any directory containing a .git entry (so it never mutates a
    git checkout or worktree).
  - Rewrites PRODUCT_BUNDLE_IDENTIFIER to com.ajm.type.perf.<name>.
  - Strips CFBundleDocumentTypes from Type/Info.plist.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys

from safety import (
    PERF_BUNDLE_PREFIX,
    SafetyError,
    validate_build_staging_dir,
    validate_perf_name,
)


def _inject_hook(path: str, anchor: str, line: str) -> None:
    with open(path, encoding="utf-8") as fh:
        content = fh.read()
    if line in content:
        return
    count = content.count(anchor)
    if count != 1:
        raise RuntimeError(f"Expected exactly 1 anchor in {path}, found {count}: {anchor!r}")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content.replace(anchor, anchor + line, 1))


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: install-driver.py <staging-dir> <name>", file=sys.stderr)
        return 2

    try:
        staging = validate_build_staging_dir(argv[0])
        name = validate_perf_name(argv[1])
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2

    bundle_id = f"{PERF_BUNDLE_PREFIX}{name}"
    here = os.path.dirname(os.path.abspath(__file__))

    pbxproj = os.path.join(staging, "Type.xcodeproj", "project.pbxproj")
    if not os.path.isfile(pbxproj):
        print(f"error: {pbxproj} not found", file=sys.stderr)
        return 1

    # 1. Copy PerfDriver.swift into the staging copy.
    shutil.copy(
        os.path.join(here, "PerfDriver.swift"),
        os.path.join(staging, "Type", "App", "PerfDriver.swift"),
    )

    # 2. Rewrite bundle identifier and register PerfDriver.swift in Xcode project.
    with open(pbxproj, encoding="utf-8") as fh:
        proj = fh.read()

    proj = re.sub(
        r"PRODUCT_BUNDLE_IDENTIFIER = com\.ajm\.type(\.perf\.[A-Za-z0-9._-]+)?;",
        f"PRODUCT_BUNDLE_IDENTIFIER = {bundle_id};",
        proj,
    )

    if "PerfDriver.swift" not in proj:
        lines = []
        for line in proj.split("\n"):
            lines.append(line)
            if "DebugSnapshot.swift" in line:
                lines.append(
                    line.replace("DebugSnapshot", "PerfDriver")
                    .replace("35B6CDE23D864A7230C6F157", "FEEDFACE00000000000000A1")
                    .replace("5BA3D365198957072C20E30F", "FEEDFACE00000000000000A2")
                )
        proj = "\n".join(lines)

    with open(pbxproj, "w", encoding="utf-8") as fh:
        fh.write(proj)

    # 3. Inject the two one-line hooks.
    _inject_hook(
        os.path.join(staging, "Type", "App", "TypeApp.swift"),
        "    init() {\n",
        "        PerfDriver.startIfRequested()\n",
    )
    _inject_hook(
        os.path.join(staging, "Type", "Library", "LibraryWindow.swift"),
        "        state.editor = controller\n",
        "        PerfDriver.attach(state: state, controller: controller)\n",
    )

    # 4. Strip CFBundleDocumentTypes so LaunchServices never associates files with the perf copy.
    info_plist = os.path.join(staging, "Type", "Info.plist")
    subprocess.call(
        ["/usr/libexec/PlistBuddy", "-c", "Delete :CFBundleDocumentTypes", info_plist],
        stderr=subprocess.DEVNULL,
    )

    print(f"installed perf driver ({bundle_id}) into {staging}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
