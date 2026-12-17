#!/usr/bin/env python3
"""Compare two Type safety-check manifest.json files for byte-identical files and settings.

Usage:
    compare-safety.py <baseline_manifest.json> <candidate_manifest.json>
                      [--label-a BASELINE] [--label-b CANDIDATE]

Exits 0 if and only if every relative file path, raw SHA-256 digest, and normalized
settings key/value match identically. Exits non-zero with a clear diff on any mismatch.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


def diff_values(path: str, a: Any, b: Any, out: list[str], label_a: str, label_b: str) -> None:
    if type(a) is not type(b):
        out.append(
            f"  {path}: type mismatch ({label_a}={type(a).__name__} {a!r}, "
            f"{label_b}={type(b).__name__} {b!r})"
        )
        return

    if isinstance(a, dict):
        keys_a = set(a.keys())
        keys_b = set(b.keys())
        for key in sorted(keys_a - keys_b):
            out.append(f"  {path}.{key}: missing in {label_b} ({label_a}={a[key]!r})")
        for key in sorted(keys_b - keys_a):
            out.append(f"  {path}.{key}: extra in {label_b} ({label_b}={b[key]!r})")
        for key in sorted(keys_a & keys_b):
            diff_values(f"{path}.{key}", a[key], b[key], out, label_a, label_b)
        return

    if isinstance(a, list):
        if a != b:
            out.append(f"  {path}: list mismatch\n    {label_a}: {a!r}\n    {label_b}: {b!r}")
        return

    if a != b:
        out.append(f"  {path}: {label_a}={a!r} != {label_b}={b!r}")


def load_manifest(path: Path) -> dict[str, Any]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except OSError as exc:
        raise ValueError(f"cannot read {path}: {exc}") from exc
    except json.JSONDecodeError as exc:
        raise ValueError(f"invalid JSON in {path}: {exc}") from exc

    if not isinstance(data, dict):
        raise ValueError(f"manifest {path} must be a JSON object")
    if not isinstance(data.get("files"), dict):
        raise ValueError(f"manifest {path} missing 'files' object")
    if not isinstance(data.get("settings"), dict):
        raise ValueError(f"manifest {path} missing 'settings' object")
    return data


def compare_manifests(
    manifest_a: dict[str, Any],
    manifest_b: dict[str, Any],
    label_a: str = "baseline",
    label_b: str = "candidate",
) -> list[str]:
    errors: list[str] = []

    files_a: dict[str, str] = manifest_a["files"]
    files_b: dict[str, str] = manifest_b["files"]
    paths_a = set(files_a.keys())
    paths_b = set(files_b.keys())

    missing = sorted(paths_a - paths_b)
    extra = sorted(paths_b - paths_a)
    changed = sorted(p for p in (paths_a & paths_b) if files_a[p] != files_b[p])

    if missing:
        errors.append(f"Missing files in {label_b} ({len(missing)}):")
        for rel in missing:
            errors.append(f"  - {rel} ({label_a} sha256={files_a[rel]})")

    if extra:
        errors.append(f"Extra files in {label_b} ({len(extra)}):")
        for rel in extra:
            errors.append(f"  + {rel} ({label_b} sha256={files_b[rel]})")

    if changed:
        errors.append(f"Modified files ({len(changed)}):")
        for rel in changed:
            errors.append(f"  ~ {rel}")
            errors.append(f"      {label_a}: {files_a[rel]}")
            errors.append(f"      {label_b}: {files_b[rel]}")

    settings_diffs: list[str] = []
    diff_values("settings", manifest_a["settings"], manifest_b["settings"], settings_diffs, label_a, label_b)
    if settings_diffs:
        errors.append(f"Settings drift ({len(settings_diffs)}):")
        errors.extend(settings_diffs)

    return errors


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Compare two Type safety-check manifest.json files for exact equality."
    )
    parser.add_argument("manifest_a", type=Path, help="Baseline manifest.json")
    parser.add_argument("manifest_b", type=Path, help="Candidate manifest.json")
    parser.add_argument("--label-a", default="baseline", help="Display label for first manifest")
    parser.add_argument("--label-b", default="candidate", help="Display label for second manifest")
    args = parser.parse_args(argv)

    try:
        manifest_a = load_manifest(args.manifest_a)
        manifest_b = load_manifest(args.manifest_b)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    errors = compare_manifests(manifest_a, manifest_b, args.label_a, args.label_b)
    if errors:
        print(f"MISMATCH between {args.label_a} ({args.manifest_a}) and {args.label_b} ({args.manifest_b}):")
        for line in errors:
            print(line)
        return 1

    print(
        f"OK: {len(manifest_a['files'])} files and {len(manifest_a['settings'])} settings keys "
        f"match identically ({args.label_a} == {args.label_b})."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
