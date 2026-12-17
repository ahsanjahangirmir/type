#!/usr/bin/env python3
"""Generate a synthetic Type library or scale an existing scratch library copy.

Modes:
  1. Synthetic (default, no --source):
     Creates a self-contained scratch library with generic notebooks (`Small`,
     `Large`, `Extra`), varied headings/lists/code/links, and a 200 KB page so
     anyone can run benchmarks without private user data.
  2. Scale (--source <dir>):
     Copies non-target notebooks from a read-only scratch copy and scales
     `--notebook` to `--count` pages by duplicating pages with ` v2`, ` v3`, ...
     suffixes and staggered modification times.

Safety:
  Refuses ~/Documents, /Users/ajm/Code/type, and any non-temp destination.
"""

from __future__ import annotations

import argparse
import os
import random
import re
import shutil
import subprocess
import sys
import time

from safety import SafetyError, validate_scratch_path


TOPICS = [
    "Architecture",
    "Scheduling",
    "Caching",
    "Typography",
    "Rendering",
    "Networking",
    "Testing",
    "Storage",
    "Indexing",
    "Accessibility",
    "Layout",
    "Animation",
    "Concurrency",
    "Diagnostics",
    "Workflow",
    "Migration",
]

PARAGRAPHS = [
    "A steady pipeline keeps latency predictable when notebooks grow past a few hundred entries and the reader moves quickly between pages.",
    "Short headings break long documents into scannable sections while keeping the outline rail lightweight and easy to jump across.",
    "Manual page ordering, pins, and Finder colour tags let the sidebar reflect active projects without changing the underlying Markdown files on disk.",
    "Keeping formatting local to the edited paragraph avoids unnecessary relayout passes during fast prose typing on longer drafts.",
    "Measuring frame delivery in a real window captures main-thread stalls, compositor waits, and scroll responsiveness under realistic load.",
]


def _make_markdown_page(title: str, rng: random.Random, sections: int, link_targets: list[str]) -> str:
    lines = [f"# {title}", ""]
    lines.append(rng.choice(PARAGRAPHS))
    lines.append("")
    for s in range(sections):
        topic = rng.choice(TOPICS)
        lines.append(f"## {topic} Notes {s + 1}")
        lines.append("")
        for _ in range(rng.randint(1, 3)):
            p = rng.choice(PARAGRAPHS)
            if link_targets and rng.random() < 0.25:
                target = rng.choice(link_targets)
                p += f" See [[{target}]] for related context."
            lines.append(p)
            lines.append("")
        if rng.random() < 0.5:
            for item in range(1, rng.randint(3, 6)):
                lines.append(f"- Step {item}: verify {rng.choice(TOPICS).lower()} behaviour and record timings.")
            lines.append("")
        if rng.random() < 0.25:
            lines.append("```swift")
            lines.append("struct SampleMetric { let elapsedMs: Double; let frames: Int }")
            lines.append("```")
            lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def write_200kb_page(path: str, title: str = "Perf 200 KB", target_bytes: int = 200_000) -> int:
    """Create a deterministic ~200 KB Markdown document suitable for typing benchmarks."""
    chunks = [f"# {title}\n"]
    size = len(chunks[0].encode("utf-8"))
    section = 1
    while size < target_bytes:
        topic = TOPICS[(section - 1) % len(TOPICS)]
        body = [
            f"\n## Section {section:03d}: {topic}\n",
            PARAGRAPHS[(section - 1) % len(PARAGRAPHS)] + "\n",
            PARAGRAPHS[section % len(PARAGRAPHS)] + "\n",
            f"- Item {section}.1: measure steady-state typing latency and main-thread work.\n",
            f"- Item {section}.2: keep incremental layout bounded regardless of total length.\n",
            f"- Item {section}.3: confirm outline headings stay accurate across edits.\n",
        ]
        block = "\n".join(body)
        chunks.append(block)
        size += len(block.encode("utf-8"))
        section += 1
    text = "".join(chunks)
    if len(text) > target_bytes:
        text = text[:target_bytes].rstrip() + "\n"
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
    return len(text.encode("utf-8"))


def generate_synthetic(
    dst: str,
    *,
    count: int,
    small_count: int,
    large_name: str,
    small_name: str,
    extra_name: str,
    seed: int,
) -> dict[str, int]:
    if os.path.exists(dst):
        shutil.rmtree(dst)
    os.makedirs(dst, exist_ok=True)

    rng = random.Random(seed)
    now = time.time()

    small_dir = os.path.join(dst, small_name)
    large_dir = os.path.join(dst, large_name)
    extra_dir = os.path.join(dst, extra_name)
    for d in (small_dir, large_dir, extra_dir):
        os.makedirs(d, exist_ok=True)

    small_titles = [f"Note {i:03d} - {TOPICS[(i - 1) % len(TOPICS)]}" for i in range(1, small_count + 1)]
    for idx, title in enumerate(small_titles):
        path = os.path.join(small_dir, f"{title}.md")
        content = _make_markdown_page(title, rng, sections=rng.randint(2, 5), link_targets=small_titles[:5])
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(content)
        mtime = now - 3600 * idx
        os.utime(path, (mtime, mtime))

    large_titles = [
        f"Page {i:04d} - {TOPICS[(i - 1) % len(TOPICS)]}" for i in range(1, count + 1)
    ]
    for idx, title in enumerate(large_titles):
        path = os.path.join(large_dir, f"{title}.md")
        sections = 18 if idx == 1 else rng.randint(2, 6)
        content = _make_markdown_page(title, rng, sections=sections, link_targets=large_titles[:10])
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(content)
        mtime = now - 3600 * idx
        os.utime(path, (mtime, mtime))

    for idx in range(1, 6):
        title = f"Reference {idx:02d}"
        path = os.path.join(extra_dir, f"{title}.md")
        content = _make_markdown_page(title, rng, sections=3, link_targets=[])
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(content)
        mtime = now - 3600 * idx
        os.utime(path, (mtime, mtime))

    write_200kb_page(os.path.join(extra_dir, "Perf 200 KB.md"))

    return {
        small_name: len([f for f in os.listdir(small_dir) if f.endswith(".md")]),
        large_name: len([f for f in os.listdir(large_dir) if f.endswith(".md")]),
        extra_name: len([f for f in os.listdir(extra_dir) if f.endswith(".md")]),
    }


def scale_library(src: str, dst: str, *, notebook: str, count: int) -> dict[str, int]:
    src_nb = os.path.join(src, notebook)
    if not os.path.isdir(src_nb):
        raise FileNotFoundError(f"Notebook {notebook!r} not found under {src!r}")

    if os.path.exists(dst):
        shutil.rmtree(dst)
    os.makedirs(dst, exist_ok=True)

    counts: dict[str, int] = {}
    for entry in sorted(os.listdir(src)):
        full = os.path.join(src, entry)
        if entry == notebook or not os.path.isdir(full):
            continue
        target = os.path.join(dst, entry)
        subprocess.check_call(["cp", "-Rc", full, target])
        counts[entry] = len([f for f in os.listdir(target) if f.endswith(".md")])

    out_nb = os.path.join(dst, notebook)
    os.makedirs(out_nb, exist_ok=True)
    files = sorted(f for f in os.listdir(src_nb) if f.endswith(".md"))
    if not files:
        raise ValueError(f"Notebook {notebook!r} has no .md files to scale")

    now = time.time()
    for i in range(count):
        fname = files[i % len(files)]
        round_idx = i // len(files)
        with open(os.path.join(src_nb, fname), encoding="utf-8") as fh:
            text = fh.read()
        stem = fname[:-3]
        if round_idx:
            stem += f" v{round_idx + 1}"
            text = re.sub(
                r"(?m)^(# .*)$",
                lambda m: m.group(1) + f" v{round_idx + 1}",
                text,
                count=1,
            )
        out_path = os.path.join(out_nb, stem + ".md")
        with open(out_path, "w", encoding="utf-8") as fh:
            fh.write(text)
        mtime = now - 3600 * i
        os.utime(out_path, (mtime, mtime))

    counts[notebook] = len([f for f in os.listdir(out_nb) if f.endswith(".md")])
    return counts


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Create synthetic or scaled scratch Type libraries.")
    parser.add_argument("--dst", required=True, help="Destination scratch library directory (must be under /tmp or $TMPDIR).")
    parser.add_argument("--source", help="Optional read-only scratch library to copy and scale.")
    parser.add_argument("--notebook", default="Large", help="Notebook name to scale when --source is set.")
    parser.add_argument("--count", type=int, default=219, help="Target page count for the large/scaled notebook (default: 219).")
    parser.add_argument("--small-count", type=int, default=20, help="Page count for the small synthetic notebook (default: 20).")
    parser.add_argument("--large-name", default="Large", help="Large notebook name in synthetic mode (default: Large).")
    parser.add_argument("--small-name", default="Small", help="Small notebook name in synthetic mode (default: Small).")
    parser.add_argument("--extra-name", default="Extra", help="Extra notebook name holding Perf 200 KB.md (default: Extra).")
    parser.add_argument("--seed", type=int, default=1, help="Random seed for synthetic mode (default: 1).")
    args = parser.parse_args(argv)

    try:
        dst = validate_scratch_path(args.dst, label="destination library", require_tmp=True)
        src = (
            validate_scratch_path(args.source, label="source library", require_tmp=False)
            if args.source
            else None
        )
    except SafetyError as exc:
        print(f"SAFETY REFUSAL: {exc}", file=sys.stderr)
        return 2

    if src:
        counts = scale_library(src, dst, notebook=args.notebook, count=args.count)
    else:
        counts = generate_synthetic(
            dst,
            count=args.count,
            small_count=args.small_count,
            large_name=args.large_name,
            small_name=args.small_name,
            extra_name=args.extra_name,
            seed=args.seed,
        )

    summary = ", ".join(f"{k}={v}" for k, v in sorted(counts.items()))
    print(f"{dst} ({summary})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
