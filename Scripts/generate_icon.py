#!/usr/bin/env python3
"""Generate the 1024x1024 AppIcon PNG using only the Python standard library.

The icon is a dark violet-to-teal gradient with a lighter circle in the
centre (a stylised vinyl record / play button). Generating it in CI keeps
binary files out of the repository.
"""
import math
import os
import struct
import zlib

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


def main():
    rows = []
    cx = cy = SIZE / 2.0
    for y in range(SIZE):
        row = bytearray()
        row.append(0)  # filter type: none
        for x in range(SIZE):
            t = (x + y) / (2.0 * SIZE)
            r = int(38 + (16 - 38) * t)
            g = int(24 + (120 - 24) * t)
            b = int(92 + (140 - 92) * t)
            d = math.hypot(x - cx, y - cy)
            if d < 300:  # outer disc
                r, g, b = 245, 240, 255
            if d < 120:  # inner disc
                r, g, b = 124, 58, 237
            if d < 36:  # centre hole
                r, g, b = 30, 27, 75
            row.extend((r, g, b))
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


if __name__ == "__main__":
    main()
