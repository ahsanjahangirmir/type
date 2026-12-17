#!/usr/bin/env python3
"""table.py out.json [...] : print a concise summary table for live-driver results (times in ms)."""

from __future__ import annotations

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


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: table.py out.json [...]", file=sys.stderr)
        return 2

    for path in argv:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
        launch = d["launch"]
        meta = d["meta"]
        pages_map = meta.get("pages", {})
        largest = max(pages_map.values()) if pages_map else 0
        total = sum(pages_map.values()) if pages_map else 0

        print(
            f"== {os.path.basename(path)}  largest={largest} (total={total}) pages, "
            f"{meta.get('hz')} Hz, visible={meta.get('visibleAtEnd')} key={meta.get('key')} "
            f"menus={meta.get('menusFollow')} frontmost={meta.get('frontmost')} "
            f"covered={meta.get('coveredTimes')} done={meta.get('done')} window={meta.get('window')}"
        )
        print(
            "launch: "
            + ", ".join(
                f"{k} {launch[k]:.0f}"
                for k in ("appInit", "listingReady", "firstFrame", "pageShown", "settled")
                if k in launch
            )
            + f" | main busy {launch['work']['busy']:.0f}, longest {launch['work']['longest']:.0f}"
            + f" | {launch['footprint']:.0f} MB"
        )
        line("action", "n", "first p50", "first p95", "first max", "busy p50", "busy p95", "long p50", "long max", "drop", "hitch")

        for r in d["results"]:
            s = r["samples"]
            k = r["kind"]

            def g(name: str, items=None):
                src = s if items is None else items
                return [x[name] for x in src if name in x]

            seen = [x for x in s if x.get("visible", 1)]
            hidden = (
                ""
                if len(seen) == len(s)
                else f" ({len(s) - len(seen)} hidden, left out)"
                if seen
                else " (HIDDEN)"
            )
            if seen:
                s = seen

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
                        f"main busy {100 * x['busy'] / x['window']:.0f}%, {extras}"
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
                early = [
                    sum(b[2] for b in x["refreshes"] if x["firstMove"] - 9 <= b[0] < x["firstMove"] + 300)
                    for x in s
                    if x.get("refreshes") and x["settled"] > 150
                ]
                ideal = 300 / 1000 * meta.get("hz", 120)
                early_txt = f", first 300 ms {100 * q(early, 0.5) / ideal:.0f}%" if early else ""
                steps_txt = (
                    f"  per step {fmt(q([v for x in s for v in x['steps']], 0.5))}/"
                    f"{fmt(q([v for x in s for v in x['steps']], 0.95))}/"
                    f"{fmt(q([v for x in s for v in x['steps']], 1.0))}"
                    if any("steps" in x for x in s)
                    else ""
                )
                extra_txt = "".join(
                    f"  {n} {sum(g(n)) / len(g(n)):.1f}"
                    for n in ("reordered", "movedAway", "scrolled", "missed")
                    if g(n)
                )
                print(
                    f"{(r['label'] + hidden).ljust(44)} n={len(s)}  first move {m('firstMove')} "
                    f"(p95 {m('firstMove', 0.95)}, max {m('firstMove', 1.0)})  settled {m('settled')}  "
                    f"frames {sum(g('delivered')):.0f}/{sum(g('expected')):.0f} = "
                    f"{100 * sum(g('delivered')) / max(1, sum(g('expected'))):.0f}%{early_txt}  "
                    f"longest wait {m('longestWait')} (max {m('longestWait', 1.0)})  "
                    f"longest block {m('longest')} (max {m('longest', 1.0)})  busy {m('busy')}"
                    + steps_txt
                    + extra_txt
                )
            elif k == "dump":
                print(f"{r['label']}: {r['count']} views, {r['layers']} layers")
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
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
