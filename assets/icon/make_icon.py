"""Draws bismuth's icon, assets/favicon.svg: three slabs of hopper bismuth seen from above, each a
diamond whose band curls inward in a square spiral and ends in a hook at its centre. The largest sits
at the apex of a downward-opening triangle, over two smaller slabs, one the mirror image of the
other. Drawn the way Sulfur's mark is: three flat tones of one purple (the ribbon's runs alternate
light and mid so each turn reads as a fold, the deep tone is the floor and the slab's edge), a soft
shadow wherever a band folds over the one below, rounded corners, a faint white sheen over the whole
and a drop shadow, on nothing. Each slab's seed sets how its channel widths wander.

    python assets/icon/make_icon.py assets/favicon.svg

icon.png (512), icon.ico (16 to 256) and icon.icns beside this script are rendered from that SVG.
"""
import colorsys
import sys

U = 9  # the slab is U x U units; the band is one unit wide with a one-unit channel between turns

import random


def spiral(rng, w, h):
    """The band's strips, outermost first: a square spiral whose band and channel widths wander a
    little turn to turn, as a hopper crystal's do. Each strip reaches back over the one before it."""
    l, t, r, b = 0.0, 0.0, w, h
    strips, prev = [], None
    width = 1.12
    bw = width  # one width throughout, so every fold is a true 45-degree mitre
    for k in range(40):
        side = k % 4
        gap = rng.uniform(0.85, 1.15) * width
        # a run needs room for itself and a channel beside it; when there is none, the spiral ends
        if (b - t if side in (0, 2) else r - l) < bw * 1.6:
            return hook(strips, side, bw)
        if side == 0:    # top, rightward
            x0 = prev if prev is not None else l
            rect, prev = (x0, t, r - x0, bw), t
            t += bw + gap
        elif side == 1:  # right, downward
            rect, prev = (r - bw, prev, bw, b - prev), r
            r -= bw + gap
        elif side == 2:  # bottom, leftward
            rect, prev = (l, b - bw, prev - l, bw), b
            b -= bw + gap
        else:            # left, upward
            rect, prev = (l, t, bw, prev - t), l
            l += bw + gap
        strips.append((rect, side, (l, t, r, b)))
    return hook(strips, (k + 1) % 4, bw)


def hook(strips, side, bw):
    """Ends the spiral: the last run is cut short so the final turn, a hook, runs down the middle
    of the channel that is left, with an even gap on either side of it and at its tip."""
    last = {}
    for (x, y, w, h), sd, _ in strips:
        last[sd] = (x, y, w, h)
    top_in = last[0][1] + last[0][3]
    bot_in = last[2][1]
    left_in = last[3][0] + last[3][2]
    right_in = last[1][0]
    (x, y, w, h), lsd, box = strips[-1]
    if side in (0, 2):
        g = (bot_in - top_in - bw) / 2
        c = (top_in + bot_in) / 2
    else:
        g = (right_in - left_in - bw) / 2
        c = (left_in + right_in) / 2
    if g < 0.3 * bw:
        return strips
    if side == 0:    # last ran up; the hook runs right along the middle
        lr = (x, c - bw / 2, w, y + h - (c - bw / 2))
        hk = (x, c - bw / 2, right_in - g - x, bw)
    elif side == 1:  # last ran right; the hook runs down
        lr = (x, y, c + bw / 2 - x, h)
        hk = (c - bw / 2, y, bw, bot_in - g - y)
    elif side == 2:  # last ran down; the hook runs left
        lr = (x, y, w, c + bw / 2 - y)
        hk = (left_in + g, c - bw / 2, x + w - (left_in + g), bw)
    else:            # last ran left; the hook runs up
        lr = (c - bw / 2, y, x + w - (c - bw / 2), h)
        hk = (c - bw / 2, top_in + g, bw, y + h - (top_in + g))
    if max(hk[2], hk[3]) < 1.5 * bw:
        return strips
    return strips[:-1] + [(lr, lsd, box), (hk, side, box)]


def edges(strip):
    """A strip's outer and inner edge lines (the coordinate they hold) and its run's start and end."""
    (x, y, w, h), side, _ = strip
    return {
        0: ("y", y, y + h, x, x + w),
        1: ("x", x + w, x, y, y + h),
        2: ("y", y + h, y, x + w, x),
        3: ("x", x, x + w, y + h, y),
    }[side]


def pts(ps):
    return " ".join(f"{x:.3f},{y:.3f}" for x, y in ps)


def pt(axis, held, along):
    return (along, held) if axis == "y" else (held, along)


def ribbon(strips):
    """The spiral as one ribbon folded at every turn: one quad per run, mitred into the next at the
    corner, square at both free ends."""
    quads = []
    for k, s in enumerate(strips):
        axis, out_c, in_c, a0, a1 = edges(s)
        if k == 0:
            so, si = pt(axis, out_c, a0), pt(axis, in_c, a0)
        else:
            pax, pout, pin, _, _ = edges(strips[k - 1])
            # the previous run holds the other axis: its edges give this run's start along it
            so, si = pt(axis, out_c, pout), pt(axis, in_c, pin)
        if k == len(strips) - 1:
            eo, ei = pt(axis, out_c, a1), pt(axis, in_c, a1)
        else:
            nax, nout, nin, _, _ = edges(strips[k + 1])
            eo, ei = pt(axis, out_c, nout), pt(axis, in_c, nin)
        quads.append([so, eo, ei, si])
    return quads


def hsl(h, s, l):
    r, g, b = colorsys.hls_to_rgb((h % 360) / 360, l / 100, s / 100)
    return f"#{round(r*255):02x}{round(g*255):02x}{round(b*255):02x}"


# Three tones of one purple, each with the faint top-to-bottom shift Sulfur's tones have: the ribbon's
# runs alternate light and mid so every turn reads as a fold, and the deep tone is the channel floor
# and the slab's edge.
LIGHT = (hsl(265, 82, 80), hsl(268, 76, 75))
MID = (hsl(267, 60, 62), hsl(270, 56, 57))
DEEP = (hsl(271, 50, 36), hsl(274, 52, 31))


def band_tone(t, side, rng):
    return LIGHT if side in (0, 2) else MID


FLOOR = DEEP


def floor_tone(t):
    return DEEP


EDGE = hsl(273, 52, 28)  # the slab's thickness: the deep tone in its own shadow

defs = [
    '<filter id="soft" filterUnits="userSpaceOnUse" x="-200" y="-200" width="1424" height="1424"><feGaussianBlur stdDeviation="9"/></filter>',
    '<filter id="softer" filterUnits="userSpaceOnUse" x="-200" y="-200" width="1424" height="1424"><feGaussianBlur stdDeviation="20"/></filter>',
    '<filter id="drop" filterUnits="userSpaceOnUse" x="-200" y="-200" width="1424" height="1424">'
    '<feDropShadow dx="0" dy="16" stdDeviation="22" flood-color="#1e0a3c" flood-opacity="0.28"/></filter>',
]
def rect(x, y, w, h, attrs="", rx=0.16):
    return f'<rect x="{x:.3f}" y="{y:.3f}" width="{w:.3f}" height="{h:.3f}" rx="{rx}"{attrs}/>'


SHADE = "#1a0533"
grads = [0]


def grad(a, b):
    grads[0] += 1
    defs.append(f'<linearGradient id="g{grads[0]}" x1="0" y1="0" x2="1" y2="1">'
                f'<stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>')
    return f"url(#g{grads[0]})"


class Slab:
    def __init__(self, cx, cy, size, seed, aspect=1.0, tilt=0.0, mirror=False):
        self.cx, self.cy, self.size, self.mirror, self.tilt = cx, cy, size, mirror, tilt
        self.rng = random.Random(seed)
        self.w, self.h = U * aspect, U
        self.strips = spiral(self.rng, self.w, self.h)

    def t(self):
        """Local units to the page: centred, turned about 45 degrees into a diamond, `size` across."""
        s = self.size / ((self.w ** 2 + self.h ** 2) ** 0.5)
        m = " scale(-1,1)" if self.mirror else ""
        return f"translate({self.cx},{self.cy}) rotate({45 + self.tilt}){m} scale({s:.4f}) translate({-self.w/2:.3f},{-self.h/2:.3f})"

    def slab(self, attrs=""):
        return rect(0, 0, self.w, self.h, f' transform="{self.t()}"{attrs}', rx=0.32)

    def draw(self, sid):
        defs.append(f'<clipPath id="clip{sid}">{self.slab()}</clipPath>')
        out = [
            f'<g transform="translate(0,{self.size*0.03:.1f})">{self.slab(f" fill=\"{EDGE}\"")}</g>',
            self.slab(f' fill="{grad(*FLOOR)}"'),
            f'<g clip-path="url(#clip{sid})">',
        ]
        off = self.size * 0.022
        T = self.t()
        n = len(self.strips)
        tones = [band_tone(k / max(n - 1, 1), s[1], self.rng) for k, s in enumerate(self.strips)]
        # the channel steps down turn by turn: each terrace a shade darker, softly shadowed below the step
        for k, (_, _, (l, t, r, b)) in enumerate(self.strips):
            if k % 4 != 3 or r - l <= 0 or b - t <= 0:
                continue
            depth = (k + 1) / n
            pid = f"p{sid}_{k}"
            defs.append(f'<clipPath id="{pid}">{rect(l, t, r - l, b - t, f" transform=\"{T}\"", rx=0)}</clipPath>')
            out.append(rect(l, t, r - l, b - t, f' transform="{T}" fill="{grad(*floor_tone(depth))}"', rx=0))
            frame = (f'<path transform="{T}" fill-rule="evenodd" fill="{SHADE}" '
                     f'd="M-20,-20H40V40H-20Z M{l:.3f},{t:.3f}V{b:.3f}H{r:.3f}V{t:.3f}Z"/>')
            out.append(f'<g clip-path="url(#{pid})"><g filter="url(#soft)" transform="translate(0,{off*0.6:.1f})" opacity="0.22">{frame}</g></g>')
        # the ribbon, deepest run first; each run shades the one it folds over, then covers it
        for k, q in reversed(list(enumerate(ribbon(self.strips)))):
            out.append(f'<g filter="url(#soft)" transform="translate(0,{off:.1f})" opacity="0.32">'
                       f'<polygon points="{pts(q)}" transform="{T}" fill="{SHADE}"/></g>')
            out.append(f'<polygon points="{pts(q)}" transform="{T}" fill="{grad(*tones[k])}"/>')
        out.append("</g>")
        return out


big = Slab(512, 420, 580, seed=11, aspect=1.04)
# the two small slabs are one crystal and its mirror image
smalls = [Slab(512 - 230, 660, 404, seed=5, aspect=0.96),
          Slab(512 + 230, 660, 404, seed=5, aspect=0.96, mirror=True)]

body = []
for i, sm in enumerate(smalls):
    body += sm.draw(f"s{i}")
# the large slab passes over the small ones: a soft shadow on them where it does
defs.append('<clipPath id="smalls">' + "".join(s.slab() for s in smalls) + "</clipPath>")
body.append(f'<g clip-path="url(#smalls)"><g filter="url(#softer)" transform="translate(0,18)" opacity="0.5">'
            f'{big.slab(f" fill=\"{SHADE}\"")}</g></g>')
body += big.draw("b")

defs.append('<mask id="all" maskUnits="userSpaceOnUse" x="-100" y="-100" width="1224" height="1224">'
            + "".join(s.slab(' fill="#fff"') for s in smalls + [big]) + "</mask>")
defs.append('<linearGradient id="sheen" gradientUnits="userSpaceOnUse" x1="0" y1="120" x2="0" y2="860">'
            '<stop offset="0" stop-color="#fff" stop-opacity="1"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>')

nl = "\n    "
svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <!-- Bismuth's mark: three slabs of hopper bismuth seen from above, each band curling inward in a
       square spiral; the largest over two smaller copies of itself. Generated by assets/icon/make_icon.py -->
  <defs>
    {nl.join(defs)}
  </defs>
  <g style="isolation:isolate" filter="url(#drop)">
    {nl.join(body)}
    <rect x="0" y="0" width="1024" height="1024" fill="url(#sheen)" opacity="0.14" mask="url(#all)" style="mix-blend-mode:overlay"/>
  </g>
</svg>
'''
open(sys.argv[1] if len(sys.argv) > 1 else "bismuth.svg", "w").write(svg)
