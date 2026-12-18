#!/usr/bin/env python3
"""Shared fail-closed safety guards for Type's performance measurement harness.

Every perf tool validates bundle IDs, window opacity, library paths, relative
page paths, and build targets through this module so no script can ever touch
~/Documents/Type, com.ajm.type, /Applications/Type.app, or the repository
checkout.
"""

from __future__ import annotations

import argparse
import math
import os
from pathlib import Path
import plistlib
import re
import sys
import tempfile

PERF_BUNDLE_PREFIX = "com.ajm.type.perf."
MAX_ALPHA = 0.05
DEFAULT_ALPHA = 0.02
REPO_ROOT = str(Path(__file__).resolve().parents[2])
FORBIDDEN_APP = "/Applications/Type.app"
SCRATCH_MARKER = ".type-perf-scratch"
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


def _is_strictly_under(candidate: str, root: str) -> bool:
    c = _norm_casefold(candidate)
    r = _norm_casefold(root)
    if r == os.sep:
        return c != os.sep and c.startswith(os.sep)
    return c.startswith(r + os.sep)


def _allowed_temp_roots() -> list[str]:
    roots = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp"]
    tmpdir = tempfile.gettempdir()
    if tmpdir:
        roots.append(os.path.abspath(tmpdir))
        roots.append(os.path.realpath(tmpdir))
    env_tmp = os.environ.get("TMPDIR")
    if env_tmp:
        roots.append(os.path.abspath(env_tmp))
        roots.append(os.path.realpath(env_tmp))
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
    if isinstance(value, str):
        raw = value.strip()
        if not raw or raw != value or raw.startswith("-"):
            raise SafetyError(f"Refusing window alpha {value!r}")
    try:
        alpha = float(value)
    except (TypeError, ValueError) as exc:
        raise SafetyError(f"Refusing non-numeric window alpha {value!r}") from exc
    if not math.isfinite(alpha) or alpha < 0.0 or alpha > MAX_ALPHA:
        raise SafetyError(
            f"Refusing window alpha {alpha}: must be within [0.0, {MAX_ALPHA}]"
        )
    return alpha


def validate_notebook_name(name: str, *, label: str = "notebook name") -> str:
    if not isinstance(name, str) or not name or not name.strip():
        raise SafetyError(f"Refusing empty {label}")
    if "\0" in name:
        raise SafetyError(f"Refusing {label} {name!r}: contains NUL byte")
    if name in (".", "..") or name.startswith("."):
        raise SafetyError(f"Refusing {label} {name!r}: dot-prefixed or traversal names are forbidden")
    if "/" in name or "\\" in name:
        raise SafetyError(f"Refusing {label} {name!r}: path separators are forbidden")
    return name


def validate_scratch_path(
    path: str,
    *,
    label: str = "path",
    require_tmp: bool = False,
) -> str:
    if not isinstance(path, str) or not path.strip():
        raise SafetyError(f"Refusing empty {label}")
    if "\0" in path:
        raise SafetyError(f"Refusing {label}: contains NUL byte")

    expanded = os.path.expanduser(path)
    abs_path = os.path.abspath(expanded)
    real_path = os.path.realpath(expanded)

    home = os.path.abspath(os.path.expanduser("~"))
    home_real = os.path.realpath(home)
    docs = os.path.join(home, "Documents")
    docs_real = os.path.realpath(docs)
    repo_root_real = os.path.realpath(REPO_ROOT)
    forbidden_app_real = os.path.realpath(FORBIDDEN_APP)
    tmp_roots = _allowed_temp_roots()
    tmp_roots_fold = {_norm_casefold(r) for r in tmp_roots}

    for candidate in (abs_path, real_path):
        c_fold = _norm_casefold(candidate)
        if candidate in (os.sep, home, home_real) or c_fold in tmp_roots_fold:
            raise SafetyError(
                f"Refusing {label} {path!r}: root, home, or temp root directory is forbidden"
            )
        if _is_same_or_under(candidate, docs) or _is_same_or_under(candidate, docs_real):
            raise SafetyError(f"Refusing {label} {path!r}: paths under ~/Documents are forbidden")
        if _is_same_or_under(candidate, REPO_ROOT) or _is_same_or_under(
            candidate, repo_root_real
        ):
            raise SafetyError(
                f"Refusing {label} {path!r}: repository checkout {REPO_ROOT} is forbidden"
            )
        if _is_same_or_under(candidate, FORBIDDEN_APP) or _is_same_or_under(
            candidate, forbidden_app_real
        ):
            raise SafetyError(
                f"Refusing {label} {path!r}: installed app {FORBIDDEN_APP} is forbidden"
            )

    if require_tmp:
        if not (
            any(_is_strictly_under(abs_path, r) for r in tmp_roots)
            and any(_is_strictly_under(real_path, r) for r in tmp_roots)
        ):
            raise SafetyError(
                f"Refusing {label} {path!r}: writable scratch path must reside strictly under /tmp or $TMPDIR"
            )

    return abs_path


def validate_contained_path(
    path: str,
    root: str,
    *,
    label: str = "path",
    reject_symlinks: bool = False,
) -> str:
    """Assert `path` resolves strictly inside canonical `root` (and never ~/Documents)."""
    root_abs = os.path.abspath(os.path.expanduser(root))
    root_real = os.path.realpath(root_abs)
    path_abs = os.path.abspath(os.path.expanduser(path))
    path_real = os.path.realpath(path_abs)

    if not _is_strictly_under(path_real, root_real):
        raise SafetyError(f"Refusing {label} {path!r}: resolves outside root {root!r}")

    if reject_symlinks:
        # Walk every component strictly below root_real using the path relative to root_abs or root_real.
        if _is_strictly_under(path_abs, root_abs):
            rel = os.path.relpath(path_abs, root_abs)
            base = root_abs
        elif _is_strictly_under(path_abs, root_real):
            rel = os.path.relpath(path_abs, root_real)
            base = root_real
        else:
            raise SafetyError(f"Refusing {label} {path!r}: path does not stay under root {root!r}")
        cur = base
        for part in Path(rel).parts:
            cur = os.path.join(cur, part)
            if os.path.islink(cur):
                raise SafetyError(f"Refusing {label} {path!r}: symlink encountered at {cur!r}")

    validate_scratch_path(path_real, label=label, require_tmp=False)
    return path_real


def validate_relative_page_path(
    rel_path: str,
    library_root: str,
    *,
    label: str = "page path",
    reject_symlinks: bool = False,
) -> tuple[str, str]:
    """Validate a relative '<notebook>/<file>.md' path stays strictly inside `library_root`."""
    if not isinstance(rel_path, str) or not rel_path or not rel_path.strip():
        raise SafetyError(f"Refusing empty {label}")
    if "\0" in rel_path or "\\" in rel_path:
        raise SafetyError(f"Refusing {label} {rel_path!r}: forbidden characters")
    if os.path.isabs(rel_path) or rel_path.startswith("/") or rel_path.startswith("~"):
        raise SafetyError(f"Refusing {label} {rel_path!r}: must be a relative path")

    parts = rel_path.split("/")
    if len(parts) < 2:
        raise SafetyError(f"Refusing {label} {rel_path!r}: expected '<notebook>/<page>.md'")
    for part in parts:
        if not part or part in (".", ".."):
            raise SafetyError(f"Refusing {label} {rel_path!r}: traversal component forbidden")

    validate_notebook_name(parts[0], label=f"{label} notebook")
    if parts[-1].startswith("."):
        raise SafetyError(f"Refusing {label} {rel_path!r}: hidden file name forbidden")

    root_real = os.path.realpath(os.path.expanduser(library_root))
    cur = root_real
    for part in parts:
        cur = os.path.join(cur, part)
        if reject_symlinks and os.path.islink(cur):
            raise SafetyError(f"Refusing {label} {rel_path!r}: symlink component {cur!r}")
        resolved = os.path.realpath(cur)
        if not _is_strictly_under(resolved, root_real):
            raise SafetyError(f"Refusing {label} {rel_path!r}: escapes library root {library_root!r}")

    target_real = validate_contained_path(
        os.path.join(root_real, *parts),
        root_real,
        label=label,
        reject_symlinks=reject_symlinks,
    )
    return "/".join(parts), target_real


def validate_library_tree(root: str, *, label: str = "library") -> str:
    """Refuse a library holding any symlink that leads out of it (a copy would keep the link)."""
    root_real = os.path.realpath(validate_scratch_path(root, label=label))
    for folder, dirs, files in os.walk(root_real, followlinks=False):
        for entry in dirs + files:
            full = os.path.join(folder, entry)
            if os.path.islink(full) and not _is_strictly_under(os.path.realpath(full), root_real):
                raise SafetyError(f"Refusing {label} {root!r}: symlink {full!r} leads outside it")
    return root_real


def validate_output_json(path: str, library: str, inputs: list[str]) -> str:
    """The output (and its .err/.load siblings) is overwritten, so it may never be one of the inputs."""
    out = validate_scratch_path(path, label="output json")
    if not out.endswith(".json"):
        raise SafetyError(f"Refusing output json {path!r}: must end in .json")
    if os.path.islink(out) or os.path.isdir(out):
        raise SafetyError(f"Refusing output json {path!r}: must be a plain file path")
    validate_non_overlapping_paths(library, out, label_a="library", label_b="output json")
    for item in inputs:
        if item:
            validate_non_overlapping_paths(item, out, label_a="input file", label_b="output json")
    return out


def validate_non_overlapping_paths(
    path_a: str,
    path_b: str,
    *,
    label_a: str = "source",
    label_b: str = "destination",
) -> None:
    a_abs = os.path.abspath(os.path.expanduser(path_a))
    b_abs = os.path.abspath(os.path.expanduser(path_b))
    a_real = os.path.realpath(a_abs)
    b_real = os.path.realpath(b_abs)
    for a, b in ((a_abs, b_abs), (a_real, b_real)):
        if _is_same_or_under(a, b) or _is_same_or_under(b, a):
            raise SafetyError(
                f"Refusing overlapping {label_a} ({path_a!r}) and {label_b} ({path_b!r})"
            )


def _has_owned_perf_prefix(path: str, allowed_prefix: str = "type-perf-") -> bool:
    real = os.path.realpath(path)
    for root in _allowed_temp_roots():
        root_real = os.path.realpath(root)
        if _is_strictly_under(real, root_real):
            rel = os.path.relpath(real, root_real)
            parts = Path(rel).parts
            if any(p.startswith(allowed_prefix) for p in parts):
                return True
    return False


def validate_removable_scratch_dir(
    path: str,
    *,
    label: str = "scratch dir",
    marker: str = SCRATCH_MARKER,
    allowed_prefix: str = "type-perf-",
) -> str:
    """Verify a temp scratch directory is safe to recreate/delete (ownership + marker/prefix)."""
    validated = validate_scratch_path(path, label=label, require_tmp=True)
    if os.path.islink(validated):
        raise SafetyError(f"Refusing to remove symlink {label}: {path!r}")
    if os.path.exists(validated):
        if not os.path.isdir(validated):
            raise SafetyError(f"Refusing to replace non-directory {label}: {path!r}")
        st = os.lstat(validated)
        if st.st_uid != os.getuid():
            raise SafetyError(f"Refusing to remove {label} {path!r}: not owned by current user")
        entries = os.listdir(validated)
        if entries:
            has_marker = os.path.isfile(os.path.join(validated, marker))
            has_prefix = _has_owned_perf_prefix(validated, allowed_prefix=allowed_prefix)
            if not (has_marker or has_prefix):
                raise SafetyError(
                    f"Refusing to wipe non-empty directory {path!r} without {marker!r} or {allowed_prefix!r} prefix"
                )
    return validated


def validate_build_staging_dir(path: str) -> str:
    """Validate a temporary build staging directory that install-driver.py may mutate."""
    staged = validate_scratch_path(path, label="build staging dir", require_tmp=True)
    if os.path.islink(staged):
        raise SafetyError(f"Refusing symlink build staging dir {path!r}")
    if os.path.exists(os.path.join(staged, ".git")):
        raise SafetyError(
            f"Refusing build staging dir {path!r}: contains .git (never mutate a git checkout)"
        )
    # Also ensure no ancestor inside temp contains .git.
    cur = os.path.realpath(staged)
    tmp_roots_fold = {_norm_casefold(os.path.realpath(r)) for r in _allowed_temp_roots()}
    while _norm_casefold(cur) not in tmp_roots_fold and cur != os.sep:
        if os.path.exists(os.path.join(cur, ".git")):
            raise SafetyError(
                f"Refusing build staging dir {path!r}: inside a git repository at {cur!r}"
            )
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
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


def validate_app_bundle_path(path: str, *, require_verified_executable: bool = False) -> str:
    validated = validate_scratch_path(path, label="app bundle", require_tmp=False)
    real_app = os.path.realpath(validated)
    if _is_same_or_under(validated, "/Applications") or _is_same_or_under(real_app, "/Applications"):
        raise SafetyError(f"Refusing app bundle {path!r}: /Applications is forbidden")

    if require_verified_executable:
        if not validated.endswith(".app") or not os.path.isdir(validated) or os.path.islink(validated):
            raise SafetyError(f"Refusing app bundle {path!r}: must be a real .app directory")

        plist_rel = ("Contents", "Info.plist")
        exe_rel = ("Contents", "MacOS", "Type")
        for rel_parts in (plist_rel, exe_rel):
            cur = validated
            for part in rel_parts:
                cur = os.path.join(cur, part)
                if os.path.islink(cur):
                    raise SafetyError(f"Refusing app bundle {path!r}: symlink at {cur!r}")
                if not _is_strictly_under(os.path.realpath(cur), real_app):
                    raise SafetyError(f"Refusing app bundle {path!r}: {cur!r} escapes bundle")

        plist_path = os.path.join(validated, *plist_rel)
        exe_path = os.path.join(validated, *exe_rel)
        if not os.path.isfile(plist_path):
            raise SafetyError(f"Refusing app bundle {path!r}: missing Contents/Info.plist")
        if not os.path.isfile(exe_path) or not os.access(exe_path, os.X_OK):
            raise SafetyError(f"Refusing app bundle {path!r}: missing executable Contents/MacOS/Type")

        try:
            with open(plist_path, "rb") as fh:
                plist = plistlib.load(fh)
        except Exception as exc:
            raise SafetyError(f"Refusing app bundle {path!r}: unreadable Info.plist ({exc})") from exc

        validate_bundle_id(plist.get("CFBundleIdentifier", ""))
        if "CFBundleDocumentTypes" in plist:
            raise SafetyError(f"Refusing app bundle {path!r}: CFBundleDocumentTypes still present")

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

    p_nb = sub.add_parser("notebook-name")
    p_nb.add_argument("value")
    p_nb.add_argument("--label", default="notebook name")

    p_rel = sub.add_parser("relative-page")
    p_rel.add_argument("value")
    p_rel.add_argument("--root", required=True)
    p_rel.add_argument("--label", default="page path")
    p_rel.add_argument("--reject-symlinks", action="store_true")

    p_path = sub.add_parser("scratch-path")
    p_path.add_argument("value")
    p_path.add_argument("--require-tmp", action="store_true")
    p_path.add_argument("--label", default="path")

    p_tree = sub.add_parser("library-tree")
    p_tree.add_argument("value")

    p_out = sub.add_parser("output-json")
    p_out.add_argument("value")
    p_out.add_argument("--library", required=True)
    p_out.add_argument("--input", action="append", default=[])

    p_rm = sub.add_parser("removable-scratch-dir")
    p_rm.add_argument("value")
    p_rm.add_argument("--label", default="scratch dir")

    p_dd = sub.add_parser("derived-data")
    p_dd.add_argument("value")

    p_app = sub.add_parser("app-path")
    p_app.add_argument("value")
    p_app.add_argument("--verify-executable", action="store_true")

    args = parser.parse_args(argv)
    try:
        if args.cmd == "name":
            print(validate_perf_name(args.value))
        elif args.cmd == "bundle-id":
            print(validate_bundle_id(args.value))
        elif args.cmd == "alpha":
            print(validate_alpha(args.value))
        elif args.cmd == "notebook-name":
            print(validate_notebook_name(args.value, label=args.label))
        elif args.cmd == "relative-page":
            rel, _ = validate_relative_page_path(
                args.value,
                args.root,
                label=args.label,
                reject_symlinks=args.reject_symlinks,
            )
            print(rel)
        elif args.cmd == "scratch-path":
            print(validate_scratch_path(args.value, label=args.label, require_tmp=args.require_tmp))
        elif args.cmd == "library-tree":
            print(validate_library_tree(args.value))
        elif args.cmd == "output-json":
            print(validate_output_json(args.value, args.library, args.input))
        elif args.cmd == "removable-scratch-dir":
            print(validate_removable_scratch_dir(args.value, label=args.label))
        elif args.cmd == "derived-data":
            print(validate_derived_data_dir(args.value))
        elif args.cmd == "app-path":
            print(
                validate_app_bundle_path(
                    args.value, require_verified_executable=args.verify_executable
                )
            )
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(_cli(sys.argv[1:]))
