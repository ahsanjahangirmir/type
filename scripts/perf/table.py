#!/usr/bin/env python3
"""table.py [--allow-incomplete] out.json [...] : print a concise summary table for live-driver results (times in ms)."""

from __future__ import annotations

import argparse
import json
import os
import sys


def q(values: list[float], p: float) -> float:
    s = sorted(values)
    if not s:
        return float("nan")
    i = (len(s) - 1) * p
    a = int(i)
    b = min(a + 1, len(s) - 1)
    return s[a] + (s[b] - s[a]) * (i - a)


def line(*cols) -> None:
    widths = (38, 4, 9, 9, 9, 9, 9, 9, 9, 7, 8)
    print(
        "  ".join(
            str(x).rjust(w) if i else str(x).ljust(w)
            for i, (x, w) in enumerate(zip(cols, widths))
        )
    )


def fmt(x: float) -> str:
    return f"{x:.1f}"


def compute_first_300ms_pct(sample: dict, hz: float) -> float | None:
    refs = sample.get("refreshes")
    if not refs or sample.get("settled", 0) <= 150:
        return None
    hz_val = float(hz or 120.0)
    if hz_val <= 0:
        return None
    period_ms = 1000.0 / hz_val
    ideal = max(1, round(0.300 * hz_val))
    fm = float(sample["firstMove"])

    # Prefer the first moving bucket at/overlapping firstMove; fallback to the bucket containing firstMove.
    start_idx = next(
        (idx for idx, b in enumerate(refs) if b[2] > 0 and b[0] + period_ms > fm - 1e-3),
        None,
    )
    if start_idx is None:
        start_idx = next(
            (idx for idx, b in enumerate(refs) if b[0] + period_ms > fm + 1e-6),
            None,
        )
    if start_idx is None:
        return None

    start_b0 = float(refs[start_idx][0])
    # Select exactly `ideal` intervals (300 ms). Subtract half a period so rounded timestamps
    # never admit a 37th bucket at 120 Hz.
    cutoff = start_b0 + 300.0 - 0.5 * period_ms
    moved = sum(1 for b in refs[start_idx:] if float(b[0]) < cutoff and b[2] > 0)
    return min(ideal, moved) / ideal * 100.0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Summarize and validate Type live-driver measurement JSON."
    )
    parser.add_argument(
        "--allow-incomplete",
        action="store_true",
        help="Do not fail non-zero when a run is incomplete or partially obscured (debugging only).",
    )
    parser.add_argument("paths", nargs="+", help="Measurement JSON file(s).")
    args = parser.parse_args(argv)

    all_issues: list[str] = []

    for path in args.paths:
        issues: list[str] = []
        try:
            with open(path, encoding="utf-8") as fh:
                d = json.load(fh)
        except Exception as exc:
            print(f"INVALID MEASUREMENT ({path}): failed to parse JSON: {exc}", file=sys.stderr)
            all_issues.append(f"{path}: malformed JSON")
            continue

        if not isinstance(d, dict) or not isinstance(d.get("meta"), dict) or not isinstance(d.get("launch"), dict) or not isinstance(d.get("results"), list):
            print(f"INVALID MEASUREMENT ({path}): missing required top-level keys (meta/launch/results)", file=sys.stderr)
            all_issues.append(f"{path}: missing top-level keys")
            continue

        launch = d["launch"]
        meta = d["meta"]
        pages_map = meta.get("pages", {})
        largest = max(pages_map.values()) if pages_map else 0
        total = sum(pages_map.values()) if pages_map else 0

        if meta.get("done") is not True:
            issues.append(f"done={meta.get('done')!r} (expected True)")
        if meta.get("visibleAtEnd") is not True:
            issues.append(f"visibleAtEnd={meta.get('visibleAtEnd')!r} (expected True)")
        covered = meta.get("coveredTimes")
        if isinstance(covered, bool) or not isinstance(covered, (int, float)) or covered != 0:
            issues.append(f"coveredTimes={covered!r} (expected 0)")

        if not d["results"]:
            issues.append("no results were recorded")

        print(
            f"== {os.path.basename(path)}  largest={largest} (total={total}) pages, "
            f"{meta.get('hz')} Hz, visible={meta.get('visibleAtEnd')} key={meta.get('key')} "
            f"menus={meta.get('menusFollow')} frontmost={meta.get('frontmost')} "
            f"covered={meta.get('coveredTimes')} done={meta.get('done')} window={meta.get('window')}"
        )
        work_meta = launch.get("work", {})
        print(
            "launch: "
            + ", ".join(
                f"{k} {launch[k]:.0f}"
                for k in ("appInit", "listingReady", "firstFrame", "pageShown", "settled")
                if k in launch
            )
            + f" | main busy {work_meta.get('busy', 0):.0f}, longest {work_meta.get('longest', 0):.0f}"
            + f" | {launch.get('footprint', 0):.0f} MB"
        )
        line("action", "n", "first p50", "first p95", "first max", "busy p50", "busy p95", "long p50", "long max", "drop", "hitch")

        hz = float(meta.get("hz", 120) or 120)

        for r in d["results"]:
            raw_samples = r.get("samples", [])
            k = r["kind"]

            if k in ("dump", "footprint"):
                if k == "dump":
                    print(f"{r['label']}: {r['count']} views, {r['layers']} layers")
                continue

            seen = [x for x in raw_samples if x.get("visible") == 1]
            hidden_count = len(raw_samples) - len(seen)
            if hidden_count > 0:
                issues.append(f"step {r['label']!r} had {hidden_count}/{len(raw_samples)} obscured/hidden sample(s)")

            if not raw_samples:
                issues.append(f"step {r['label']!r} produced 0 samples")
                print(f"{r['label']} (INVALID: 0 samples)")
                continue

            if not seen:
                # Never fall back to obscured/hidden samples.
                print(f"{r['label']} (INVALID: 0/{len(raw_samples)} visible samples)")
                continue

            s = seen
            hidden = "" if hidden_count == 0 else f" ({hidden_count} hidden, left out)"

            def g(name: str, items=None):
                src = s if items is None else items
                return [x[name] for x in src if name in x]

            names = sorted(
                {n for x in s for n in x.get("counts", {})}
                | {n[2:] for x in s for n in x if n.startswith("n:")}
            )
            tally = (
                "    ↑ runs per action: "
                + ", ".join(
                    f"{n} {sum(x.get('counts', {}).get(n, x.get('n:' + n, 0)) for x in s) / len(s):.0f}"
                    for n in names
                )
                if names
                else ""
            )

            if k == "action":
                line(
                    r["label"] + hidden,
                    len(s),
                    fmt(q(g("first"), 0.5)),
                    fmt(q(g("first"), 0.95)),
                    fmt(q(g("first"), 1.0)),
                    fmt(q(g("busy"), 0.5)),
                    fmt(q(g("busy"), 0.95)),
                    fmt(q(g("longest"), 0.5)),
                    fmt(q(g("longest"), 1.0)),
                    fmt(sum(g("dropped")) / max(1, len(s))),
                    fmt(q(g("hitch"), 0.5)),
                )
            elif k == "stream":
                for x in s:
                    lat, work = x["latency"], x["work"]
                    line(
                        r["label"] + hidden,
                        len(lat),
                        fmt(q(lat, 0.5)),
                        fmt(q(lat, 0.95)),
                        fmt(q(lat, 1.0)),
                        fmt(q(work, 0.5)),
                        fmt(q(work, 0.95)),
                        fmt(q(work, 1.0)),
                        fmt(x["longest"]),
                        int(x["dropped"]),
                        fmt(x["hitch"]),
                    )
                    extras = ", ".join(
                        f"{n} {x[n]}"
                        for n in ("realKeys", "endedAt", "hits", "typed", "bytes")
                        if n in x
                    )
                    print(
                        f"    ↑ latency due→frame, work per key; catch-up {x['catchUp']:.0f} ms, "
                        f"main busy {100 * x['busy'] / max(1e-6, x['window']):.0f}%, {extras}"
                    )
            elif k == "flick":
                fw = [v for x in s for v in x["frameWork"]]
                frames, drop = sum(g("frames")), sum(g("dropped"))
                line(
                    r["label"] + hidden,
                    len(s),
                    fmt(q(fw, 0.5)),
                    fmt(q(fw, 0.95)),
                    fmt(q(fw, 1.0)),
                    fmt(sum(g("busy")) / max(1, len(s))),
                    "",
                    fmt(q(g("longest"), 0.5)),
                    fmt(q(g("longest"), 1.0)),
                    int(drop),
                    fmt(sum(g("hitch"))),
                )
                print(
                    f"    ↑ main work per frame; {int(frames)} frames shown, {int(drop)} dropped "
                    f"({100 * drop / max(1, frames + drop):.0f}%), "
                    f"{sum(g('distance')) / max(1, sum(g('window')) / 1000):.0f} pt/s"
                )
            elif k == "motion":
                m = lambda name, p=0.5: fmt(q(g(name), p))
                early_pcts = [
                    pct
                    for x in s
                    if (pct := compute_first_300ms_pct(x, hz)) is not None
                ]
                early_txt = f", first 300 ms {q(early_pcts, 0.5):.0f}%" if early_pcts else ""
                steps_txt = (
                    f"  per step {fmt(q([v for x in s for v in x['steps']], 0.5))}/"
                    f"{fmt(q([v for x in s for v in x['steps']], 0.95))}/"
                    f"{fmt(q([v for x in s for v in x['steps']], 1.0))}"
                    if any("steps" in x for x in s)
                    else ""
                )
                delivered = sum(min(x["delivered"], x["expected"]) for x in s)
                expected = sum(g("expected"))
                extra_txt = "".join(
                    f"  {n} {sum(g(n)) / len(g(n)):.1f}"
                    for n in ("reordered", "movedAway", "scrolled", "missed")
                    if g(n)
                )
                print(
                    f"{(r['label'] + hidden).ljust(44)} n={len(s)}  first move {m('firstMove')} "
                    f"(p95 {m('firstMove', 0.95)}, max {m('firstMove', 1.0)})  settled {m('settled')}  "
                    f"frames {delivered:.0f}/{expected:.0f} = "
                    f"{100 * delivered / max(1, expected):.0f}%{early_txt}  "
                    f"longest wait {m('longestWait')} (max {m('longestWait', 1.0)})  "
                    f"longest block {m('longest')} (max {m('longest', 1.0)})  busy {m('busy')}"
                    + steps_txt
                    + extra_txt
                )
            elif k == "session":
                x = s[0]
                print(
                    f"{r['label']}: {x['tally']} footprints {[round(v) for v in x['footprints']]} "
                    f"busy {x['busy']:.0f} over100 {x['over100']:.0f} dropped {x['dropped']:.0f}"
                )
            elif k == "idle":
                x = s[0]
                print(f"{r['label']}: main busy {x['busy']:.1f} ms, process cpu {x['process']:.1f} ms")
            if tally:
                print(tally)

        print("footprint: " + ", ".join(f"{r['label']} {r['footprint']:.0f}" for r in d["results"]))

        if issues:
            for issue in issues:
                print(f"INVALID MEASUREMENT ({os.path.basename(path)}): {issue}", file=sys.stderr)
                all_issues.append(f"{path}: {issue}")

    if all_issues and not args.allow_incomplete:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
