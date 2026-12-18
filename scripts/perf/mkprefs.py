#!/usr/bin/env python3
"""Populate an isolated com.ajm.type.perf.<name> preference domain.

Supports two modes:
  - Clone mode (--prefs <plist>): reads a scratch plist, rewrites library paths
    to point at <library-dir>, strips NS* keys, and propagates tags across
    scaled ` v<N>.md` pages in any notebook.
  - Synthetic mode (no --prefs): generates clean default preferences with manual
    page order, pins, and Finder colour tags for synthetic libraries.

Safety:
  Refuses com.ajm.type (requires com.ajm.type.perf.*) and refuses any library
  path under ~/Documents or the repository checkout.
"""

from __future__ import annotations

import argparse
import os
import plistlib
import random
import re
import subprocess
import sys
import tempfile

from safety import SafetyError, validate_bundle_id, validate_scratch_path

TAG_NAMES = ["red", "orange", "yellow", "green", "blue", "purple", "gray"]


def _rewrite_paths(obj, old_roots: list[str], new_root: str):
    if isinstance(obj, str):
        out = obj
        for old in old_roots:
            if old:
                out = out.replace(old, new_root)
        return out
    if isinstance(obj, list):
        return [_rewrite_paths(x, old_roots, new_root) for x in obj]
    if isinstance(obj, dict):
        return {
            _rewrite_paths(k, old_roots, new_root): _rewrite_paths(v, old_roots, new_root)
            for k, v in obj.items()
        }
    return obj


def build_cloned_prefs(prefs_path: str, lib_dir: str) -> dict:
    with open(prefs_path, "rb") as fh:
        raw = plistlib.load(fh)

    old_roots = [os.path.expanduser("~/Documents/Type")]
    saved_lib = raw.get("libraryPath")
    if isinstance(saved_lib, str) and saved_lib:
        expanded = os.path.expanduser(saved_lib)
        if expanded not in old_roots:
            old_roots.append(expanded)
        if saved_lib not in old_roots:
            old_roots.append(saved_lib)

    cleaned = {
        k: (_rewrite_paths(v, old_roots, lib_dir) if not isinstance(v, bytes) else v)
        for k, v in raw.items()
        if not k.startswith("NS")
    }
    cleaned["libraryPath"] = lib_dir

    tags = dict(cleaned.get("pageTags", {}))
    if os.path.isdir(lib_dir):
        for entry in sorted(os.listdir(lib_dir)):
            nb = os.path.join(lib_dir, entry)
            if not os.path.isdir(nb):
                continue
            for fname in os.listdir(nb):
                match = re.match(r"^(.*) v\d+\.md$", fname)
                if match:
                    base_tags = tags.get(os.path.join(nb, match.group(1) + ".md"))
                    if base_tags:
                        tags[os.path.join(nb, fname)] = base_tags
    cleaned["pageTags"] = tags
    return cleaned


def build_synthetic_prefs(lib_dir: str, *, seed: int = 1) -> dict:
    rng = random.Random(seed)
    notebooks = [
        d
        for d in sorted(os.listdir(lib_dir))
        if not d.startswith(".") and os.path.isdir(os.path.join(lib_dir, d))
    ]

    sorts: dict[str, str] = {}
    orders: dict[str, list[str]] = {}
    pins: list[str] = []
    tags: dict[str, list[str]] = {}

    for nb in notebooks:
        nb_path = os.path.join(lib_dir, nb)
        files = sorted(f for f in os.listdir(nb_path) if f.endswith(".md"))
        if not files:
            continue
        sorts[nb_path] = "manual"
        shuffled = list(files)
        rng.shuffle(shuffled)
        orders[nb_path] = shuffled

        pin_count = min(3 if len(files) >= 50 else 2, len(files))
        for fname in files[:pin_count]:
            pins.append(os.path.join(nb_path, fname))

        for idx, fname in enumerate(files):
            if idx % 4 == 0:
                tag = TAG_NAMES[(idx // 4) % len(TAG_NAMES)]
                tags[os.path.join(nb_path, fname)] = [tag]

    return {
        "libraryPath": lib_dir,
        "notebookOrder": notebooks,
        "notebookPageSorts": sorts,
        "notebookPageOrders": orders,
        "pinnedPages": pins,
        "pageTags": tags,
        "showStats": True,
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Configure isolated prefs for a perf Type build.")
    parser.add_argument("bundle_id", help="Target bundle ID (must start with com.ajm.type.perf.).")
    parser.add_argument("library_dir", help="Scratch library directory (must not be under ~/Documents).")
    parser.add_argument("--prefs", help="Optional scratch plist to clone and rewrite paths from.")
    parser.add_argument("--seed", type=int, default=1, help="Seed for synthetic prefs generation.")
    args = parser.parse_args(argv)

    try:
        bid = validate_bundle_id(args.bundle_id)
        lib = validate_scratch_path(args.library_dir, label="library_dir", require_tmp=False)
        if args.prefs:
            prefs_path = validate_scratch_path(args.prefs, label="prefs plist", require_tmp=False)
        else:
            prefs_path = None
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2

    normalized_lib = os.path.realpath(lib).replace("/private/tmp/", "/tmp/")
    data = (
        build_cloned_prefs(prefs_path, normalized_lib)
        if prefs_path
        else build_synthetic_prefs(normalized_lib, seed=args.seed)
    )

    with tempfile.NamedTemporaryFile(prefix=f"{bid}.", suffix=".plist", dir="/tmp", delete=False) as tf:
        tmp_plist = tf.name
        plistlib.dump(data, tf)

    try:
        subprocess.check_call(["defaults", "import", bid, tmp_plist])
    finally:
        if os.path.exists(tmp_plist):
            os.remove(tmp_plist)

    print(f"imported {bid} (tags={len(data.get('pageTags', {}))}, pins={len(data.get('pinnedPages', []))})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
