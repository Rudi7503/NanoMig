import pathlib
import struct

OUT_DIR = pathlib.Path(__file__).resolve().parent / "bins"
OUT_DIR.mkdir(parents=True, exist_ok=True)


def build_palette():
    """256-color palette: index 0 = transparent (0), 8 star ramps of 16 colors each (indices 1..128)."""
    pal = [(0, 0, 0)] * 256
    # 8 base hues (R, G, B) for the 8 distinct stars
    base_colors = [
        (255, 210, 40),   # 0: Gold 5-point star
        (40, 235, 255),   # 1: Cyan crystal star
        (255, 50, 90),    # 2: Ruby 4-point sparkle
        (50, 255, 110),   # 3: Emerald shuriken
        (240, 70, 255),   # 4: Magenta nova
        (170, 225, 255),  # 5: Ice snowflake
        (255, 140, 30),   # 6: Solar/Rainbow star (multi-color ramp)
        (120, 170, 255),  # 7: Comet star
    ]
    for s, (br, bg, bb) in enumerate(base_colors):
        base = 1 + s * 16
        for i in range(16):
            # i=0..15: dark rim -> saturated body -> bright white-hot core
            if i < 10:
                t = (i + 3) / 12.0
                r = min(255, int(br * t))
                g = min(255, int(bg * t))
                b = min(255, int(bb * t))
            else:
                t = (i - 9) / 6.0
                r = min(255, int(br + (255 - br) * t))
                g = min(255, int(bg + (255 - bg) * t))
                b = min(255, int(bb + (255 - bb) * t))
            pal[base + i] = (r, g, b)

    # Extra rainbow accents at 129..136 for Star 6
    rainbow = [
        (255, 60, 60), (255, 160, 40), (255, 240, 50), (70, 255, 80),
        (50, 230, 255), (90, 120, 255), (220, 80, 255), (255, 255, 255),
    ]
    for idx, rgb in enumerate(rainbow):
        pal[129 + idx] = rgb
    return pal


def make_star_grid(kind: int):
    """Return 16x16 grid of palette indices (0 = transparent)."""
    g = [[0] * 16 for _ in range(16)]
    base = 1 + kind * 16
    cx, cy = 7.5, 7.5

    for y in range(16):
        for x in range(16):
            dx = x - cx
            dy = y - cy
            adx = abs(dx)
            ady = abs(dy)
            r = (dx * dx + dy * dy) ** 0.5

            hit = False
            shade = 0

            if kind == 0:
                # 5-point style classic star (upright diamond + diagonal arms)
                if (adx + ady * 1.4 <= 6.2) or (ady <= 1.6 and adx <= 7.2) or (dx == 0 and dy <= 7.0) or (adx <= 4.5 and dy >= 0 and abs(adx - dy * 0.8) <= 1.5):
                    hit = True
            elif kind == 1:
                # 8-point crystal star (HV + diagonals)
                if (adx <= 1.2 and ady <= 7.5) or (ady <= 1.2 and adx <= 7.5) or (abs(adx - ady) <= 1.2 and r <= 6.2) or (r <= 3.0):
                    hit = True
            elif kind == 2:
                # Sharp 4-point sparkle
                if (adx * 0.45 + ady <= 3.4 and ady <= 7.5) or (ady * 0.45 + adx <= 3.4 and adx <= 7.5):
                    hit = True
            elif kind == 3:
                # Rotating shuriken / pinwheel
                if (r <= 6.8 and ((dx >= 0 and dy <= 1.0 and dy >= -3.5) or (dx <= 0 and dy >= -1.0 and dy <= 3.5) or (dy >= 0 and dx >= -1.0 and dx <= 3.5) or (dy <= 0 and dx <= 1.0 and dx >= -3.5))) or (r <= 2.4):
                    hit = True
            elif kind == 4:
                # Nova burst (hollow ring + spikes)
                if (2.5 <= r <= 5.0) or (r <= 1.8) or (adx <= 0.8 and ady <= 7.5) or (ady <= 0.8 and adx <= 7.5):
                    hit = True
            elif kind == 5:
                # Ice snowflake (6/8 branches with tips)
                if (adx <= 0.8 and ady <= 7.2) or (ady <= 0.8 and adx <= 7.2) or (abs(adx - ady) <= 0.9 and r <= 6.5) or (3.5 <= r <= 4.8 and (adx <= 2.5 or ady <= 2.5)):
                    hit = True
            elif kind == 6:
                # Rainbow diamond-star
                if adx + ady <= 6.8 or (adx <= 1.2 and ady <= 7.5) or (ady <= 1.2 and adx <= 7.5):
                    hit = True
                    ring = min(7, int(r))
                    g[y][x] = 129 + (7 - ring)
                    continue
            elif kind == 7:
                # Comet star (bright head + trailing tail)
                if (dx - 2.0) ** 2 + (dy + 2.0) ** 2 <= 10.0 or (dx <= 2.5 and dy >= -2.5 and abs((dx - 2.0) + (dy + 2.0)) <= 2.6 and r <= 7.8):
                    hit = True

            if hit:
                # Distance-based shading: edge darker, center bright
                shade = max(1, min(15, int(15 - r * 1.8)))
                g[y][x] = base + shade
    return g


def main():
    pal = build_palette()
    pal_bytes = bytearray()
    for r, g, b in pal:
        pal_bytes.extend(struct.pack(">BBBB", 0, r, g, b))
    (OUT_DIR / "palette.bin").write_bytes(pal_bytes)

    for k in range(8):
        grid = make_star_grid(k)
        raw = bytearray()
        for row in grid:
            # CLUT8: 16 pixels = 16 bytes = 2 x 64-bit big-endian words
            raw.extend(bytes(row))
        assert len(raw) == 256
        (OUT_DIR / f"star_{k:02d}.bin").write_bytes(raw)
        nz = sum(1 for b in raw if b != 0)
        print(f"star_{k:02d}.bin: {len(raw)} bytes, {nz}/256 opaque pixels")


if __name__ == "__main__":
    main()
