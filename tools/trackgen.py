#!/usr/bin/env python3
"""
Track generator for Apex Arena: describe a track as corners with radii, get game points.

A design is a closed polygon. Each corner (x, y, r) is rounded with an arc of centre-line
radius r, and the straights between corners stay straight. The game then draws a smooth
spline through the generated points, so the shape on track matches the design closely.

The start line is placed in the middle of the first edge (corner 0 -> corner 1), so make
that edge a straight, and list the corners in driving order.

Usage (from a design file, a Python list of dicts):
    from trackgen import build
    points = build([(x, y, r), ...])
"""
import math


def _unit(dx, dy):
    d = math.hypot(dx, dy)
    return dx / d, dy / d


SPACING = 45        # px between points in the game; even spacing keeps the spline smooth
SMOOTH_STEPS = 8    # spline steps per segment the game should use for these tracks (smoothSteps)


def build(corners, spacing=SPACING):
    """Return evenly spaced (x, y) points: start mid-edge 0->1, then around the loop."""
    dense = _build_dense(corners, arc_step_deg=3, straight_step=5)
    # Resample at even spacing along the closed path
    seg = [math.dist(dense[i], dense[(i + 1) % len(dense)]) for i in range(len(dense))]
    total = sum(seg)
    count = max(8, round(total / spacing))
    step = total / count
    out, i, pos, target = [], 0, 0.0, 0.0
    for k in range(count):
        target = k * step
        while pos + seg[i] < target:
            pos += seg[i]
            i += 1
        f = (target - pos) / seg[i] if seg[i] else 0
        p, q = dense[i], dense[(i + 1) % len(dense)]
        out.append((round(p[0] + (q[0] - p[0]) * f), round(p[1] + (q[1] - p[1]) * f)))
    return out


def _build_dense(corners, arc_step_deg, straight_step):
    n = len(corners)
    fillets = []  # per corner: (tangent_in, tangent_out, centre, radius, turn_sign)
    for i in range(n):
        ax, ay, _ = corners[i - 1]
        bx, by, r = corners[i]
        cx, cy, _ = corners[(i + 1) % n]
        u1 = _unit(ax - bx, ay - by)          # towards previous corner
        u2 = _unit(cx - bx, cy - by)          # towards next corner
        cos_phi = max(-1.0, min(1.0, u1[0] * u2[0] + u1[1] * u2[1]))
        phi = math.acos(cos_phi)              # interior angle between the two edges
        if phi > math.pi - 1e-6:
            fillets.append(None)              # straight through, no corner
            continue
        d = r / math.tan(phi / 2)
        len_in = math.hypot(ax - bx, ay - by)
        len_out = math.hypot(cx - bx, cy - by)
        t_in = (bx + u1[0] * d, by + u1[1] * d)
        t_out = (bx + u2[0] * d, by + u2[1] * d)
        bis = _unit(u1[0] + u2[0], u1[1] + u2[1])
        centre = (bx + bis[0] * r / math.sin(phi / 2), by + bis[1] * r / math.sin(phi / 2))
        fillets.append((t_in, t_out, centre, r, d, len_in, len_out))

    # Corners must not overlap on any edge
    for i in range(n):
        f, g = fillets[i], fillets[(i + 1) % n]
        if f is None or g is None:
            continue
        edge = math.hypot(corners[(i + 1) % n][0] - corners[i][0], corners[(i + 1) % n][1] - corners[i][1])
        if f[4] + g[4] > edge + 1e-6:
            raise ValueError(f"corners {i} and {(i + 1) % n} overlap: radii too big for edge length {edge:.0f}")

    pts = []

    def arc_points(f):
        t_in, t_out, c, r = f[0], f[1], f[2], f[3]
        a0 = math.atan2(t_in[1] - c[1], t_in[0] - c[0])
        a1 = math.atan2(t_out[1] - c[1], t_out[0] - c[0])
        da = a1 - a0
        while da > math.pi:
            da -= 2 * math.pi
        while da < -math.pi:
            da += 2 * math.pi
        steps = max(2, int(math.ceil(abs(math.degrees(da)) / arc_step_deg)))
        return [(c[0] + r * math.cos(a0 + da * k / steps), c[1] + r * math.sin(a0 + da * k / steps)) for k in range(steps + 1)]

    def straight_points(p, q, include_end):
        L = math.dist(p, q)
        steps = max(1, int(math.ceil(L / straight_step)))
        rng = range(1, steps + 1) if include_end else range(1, steps)
        return [(p[0] + (q[0] - p[0]) * k / steps, p[1] + (q[1] - p[1]) * k / steps) for k in rng]

    def corner_out(i):
        f = fillets[i]
        return f[1] if f else corners[i][:2]

    def corner_in(i):
        f = fillets[i]
        return f[0] if f else corners[i][:2]

    # Start in the middle of edge 0 -> 1
    s = corner_out(0)
    e = corner_in(1)
    mid = ((s[0] + e[0]) / 2, (s[1] + e[1]) / 2)
    pts.append(mid)
    pts += straight_points(mid, e, True)
    for k in range(1, n + 1):
        i = k % n
        f = fillets[i]
        if f:
            pts += arc_points(f)[1:] if math.dist(pts[-1], f[0]) < 1e-6 else arc_points(f)
        nxt = (i + 1) % n
        if k == n:
            # back to the start point along edge 0 -> 1
            pts += straight_points(corner_out(0), mid, False)
            break
        pts += straight_points(corner_out(i), corner_in(nxt), True)

    clean = []
    for p in pts:
        if not clean or math.dist(clean[-1], p) > 0.5:
            clean.append(p)
    if math.dist(clean[-1], clean[0]) < 0.5:
        clean.pop()
    return clean
