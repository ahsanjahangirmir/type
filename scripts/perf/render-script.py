#!/usr/bin/env python3
"""Render a parameterized benchmark script JSON against a target library.

Substitutes template tokens so committed scripts never contain private notebook
or page names:
  {{SMALL_NB}}   - small notebook name (default: 'Small', or smallest notebook in library)
  {{LARGE_NB}}   - large notebook name (default: 'Large', or largest notebook in library)
  {{EXTRA_NB}}   - extra notebook name (default: 'Extra', or another notebook in library)
  {{SMALL_PAGE}} - relative path '<small>/<file>.md'
  {{LARGE_PAGE}} - relative path '<large>/<file>.md'
  {{PAGE_200KB}} - relative path '<extra>/Perf 200 KB.md'
"""

from __future__ import annotations

import argparse
import json
import os
import sys

from safety import (
    SafetyError,
    validate_notebook_name,
    validate_relative_page_path,
    validate_scratch_path,
)


def _list_notebooks(lib_dir: str) -> list[tuple[str, list[str]]]:
    books: list[tuple[str, list[str]]] = []
    if not os.path.isdir(lib_dir):
        return books
    for entry in sorted(os.listdir(lib_dir)):
        if entry.startswith("."):
            continue
        full = os.path.join(lib_dir, entry)
        if os.path.islink(full) or not os.path.isdir(full):
            continue
        pages = sorted(f for f in os.listdir(full) if f.endswith(".md"))
        books.append((entry, pages))
    return books


def _first_page(lib_dir: str, notebook: str) -> str:
    validate_notebook_name(notebook, label="notebook")
    nb_dir = os.path.join(lib_dir, notebook)
    if os.path.isdir(nb_dir) and not os.path.islink(nb_dir):
        pages = sorted(f for f in os.listdir(nb_dir) if f.endswith(".md"))
        if pages:
            return f"{notebook}/{pages[0]}"
    return f"{notebook}/Note 001.md"


def resolve_mapping(
    lib_dir: str,
    *,
    small: str | None = None,
    large: str | None = None,
    extra: str | None = None,
    page_small: str | None = None,
    page_large: str | None = None,
    page_200kb: str | None = None,
) -> dict[str, str]:
    books = _list_notebooks(lib_dir)
    by_name = {name: pages for name, pages in books}
    non_empty = [(n, p) for n, p in books if p]

    if not large:
        if "Large" in by_name:
            large = "Large"
        elif non_empty:
            large = max(non_empty, key=lambda x: len(x[1]))[0]
        else:
            large = "Large"
    large = validate_notebook_name(large, label="--large")

    if not small:
        if "Small" in by_name:
            small = "Small"
        else:
            others = [x for x in non_empty if x[0] != large]
            small = min(others, key=lambda x: len(x[1]))[0] if others else large
    small = validate_notebook_name(small, label="--small")

    if not extra:
        if "Extra" in by_name:
            extra = "Extra"
        else:
            others = [n for n, _ in books if n not in (large, small)]
            extra = others[0] if others else small
    extra = validate_notebook_name(extra, label="--extra")

    if not page_small:
        page_small = _first_page(lib_dir, small)
    page_small, _ = validate_relative_page_path(page_small, lib_dir, label="--page-small")

    if not page_large:
        page_large = _first_page(lib_dir, large)
    page_large, _ = validate_relative_page_path(page_large, lib_dir, label="--page-large")

    if not page_200kb:
        page_200kb = f"{extra}/Perf 200 KB.md"
    page_200kb, _ = validate_relative_page_path(page_200kb, lib_dir, label="--page-200kb")

    return {
        "{{SMALL_NB}}": small,
        "{{LARGE_NB}}": large,
        "{{EXTRA_NB}}": extra,
        "{{SMALL_PAGE}}": page_small,
        "{{LARGE_PAGE}}": page_large,
        "{{PAGE_200KB}}": page_200kb,
    }


def _subst(obj, mapping: dict[str, str]):
    if isinstance(obj, str):
        out = obj
        for token, val in mapping.items():
            out = out.replace(token, val)
        return out
    if isinstance(obj, list):
        return [_subst(x, mapping) for x in obj]
    if isinstance(obj, dict):
        return {k: _subst(v, mapping) for k, v in obj.items()}
    return obj


def _validate_rendered_steps(steps, lib_dir: str) -> None:
    if not isinstance(steps, list):
        raise SafetyError("Rendered benchmark script must be a JSON array of steps")
    for idx, step in enumerate(steps):
        if not isinstance(step, dict):
            raise SafetyError(f"Step {idx} must be a JSON object")
        if "page" in step and step["page"] is not None:
            validate_relative_page_path(step["page"], lib_dir, label=f"step[{idx}].page")
        for field in ("notebook", "to", "endNotebook"):
            if field in step and step[field] is not None:
                validate_notebook_name(step[field], label=f"step[{idx}].{field}")
        for list_field in ("between", "notebooks"):
            if list_field in step and step[list_field] is not None:
                if not isinstance(step[list_field], list):
                    raise SafetyError(f"step[{idx}].{list_field} must be a list")
                for nb in step[list_field]:
                    validate_notebook_name(nb, label=f"step[{idx}].{list_field}")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Render a parameterized perf script JSON.")
    parser.add_argument("template", help="Path to benchmark script JSON.")
    parser.add_argument("library_dir", help="Scratch library directory.")
    parser.add_argument("out_json", help="Destination path for rendered script JSON.")
    parser.add_argument("--small")
    parser.add_argument("--large")
    parser.add_argument("--extra")
    parser.add_argument("--page-small")
    parser.add_argument("--page-large")
    parser.add_argument("--page-200kb")
    parser.add_argument("--print-200kb", action="store_true", help="Print resolved PAGE_200KB relative path to stdout.")
    args = parser.parse_args(argv)

    try:
        lib_dir = validate_scratch_path(args.library_dir, label="library_dir", require_tmp=False)
        out_json = validate_scratch_path(args.out_json, label="rendered script", require_tmp=True)

        with open(args.template, encoding="utf-8") as fh:
            raw = json.load(fh)

        mapping = resolve_mapping(
            lib_dir,
            small=args.small,
            large=args.large,
            extra=args.extra,
            page_small=args.page_small,
            page_large=args.page_large,
            page_200kb=args.page_200kb,
        )
        rendered = _subst(raw, mapping)
        _validate_rendered_steps(rendered, lib_dir)
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2

    os.makedirs(os.path.dirname(out_json), exist_ok=True)
    with open(out_json, "w", encoding="utf-8") as fh:
        json.dump(rendered, fh, indent=2)

    if args.print_200kb:
        print(mapping["{{PAGE_200KB}}"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
