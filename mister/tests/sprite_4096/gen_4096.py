import os
import struct

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "bins")
os.makedirs(OUT_DIR, exist_ok=True)

# 16 vivid color themes (each 16 entries; slot 0 of theme 0 is transparent,
# other themes' local 0 is also transparent = global index 0)
THEMES = [
    (255,  60,  60),  # 0: Red
    (255, 190,  40),  # 1: Gold
    ( 60, 240, 255),  # 2: Cyan
    ( 80, 255,  90),  # 3: Green
    (255,  70, 230),  # 4: Magenta
    ( 90, 140, 255),  # 5: Blue
    (240, 245, 255),  # 6: White/Ice
    (255, 120,  30),  # 7: Orange
    (180,  90, 255),  # 8: Violet
    ( 40, 220, 160),  # 9: Teal
    (255, 250,  70),  # 10: Yellow
    (255, 120, 180),  # 11: Pink
    (160, 255,  60),  # 12: Lime
    (110, 200, 255),  # 13: Sky
    (255, 100,  90),  # 14: Coral
    (200, 210, 225),  # 15: Silver
]

pal = [(0, 0, 0)] * 256
for t_idx, (br, bg, bb) in enumerate(THEMES):
    for s in range(16):
        idx = t_idx * 16 + s
        if idx == 0:
            continue
        # Shade from dark/saturated (s=1) to bright highlight (s=15)
        if s == 15:
            r, g, b = 255, 255, 255
        else:
            f = 0.28 + 0.72 * (s / 14.0)
            r = min(255, int(br * f))
            g = min(255, int(bg * f))
            b = min(255, int(bb * f))
        pal[idx] = (r, g, b)

with open(os.path.join(OUT_DIR, "palette.bin"), "wb") as f:
    for r, g, b in pal:
        f.write(struct.pack(">BBBB", 0, r, g, b))

# 16 distinct 8x8 shapes ('.' = transparent, '1'..'F' = shade 1..15)
SHAPES = [
    # 0: Diamond
    [
        "...FF...",
        "..FBBF..",
        ".FB99BF.",
        "FB9559BF",
        "FB9559BF",
        ".FB99BF.",
        "..FBBF..",
        "...FF...",
    ],
    # 1: Heart
    [
        ".CC..CC.",
        "CFFCCFFC",
        "CFEEEEFC",
        "CEEEEEEC",
        ".CEEEEC.",
        "..CEEC..",
        "...CC...",
        "........",
    ],
    # 2: Plus / Cross
    [
        "...AA...",
        "..AFFA..",
        ".AAFFAA.",
        "AFFFFFFA",
        "AFFFFFFA",
        ".AAFFAA.",
        "..AFFA..",
        "...AA...",
    ],
    # 3: 8-Point Star
    [
        "...FF...",
        "A..CC..A",
        ".ACFFCA.",
        "FCFFFFCF",
        "FCFFFFCF",
        ".ACFFCA.",
        "A..CC..A",
        "...FF...",
    ],
    # 4: Glossy Sphere
    [
        "..8AA8..",
        ".8CFF98.",
        "8CFFBB96",
        "ACBBBB95",
        "9BBBB874",
        "69887643",
        ".566543.",
        "..3443..",
    ],
    # 5: Hollow Box Frame
    [
        "FFFFFFFF",
        "FBBBBBBF",
        "FB....BF",
        "FB.CC.BF",
        "FB.CC.BF",
        "FB....BF",
        "FBBBBBBF",
        "FFFFFFFF",
    ],
    # 6: Up Arrow
    [
        "...FF...",
        "..FCCF..",
        ".FCBBFC.",
        "FCBBBBFC",
        "..BBBB..",
        "..AAAA..",
        "..8888..",
        "..6666..",
    ],
    # 7: Right Arrow
    [
        "....CC..",
        "....CFF.",
        "8888CCBF",
        "AAAAAAAA",
        "AAAAAAAA",
        "8888CCBF",
        "....CFF.",
        "....CC..",
    ],
    # 8: 2x2 Checkerboard
    [
        "FF..CC..",
        "FF..CC..",
        "..FF..CC",
        "..FF..CC",
        "AA..88..",
        "AA..88..",
        "..AA..88",
        "..AA..88",
    ],
    # 9: Ring / Donut
    [
        "..CCCC..",
        ".CFFFFC.",
        "CF9..9FC",
        "CF....FC",
        "CF....FC",
        "CF9..9FC",
        ".CFFFFC.",
        "..CCCC..",
    ],
    # 10: X-Cross
    [
        "FF....FF",
        "FCC..CCF",
        ".FCCCF..",
        "..FFF...",
        "..FFF...",
        ".FCCCF..",
        "FCC..CCF",
        "FF....FF",
    ],
    # 11: Lightning Bolt
    [
        "....FFFF",
        "...FCCF.",
        "..FCCF..",
        ".FFFFFF.",
        "..FCCF..",
        ".FCCF...",
        "FCCF....",
        "FF......",
    ],
    # 12: Smiley
    [
        "..EEEE..",
        ".ECCCCE.",
        "EC.CC.CE",
        "ECCCCCC.",
        "EC.CC.CE",
        "EC.EE.CE",
        ".ECCCCE.",
        "..EEEE..",
    ],
    # 13: Hourglass
    [
        "FFFFFFFF",
        ".CCCCCC.",
        "..AAAA..",
        "...FF...",
        "...FF...",
        "..AAAA..",
        ".CCCCCC.",
        "FFFFFFFF",
    ],
    # 14: Swirl
    [
        ".FFFFFF.",
        "F......F",
        "F.CCCC.F",
        "F.C..C.F",
        "F.C.FC.F",
        "F.C....F",
        "F.CCCCCC",
        ".FFFFFF.",
    ],
    # 15: Crown
    [
        "F..FF..F",
        "FC.FF.CF",
        "FCCFFCCF",
        "FFFFFFFF",
        "CCCCCCCC",
        "BBBBBBBB",
        "AAAAAAAA",
        "........",
    ],
]

for s_idx, rows in enumerate(SHAPES):
    buf = bytearray()
    for r in range(8):
        line = rows[r]
        for c in range(8):
            ch = line[c]
            if ch == ".":
                buf.append(0)
            else:
                val = int(ch, 16)
                g_idx = s_idx * 16 + val
                if g_idx == 0:
                    g_idx = 1
                buf.append(g_idx)
    with open(os.path.join(OUT_DIR, f"pat_{s_idx:02d}.bin"), "wb") as f:
        f.write(buf)

print(f"Generated palette.bin (256 colors) and {len(SHAPES)} 8x8 CLUT8 patterns in {OUT_DIR}")
