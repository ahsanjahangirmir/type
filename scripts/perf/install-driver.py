#!/usr/bin/env python3
"""Inject PerfDriver.swift into a temporary Type build staging directory.

Usage:
  install-driver.py <staging-dir> <name>

Safety:
  - Refuses the repository checkout, ~/Documents, any directory outside /tmp or
    $TMPDIR, any directory containing a .git entry, and ANY symlink anywhere
    along the modified target file paths.
  - Rewrites PRODUCT_BUNDLE_IDENTIFIER to com.ajm.type.perf.<name>.
  - Strips CFBundleDocumentTypes from Type/Info.plist and verifies absence.
"""

from __future__ import annotations

import os
import plistlib
import re
import shutil
import subprocess
import sys

from safety import (
    PERF_BUNDLE_PREFIX,
    SafetyError,
    validate_build_staging_dir,
    validate_contained_path,
    validate_perf_name,
)

EXPECTED_DRIVER_BUILD_UUID = "FEEDFACE00000000000000A1"
EXPECTED_DRIVER_REF_UUID = "FEEDFACE00000000000000A2"
EXPECTED_BUNDLE_ID_LINES = 2  # the app target's Debug and Release configurations
EXPECTED_MEMBERSHIP_LINES = 4  # build file, file reference, group entry, Sources phase entry


def _staged_target(staging: str, *parts: str, label: str) -> str:
    return validate_contained_path(
        os.path.join(staging, *parts),
        staging,
        label=label,
        reject_symlinks=True,
    )


def _inject_hook(path: str, anchor: str, line: str) -> None:
    with open(path, encoding="utf-8") as fh:
        content = fh.read()
    if line in content:
        if content.count(line) != 1 or content.count(anchor + line) != 1:
            raise RuntimeError(f"Unexpected existing hook in {path}: {line!r}")
        return
    count = content.count(anchor)
    if count != 1:
        raise RuntimeError(f"Expected exactly 1 anchor in {path}, found {count}: {anchor!r}")
    updated = content.replace(anchor, anchor + line, 1)
    if updated.count(anchor + line) != 1 or updated.count(line) != 1:
        raise RuntimeError(f"Failed to verify single hook injection in {path}")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(updated)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: install-driver.py <staging-dir> <name>", file=sys.stderr)
        return 2

    try:
        staging = validate_build_staging_dir(argv[0])
        name = validate_perf_name(argv[1])

        # Validate every target path and intermediate component BEFORE mutating anything.
        _staged_target(staging, "Type", label="staged Type dir")
        _staged_target(staging, "Type", "App", label="staged Type/App dir")
        driver_dst = _staged_target(staging, "Type", "App", "PerfDriver.swift", label="staged PerfDriver.swift")
        type_app_swift = _staged_target(staging, "Type", "App", "TypeApp.swift", label="staged TypeApp.swift")
        _staged_target(staging, "Type", "Library", label="staged Type/Library dir")
        lib_window_swift = _staged_target(staging, "Type", "Library", "LibraryWindow.swift", label="staged LibraryWindow.swift")
        info_plist = _staged_target(staging, "Type", "Info.plist", label="staged Info.plist")
        _staged_target(staging, "Type.xcodeproj", label="staged Type.xcodeproj")
        pbxproj = _staged_target(staging, "Type.xcodeproj", "project.pbxproj", label="staged project.pbxproj")
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2

    bundle_id = f"{PERF_BUNDLE_PREFIX}{name}"
    here = os.path.dirname(os.path.abspath(__file__))

    for required in (pbxproj, type_app_swift, lib_window_swift, info_plist):
        if not os.path.isfile(required):
            print(f"error: required file not found: {required}", file=sys.stderr)
            return 1

    # 1. Copy PerfDriver.swift into the verified staging copy.
    shutil.copyfile(os.path.join(here, "PerfDriver.swift"), driver_dst)

    # 2. Rewrite bundle identifier and register PerfDriver.swift in Xcode project.
    with open(pbxproj, encoding="utf-8") as fh:
        proj = fh.read()

    proj, bid_count = re.subn(
        r"PRODUCT_BUNDLE_IDENTIFIER = com\.ajm\.type(\.perf\.[A-Za-z0-9._-]+)?;",
        f"PRODUCT_BUNDLE_IDENTIFIER = {bundle_id};",
        proj,
    )
    if bid_count != EXPECTED_BUNDLE_ID_LINES:
        print(
            f"error: rewrote {bid_count} PRODUCT_BUNDLE_IDENTIFIER lines in project.pbxproj, "
            f"expected {EXPECTED_BUNDLE_ID_LINES}",
            file=sys.stderr,
        )
        return 1
    if "PRODUCT_BUNDLE_IDENTIFIER = com.ajm.type;" in proj:
        print("error: unrewritten com.ajm.type bundle identifier remains in project.pbxproj", file=sys.stderr)
        return 1

    if "PerfDriver.swift" not in proj:
        lines = []
        debug_matches = 0
        for line in proj.split("\n"):
            lines.append(line)
            if "DebugSnapshot.swift" in line:
                debug_matches += 1
                lines.append(
                    line.replace("DebugSnapshot", "PerfDriver")
                    .replace("35B6CDE23D864A7230C6F157", EXPECTED_DRIVER_BUILD_UUID)
                    .replace("5BA3D365198957072C20E30F", EXPECTED_DRIVER_REF_UUID)
                )
        if debug_matches != EXPECTED_MEMBERSHIP_LINES:
            print(
                f"error: found {debug_matches} DebugSnapshot.swift lines in project.pbxproj, "
                f"expected {EXPECTED_MEMBERSHIP_LINES}",
                file=sys.stderr,
            )
            return 1
        proj = "\n".join(lines)

    driver_lines = sum("PerfDriver.swift" in line for line in proj.split("\n"))
    if (
        driver_lines != EXPECTED_MEMBERSHIP_LINES
        or proj.count(EXPECTED_DRIVER_BUILD_UUID) != 2
        or proj.count(EXPECTED_DRIVER_REF_UUID) != 3
    ):
        print("error: PerfDriver.swift membership verification failed in project.pbxproj", file=sys.stderr)
        return 1

    with open(pbxproj, "w", encoding="utf-8") as fh:
        fh.write(proj)

    # 3. Inject the two one-line hooks (each validated for exact anchor count == 1).
    _inject_hook(
        type_app_swift,
        "    init() {\n",
        "        PerfDriver.startIfRequested()\n",
    )
    _inject_hook(
        lib_window_swift,
        "        state.editor = controller\n",
        "        PerfDriver.attach(state: state, controller: controller)\n",
    )

    # 4. Strip CFBundleDocumentTypes so LaunchServices never associates files with the perf copy.
    with open(info_plist, "rb") as fh:
        plist_before = plistlib.load(fh)
    if "CFBundleDocumentTypes" in plist_before:
        rc = subprocess.call(
            ["/usr/libexec/PlistBuddy", "-c", "Delete :CFBundleDocumentTypes", info_plist],
            stderr=subprocess.PIPE,
        )
        if rc != 0:
            print(f"error: PlistBuddy failed to delete CFBundleDocumentTypes (exit {rc})", file=sys.stderr)
            return 1

    with open(info_plist, "rb") as fh:
        plist_after = plistlib.load(fh)
    if "CFBundleDocumentTypes" in plist_after:
        print("error: CFBundleDocumentTypes still present in staged Info.plist", file=sys.stderr)
        return 1

    print(f"installed perf driver ({bundle_id}) into {staging}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
