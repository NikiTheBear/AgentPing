"""Zero-dependency pure-Python PNG-in-ICO generator for the Windows system tray icon."""

from __future__ import annotations

import math
import struct
import zlib
from pathlib import Path


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def _render_rgba(size: int) -> bytes:
    rows = bytearray()
    cx = cy = (size - 1) / 2.0
    pad = size * 0.08
    corner = size * 0.22
    half = (size - 2 * pad) / 2.0

    def in_round_rect(x: float, y: float) -> float:
        qx = abs(x - cx) - (half - corner)
        qy = abs(y - cy) - (half - corner)
        dist = math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - corner
        return dist

    for y in range(size):
        rows.append(0)  # filter byte
        for x in range(size):
            r, g, b, a = 0, 0, 0, 0
            d = in_round_rect(x, y)
            if d <= 0.8:
                cov = max(0.0, min(1.0, 0.8 - d))
                # Charcoal rounded squircle
                r, g, b, a = 24, 24, 27, int(255 * cov)
                if d > -1.4:
                    # Subtle rim
                    t = max(0.0, min(1.0, (d + 1.4) / 1.4))
                    r = int(r * (1 - t) + 72 * t)
                    g = int(g * (1 - t) + 72 * t)
                    b = int(b * (1 - t) + 80 * t)

                # Bell dome + body
                nx = (x - size * 0.5) / size
                ny = (y - size * 0.5) / size
                bell_top = (nx / 0.19) ** 2 + ((ny + 0.02) / 0.22) ** 2 <= 1.0 and ny <= 0.0
                bell_mid = abs(nx) <= 0.19 and 0.0 <= ny <= 0.15
                bell_brim = abs(nx) <= 0.27 and 0.14 <= ny <= 0.21
                clapper = (nx / 0.07) ** 2 + ((ny - 0.24) / 0.06) ** 2 <= 1.0
                if bell_top or bell_mid or bell_brim or clapper:
                    r, g, b = 242, 242, 245

                # Sage notification dot top-right
                dot_d = math.hypot(x - size * 0.72, y - size * 0.27)
                if dot_d <= size * 0.12:
                    r, g, b = 24, 24, 27
                if dot_d <= size * 0.095:
                    r, g, b = 52, 179, 138
            rows.extend((r, g, b, a))
    return bytes(rows)


def _encode_png(size: int) -> bytes:
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat = zlib.compress(_render_rgba(size), level=6)
    return b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")


def write_ico(out_path: str | Path) -> Path:
    p = Path(out_path)
    p.parent.mkdir(parents=True, exist_ok=True)
    png32 = _encode_png(32)
    # Single 32x32 PNG-in-ICO header (supported on Windows Vista+)
    header = struct.pack("<HHH", 0, 1, 1)
    entry = struct.pack("<BBBBHHII", 32, 32, 0, 0, 1, 32, len(png32), 22)
    p.write_bytes(header + entry + png32)
    return p


if __name__ == "__main__":
    import sys

    dest = sys.argv[1] if len(sys.argv) > 1 else "agentping.ico"
    print(write_ico(dest))
