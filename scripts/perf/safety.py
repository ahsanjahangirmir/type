#!/usr/bin/env python3
"""Shared fail-closed safety guards for Type's performance measurement harness.

Every perf tool validates bundle IDs, window opacity, library paths, and build
targets through this module so no script can ever touch ~/Documents/Type,
com.ajm.type, /Applications/Type.app, or the main repo checkout.
"""

from __future__ import annotations

import argparse
import math
import os
import re
import sys
import tempfile

PERF_BUNDLE_PREFIX = "com.ajm.type.perf."
MAX_ALPHA = 0.05
DEFAULT_ALPHA = 0.02
FORBIDDEN_CHECKOUT = "/Users/ajm/Code/type"
FORBIDDEN_APP = "/Applications/Type.app"
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$")
BUNDLE_SUFFIX_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


class SafetyError(ValueError):
    """Raised when an input violates a hard performance-harness safety rule."""


def _norm_casefold(path: str) -> str:
    return os.path.normpath(path).casefold()


def _is_same_or_under(candidate: str, root: str) -> bool:
    c = _norm_casefold(candidate)
    r = _norm_casefold(root)
    if r == os.sep:
        return c == os.sep
    return c == r or c.startswith(r + os.sep)


def _allowed_temp_roots() -> list[str]:
    roots = ["/tmp", "/private/tmp"]
    tmpdir = tempfile.gettempdir()
    if tmpdir:
        roots.append(os.path.abspath(tmpdir))
        roots.append(os.path.realpath(tmpdir))
    seen: list[str] = []
    for root in roots:
        norm = os.path.normpath(root)
        if norm not in seen:
            seen.append(norm)
    return seen


def validate_perf_name(name: str) -> str:
    if not isinstance(name, str) or not NAME_RE.match(name):
        raise SafetyError(
            f"Invalid perf name {name!r}: must match {NAME_RE.pattern}"
        )
    return name


def validate_bundle_id(bundle_id: str) -> str:
    if not isinstance(bundle_id, str) or not bundle_id.startswith(PERF_BUNDLE_PREFIX):
        raise SafetyError(
            f"Refusing bundle ID {bundle_id!r}: must start with {PERF_BUNDLE_PREFIX!r}"
        )
    suffix = bundle_id[len(PERF_BUNDLE_PREFIX) :]
    if not suffix or not BUNDLE_SUFFIX_RE.match(suffix):
        raise SafetyError(
            f"Refusing bundle ID {bundle_id!r}: invalid suffix after {PERF_BUNDLE_PREFIX!r}"
        )
    return bundle_id


def validate_alpha(value: str | float | int) -> float:
    try:
        alpha = float(value)
    except (TypeError, ValueError) as exc:
        raise SafetyError(f"Refusing non-numeric window alpha {value!r}") from exc
    if not math.isfinite(alpha) or alpha < 0.0 or alpha > MAX_ALPHA:
        raise SafetyError(
            f"Refusing window alpha {alpha}: must be within [0.0, {MAX_ALPHA}]"
        )
    return alpha


def validate_scratch_path(
    path: str,
    *,
    label: str = "path",
    require_tmp: bool = False,
) -> str:
    if not isinstance(path, str) or not path.strip():
        raise SafetyError(f"Refusing empty {label}")

    expanded = os.path.expanduser(path)
    abs_path = os.path.abspath(expanded)
    real_path = os.path.realpath(expanded)

    home = os.path.abspath(os.path.expanduser("~"))
    home_real = os.path.realpath(home)
    docs = os.path.join(home, "Documents")
    docs_real = os.path.realpath(docs)
    forbidden_checkout_real = os.path.realpath(FORBIDDEN_CHECKOUT)
    forbidden_app_real = os.path.realpath(FORBIDDEN_APP)

    for candidate in (abs_path, real_path):
        if candidate in (os.sep, home, home_real):
            raise SafetyError(f"Refusing {label} {path!r}: root or home directory is forbidden")
        if _is_same_or_under(candidate, docs) or _is_same_or_under(candidate, docs_real):
            raise SafetyError(f"Refusing {label} {path!r}: paths under ~/Documents are forbidden")
        if _is_same_or_under(candidate, FORBIDDEN_CHECKOUT) or _is_same_or_under(
            candidate, forbidden_checkout_real
        ):
            raise SafetyError(
                f"Refusing {label} {path!r}: main checkout {FORBIDDEN_CHECKOUT} is forbidden"
            )
        if _is_same_or_under(candidate, FORBIDDEN_APP) or _is_same_or_under(
            candidate, forbidden_app_real
        ):
            raise SafetyError(
                f"Refusing {label} {path!r}: installed app {FORBIDDEN_APP} is forbidden"
            )

    if require_tmp:
        tmp_roots = _allowed_temp_roots()
        if not (
            any(_is_same_or_under(abs_path, r) for r in tmp_roots)
            and any(_is_same_or_under(real_path, r) for r in tmp_roots)
        ):
            raise SafetyError(
                f"Refusing {label} {path!r}: writable scratch path must reside under /tmp or $TMPDIR"
            )

    return abs_path


def validate_build_staging_dir(path: str) -> str:
    """Validate a temporary build staging directory that install-driver.py may mutate."""
    staged = validate_scratch_path(path, label="build staging dir", require_tmp=True)
    if os.path.exists(os.path.join(staged, ".git")):
        raise SafetyError(
            f"Refusing build staging dir {path!r}: contains .git (never mutate a git checkout)"
        )
    return staged


def validate_derived_data_dir(path: str) -> str:
    """Validate scratch DerivedData directory: must live in temp, never build/ or build-release/."""
    validated = validate_scratch_path(path, label="derivedDataPath", require_tmp=True)
    parts = {p.casefold() for p in validated.split(os.sep) if p}
    if "build" in parts or "build-release" in parts:
        raise SafetyError(
            f"Refusing derivedDataPath {path!r}: never build into build/ or build-release/"
        )
    return validated


def validate_app_bundle_path(path: str) -> str:
    validated = validate_scratch_path(path, label="app bundle", require_tmp=False)
    if _is_same_or_under(validated, "/Applications"):
        raise SafetyError(f"Refusing app bundle {path!r}: /Applications is forbidden")
    return validated


def _cli(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Validate Type perf harness safety invariants.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_name = sub.add_parser("name")
    p_name.add_argument("value")

    p_bid = sub.add_parser("bundle-id")
    p_bid.add_argument("value")

    p_alpha = sub.add_parser("alpha")
    p_alpha.add_argument("value")

    p_path = sub.add_parser("scratch-path")
    p_path.add_argument("value")
    p_path.add_argument("--require-tmp", action="store_true")
    p_path.add_argument("--label", default="path")

    p_dd = sub.add_parser("derived-data")
    p_dd.add_argument("value")

    p_app = sub.add_parser("app-path")
    p_app.add_argument("value")

    args = parser.parse_args(argv)
    try:
        if args.cmd == "name":
            print(validate_perf_name(args.value))
        elif args.cmd == "bundle-id":
            print(validate_bundle_id(args.value))
        elif args.cmd == "alpha":
            print(validate_alpha(args.value))
        elif args.cmd == "scratch-path":
            print(validate_scratch_path(args.value, label=args.label, require_tmp=args.require_tmp))
        elif args.cmd == "derived-data":
            print(validate_derived_data_dir(args.value))
        elif args.cmd == "app-path":
            print(validate_app_bundle_path(args.value))
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(_cli(sys.argv[1:]))
