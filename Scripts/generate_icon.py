#!/usr/bin/env python3
"""Generate the 1024x1024 AppIcon PNG using only the Python standard library.

Design (v1.1.0): an immersive-lyrics / sound-wave motif — seven glowing
vertical lyric-wave bars (teal -> violet -> pink -> amber) over a deep
indigo-violet-magenta gradient with soft glow orbs and a faint vinyl ring.
No text; the motif sits well inside the iOS rounded-corner safe area.
Shapes are anti-aliased analytically via signed-distance coverage.
Generating the icon in CI keeps binary files out of the repository.
"""
import math
import os
import struct
import zlib
from array import array

SIZE = 1024
OUT = os.path.join(
    os.path.dirname(os.path.abspath(__file__)),
    "..",
    "FoliaPlayer",
    "FoliaPlayer",
    "Assets.xcassets",
    "AppIcon.appiconset",
    "AppIcon1024.png",
)


def chunk(tag, data):
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def lerp(a, b, t):
    return a + (b - a) * t


def lerp_color(c1, c2, t):
    return (lerp(c1[0], c2[0], t), lerp(c1[1], c2[1], t), lerp(c1[2], c2[2], t))


def gradient_stops(stops, t):
    """stops: list of (position, (r,g,b)) sorted by position, t in [0,1]."""
    if t <= stops[0][0]:
        return stops[0][1]
    for i in range(1, len(stops)):
        if t <= stops[i][0]:
            p0, c0 = stops[i - 1]
            p1, c1 = stops[i]
            return lerp_color(c0, c1, (t - p0) / max(p1 - p0, 1e-9))
    return stops[-1][1]


BG_STOPS = [
    (0.0, (24, 16, 72)),      # deep indigo
    (0.45, (76, 29, 149)),    # violet
    (0.78, (157, 23, 77)),    # magenta-rose
    (1.0, (67, 20, 110)),     # back to dark violet (corner falloff)
]
BAR_STOPS = [
    (0.0, (45, 212, 191)),    # teal
    (0.35, (129, 140, 248)),  # indigo
    (0.62, (232, 121, 249)),  # fuchsia
    (0.85, (251, 113, 133)),  # rose
    (1.0, (251, 191, 36)),    # amber
]


def blend(buf, x, y, color, alpha):
    if alpha <= 0.0:
        return
    if alpha > 1.0:
        alpha = 1.0
    i = (y * SIZE + x) * 3
    inv = 1.0 - alpha
    buf[i] = buf[i] * inv + color[0] * alpha
    buf[i + 1] = buf[i + 1] * inv + color[1] * alpha
    buf[i + 2] = buf[i + 2] * inv + color[2] * alpha


def draw_background(buf):
    for y in range(SIZE):
        ty = y / (SIZE - 1)
        for x in range(SIZE):
            tx = x / (SIZE - 1)
            t = 0.62 * tx + 0.38 * ty
            r, g, b = gradient_stops(BG_STOPS, t)
            # Vignette: darken towards the corners.
            dx = tx - 0.5
            dy = ty - 0.5
            vignette = 1.0 - 0.38 * min(1.0, (dx * dx + dy * dy) * 2.2)
            i = (y * SIZE + x) * 3
            buf[i] = r * vignette
            buf[i + 1] = g * vignette
            buf[i + 2] = b * vignette


def draw_glow_orb(buf, cx, cy, radius, color, strength):
    x0 = max(0, int(cx - radius))
    x1 = min(SIZE - 1, int(cx + radius))
    y0 = max(0, int(cy - radius))
    y1 = min(SIZE - 1, int(cy + radius))
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            d = math.hypot(x - cx, y - cy) / radius
            if d < 1.0:
                alpha = strength * (1.0 - d) ** 2
                blend(buf, x, y, color, alpha)


def draw_ring(buf, cx, cy, radius, width, color, alpha):
    reach = radius + width
    x0 = max(0, int(cx - reach))
    x1 = min(SIZE - 1, int(cx + reach))
    y0 = max(0, int(cy - reach))
    y1 = min(SIZE - 1, int(cy + reach))
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            dist = abs(math.hypot(x - cx, y - cy) - radius)
            coverage = max(0.0, min(1.0, width / 2.0 + 0.5 - dist))
            if coverage > 0:
                blend(buf, x, y, color, alpha * coverage)


def capsule_distance(px, py, cx, top, bottom, radius):
    """Distance to a vertical capsule (rounded bar) centred at cx."""
    clamped_y = max(top + radius, min(bottom - radius, py))
    return math.hypot(px - cx, py - clamped_y) - radius


def draw_bar(buf, cx, cy, height, width, color):
    radius = width / 2.0
    top = cy - height / 2.0
    bottom = cy + height / 2.0
    glow = 46.0
    x0 = max(0, int(cx - radius - glow))
    x1 = min(SIZE - 1, int(cx + radius + glow))
    y0 = max(0, int(top - glow))
    y1 = min(SIZE - 1, int(bottom + glow))
    white = (255, 255, 255)
    for y in range(y0, y1 + 1):
        # Vertical sheen: brighter near the top of the bar.
        vt = (y - top) / max(height, 1.0)
        sheen = lerp_color(white, color, 0.10 + 0.90 * min(1.0, max(0.0, vt)))
        for x in range(x0, x1 + 1):
            dist = capsule_distance(x, y, cx, top, bottom, radius)
            if dist < 0.5:
                coverage = max(0.0, min(1.0, 0.5 - dist))
                blend(buf, x, y, sheen, coverage)
                # Bright core line down the centre.
                core = max(0.0, 1.0 - abs(x - cx) / (radius * 0.55))
                if dist < -radius * 0.35:
                    blend(buf, x, y, white, 0.18 * core)
            elif dist < glow:
                alpha = 0.20 * math.exp(-dist / 16.0)
                blend(buf, x, y, color, alpha)


def draw_lyric_lines(buf):
    """Faint horizontal lyric lines behind the wave bars."""
    lines = [
        (300, 250, 424),
        (300, 724, 424),
        (368, 806, 288),
    ]
    for x_start, y, length in lines:
        radius = 13
        for yy in range(y - radius - 2, y + radius + 3):
            if yy < 0 or yy >= SIZE:
                continue
            for xx in range(x_start - radius, x_start + length + radius):
                if xx < 0 or xx >= SIZE:
                    continue
                clamped_x = max(x_start + radius, min(x_start + length - radius, xx))
                dist = math.hypot(xx - clamped_x, yy - y) - radius
                coverage = max(0.0, min(1.0, 0.5 - dist))
                if coverage > 0:
                    blend(buf, xx, yy, (255, 255, 255), 0.10 * coverage)


def main():
    buf = array("f", [0.0]) * (SIZE * SIZE * 3)
    draw_background(buf)
    draw_glow_orb(buf, 250, 210, 520, (217, 70, 239), 0.34)   # fuchsia, top-left
    draw_glow_orb(buf, 830, 860, 540, (20, 184, 166), 0.26)   # teal, bottom-right
    draw_glow_orb(buf, 512, 512, 430, (124, 58, 237), 0.22)   # violet centre
    draw_ring(buf, 512, 512, 372, 3.0, (255, 255, 255), 0.16)
    draw_ring(buf, 512, 512, 330, 2.0, (255, 255, 255), 0.08)
    draw_lyric_lines(buf)

    heights = [196, 336, 488, 624, 488, 336, 196]
    bar_width = 66
    gap = 38
    total_width = len(heights) * bar_width + (len(heights) - 1) * gap
    start_x = (SIZE - total_width) / 2.0 + bar_width / 2.0
    for index, height in enumerate(heights):
        cx = start_x + index * (bar_width + gap)
        color = gradient_stops(BAR_STOPS, index / (len(heights) - 1))
        draw_bar(buf, cx, SIZE / 2.0, height, bar_width, color)

    rows = []
    for y in range(SIZE):
        row = bytearray()
        row.append(0)  # filter type: none
        base = y * SIZE * 3
        for x in range(SIZE * 3):
            value = buf[base + x]
            if value < 0:
                value = 0
            elif value > 255:
                value = 255
            row.append(int(value + 0.5))
        rows.append(bytes(row))
    raw = b"".join(rows)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 6))
        + chunk(b"IEND", b"")
    )
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "wb") as f:
        f.write(png)
    print("Wrote", os.path.normpath(OUT), len(png), "bytes")
    # 同一张图也作为 App 内展示的 AboutIcon（设置页 / 平台页头部）
    about_out = os.path.join(
        os.path.dirname(os.path.dirname(OUT)),
        "AboutIcon.imageset",
        "AboutIcon1024.png",
    )
    os.makedirs(os.path.dirname(about_out), exist_ok=True)
    with open(about_out, "wb") as f:
        f.write(png)
    print("Wrote", os.path.normpath(about_out), len(png), "bytes")


if __name__ == "__main__":
    main()
