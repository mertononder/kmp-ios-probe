#!/usr/bin/env python3
"""Counts pixels near the bottom centre of a screenshot that differ from the flat app background.

A home indicator, when drawn, is a pill a few points above the bottom edge; the trial app paints one flat colour
there. Pure standard library (no Pillow on the runner): 8-bit RGB/RGBA, non-interlaced PNG only.
    png_bottom.py shot.png [...]  -> one JSON object per file
"""
import json
import struct
import sys
import zlib


def read_png(path):
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, width = 8, b"", 0
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
            assert depth == 8 and color in (2, 6) and interlace == 0, f"unsupported PNG {depth} {color} {interlace}"
            bpp = 3 if color == 2 else 4
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
    raw = zlib.decompress(idat)
    stride = width * bpp
    rows, prev, i = [], bytearray(stride), 0
    for _ in range(height):
        ftype = raw[i]
        line = bytearray(raw[i + 1:i + 1 + stride])
        i += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if ftype == 1:
                line[x] = (line[x] + a) & 255
            elif ftype == 2:
                line[x] = (line[x] + b) & 255
            elif ftype == 3:
                line[x] = (line[x] + ((a + b) >> 1)) & 255
            elif ftype == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[x] = (line[x] + pred) & 255
        rows.append(bytes(line))
        prev = line
    return width, height, bpp, rows


def analyse(path):
    w, h, bpp, rows = read_png(path)
    px = lambda x, y: tuple(rows[y][x * bpp:x * bpp + 3])
    # Background: the colour in the middle of the screen's lower third (no text there).
    bg = px(w // 2, int(h * 0.75))
    band = int(h * 0.045)  # about the bottom 40 pt on a 3x phone
    x0, x1 = int(w * 0.25), int(w * 0.75)
    differing = 0
    for y in range(h - band, h):
        for x in range(x0, x1):
            p = px(x, y)
            if sum(abs(p[k] - bg[k]) for k in range(3)) > 60:
                differing += 1
    total = band * (x1 - x0)
    return {
        "file": path.rsplit("/", 1)[-1],
        "size": [w, h],
        "background": bg,
        "bottomBandPixels": total,
        "differingPixels": differing,
        "indicatorVisible": differing > 300,
    }


if __name__ == "__main__":
    for arg in sys.argv[1:]:
        try:
            print(json.dumps(analyse(arg)))
        except Exception as e:  # report and go on
            print(json.dumps({"file": arg, "error": str(e)}))
