#!/usr/bin/env python3
"""
Track geometry checker for Apex Arena.

Reads every track from index.html (or a JSON file of candidate tracks) and checks:
  - minR    tightest corner radius of the centre line (px). Aim for >= 25.
  - gap     closest distance between two parts of the track that are far apart along
            the lap (px). Must be >= gapNeed = road width + 2 x 26 (track limits) + 20,
            otherwise a kart can hop between them.
  - margin  room between the outer wall and the edge of the world (px). Must be >= 0.
  - spots   places on the road or kerb where the game's shortcut rule would delete a lap
            (a jump of more than max(120, 1.6 x road width) along the lap while off the
            asphalt). Must be 0.

Uses the same Catmull-Rom spline as the game (buildSmoothTrack, 28 steps per segment).

Usage:
  python3 tools/trackcheck.py                 # check all tracks in index.html
  python3 tools/trackcheck.py candidates.json # check designs before adding them:
      [{"name": "...", "roadWidth": 82, "worldW": 2000, "worldH": 1160,
        "points": [[x, y], ...]}, ...]
Exit code 1 if any track fails.
"""
import json
import math
import re
import sys
from pathlib import Path

VIEW_W, VIEW_H = 1000, 580


def spline(cp, steps=28):  # steps = the track's smoothSteps (28 unless set)
    n = len(cp)
    out = []
    for i in range(n):
        p0, p1, p2, p3 = cp[(i - 1) % n], cp[i], cp[(i + 1) % n], cp[(i + 2) % n]
        for s in range(steps):
            t = s / steps
            t2, t3 = t * t, t * t * t

            def f(a, b, c, d):
                return 0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)

            out.append((f(p0[0], p1[0], p2[0], p3[0]), f(p0[1], p1[1], p2[1], p3[1])))
    return out


def arc_lengths(P):
    cum = [0.0]
    for i in range(1, len(P)):
        cum.append(cum[-1] + math.dist(P[i - 1], P[i]))
    return cum, cum[-1] + math.dist(P[-1], P[0])


def tightest_corners(P, k=3, count=3):
    n = len(P)
    found = []
    for i in range(n):
        a, b, c = P[i - k], P[i], P[(i + k) % n]
        cross = abs((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]))
        if cross > 1e-6:
            found.append((math.dist(a, b) * math.dist(b, c) * math.dist(c, a) / (2 * cross), b))
    found.sort()
    picked = []
    for r, p in found:
        if all(math.dist(p, q) > 40 for _, q in picked):
            picked.append((r, p))
        if len(picked) == count:
            break
    return picked


def closest_gap(P, cum, L, rw):
    best = None
    n = len(P)
    for i in range(0, n, 2):
        for j in range(i + 1, n, 2):
            d = abs(cum[i] - cum[j])
            d = min(d, L - d)
            if d > 3.5 * rw:
                g = math.dist(P[i], P[j])
                if best is None or g < best[0]:
                    best = (g, P[i], P[j])
    return best


def shortcut_spots(P, cum, L, rw, W, H, step=2):
    lim, half, thr, B = rw / 2 + 9, rw / 2, max(120, rw * 1.6), 60
    buckets = {}
    for i, (x, y) in enumerate(P):
        buckets.setdefault((int(x // B), int(y // B)), []).append(i)
    idx, dist = {}, {}
    for gy in range(int(H // step)):
        for gx in range(int(W // step)):
            x, y = gx * step, gy * step
            bx, by = int(x // B), int(y // B)
            best, bd = None, lim * lim
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for i in buckets.get((bx + dx, by + dy), ()):
                        d = (x - P[i][0]) ** 2 + (y - P[i][1]) ** 2
                        if d <= bd:
                            bd, best = d, i
            if best is not None:
                idx[(gx, gy)] = best
                dist[(gx, gy)] = math.sqrt(bd)
    bad = []
    for (gx, gy), a in idx.items():
        for k in ((gx + 1, gy), (gx, gy + 1)):
            b = idx.get(k)
            if b is None:
                continue
            j = abs(cum[a] - cum[b])
            j = min(j, L - j)
            if j > thr and (dist[k] > half or dist[(gx, gy)] > half):
                bad.append((gx * step, gy * step, round(j)))
    return bad


def check(track):
    cp = [tuple(p) for p in track["points"]]
    rw = track["roadWidth"]
    W, H = track.get("worldW", VIEW_W), track.get("worldH", VIEW_H)
    P = spline(cp, track.get("smoothSteps", 28))
    cum, L = arc_lengths(P)
    corners = tightest_corners(P)
    gap = closest_gap(P, cum, L, rw)
    xs, ys = [p[0] for p in P], [p[1] for p in P]
    margin = min(min(xs), W - max(xs), min(ys), H - max(ys)) - (rw / 2 + 38)
    spots = shortcut_spots(P, cum, L, rw, W, H)
    need = rw + 2 * 26 + 20
    ok = corners[0][0] >= 25 and gap[0] >= need and margin >= 0 and not spots
    fmt = lambda p: f"({round(p[0])},{round(p[1])})"
    print(f"{'PASS' if ok else 'FAIL'} {track['name']}  world {W}x{H}  road {rw}  length {round(L)}px")
    print(f"     corners: " + ", ".join(f"r{round(r)} at {fmt(p)}" for r, p in corners)
          + f"   gap {round(gap[0])}/{need} between {fmt(gap[1])} and {fmt(gap[2])}"
          + f"   margin {round(margin)}   shortcut spots {len(spots)}")
    return ok


def tracks_from_html(path):
    src = Path(path).read_text()
    start = src.index("const TRACKS = [")
    block = src[start:src.index("        ];", start)]
    tracks = []
    for m in re.finditer(r"\{\s*id: (\d+),.*?points: \[(.*?)\]", block, re.S):
        body = m.group(0)
        num = lambda key, d=None: (lambda r: int(r.group(1)) if r else d)(re.search(key + r": (\d+)", body))
        tracks.append({
            "name": re.search(r'name: "([^"]+)"', body).group(1),
            "roadWidth": num("roadWidth"),
            "worldW": num("worldW", VIEW_W),
            "worldH": num("worldH", VIEW_H),
            "smoothSteps": num("smoothSteps", 28),
            "points": [(float(x), float(y)) for x, y in re.findall(r"x: (-?[\d.]+), y: (-?[\d.]+)", m.group(2))],
        })
    return tracks


if __name__ == "__main__":
    arg = sys.argv[1] if len(sys.argv) > 1 else str(Path(__file__).resolve().parent.parent / "index.html")
    tracks = json.loads(Path(arg).read_text()) if arg.endswith(".json") else tracks_from_html(arg)
    results = [check(t) for t in tracks]
    sys.exit(0 if all(results) else 1)
