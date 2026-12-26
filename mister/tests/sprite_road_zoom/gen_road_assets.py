#!/usr/bin/env python3
"""Generate assets for the NanoMig Sprite Engine v2 Perspective Road Zoom demo.

Outputs in bins/:
  - palette.bin      : 256 x 4B (>BBBB: a, r, g, b)
  - road_bg_0..3.bin : 4 phases of 320x240 half-road (ID 22: HAM_32BIT_85865,
                       10 px/64b -> 32 words/row = 256 B/row = 61,440 B each).
                       Drawn at 2x X-scale for left (x=0..319) and H_FLIP right (x=320..639).
  - tree.bin         : 128x128 pine tree (ID 33: HAM_Alpha_3_6464, 16 words/row = 16,384 B)
  - sign_warn.bin    : 128x128 warning triangle sign (ID 33, 16,384 B)
  - sign_speed.bin   : 128x128 circular speed sign (ID 33, 16,384 B)
"""

import math
import os
import struct
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ENC_DIR = os.path.abspath(os.path.join(SCRIPT_DIR, "..", "sprite_640x512"))
sys.path.insert(0, ENC_DIR)

import sprite_encoders as enc

BINS_DIR = os.path.join(SCRIPT_DIR, "bins")
os.makedirs(BINS_DIR, exist_ok=True)


def clamp8(v):
    return max(0, min(255, int(round(v))))


def lerp(a, b, t):
    return a + (b - a) * t


def lerp_rgb(c0, c1, t):
    return (
        clamp8(lerp(c0[0], c1[0], t)),
        clamp8(lerp(c0[1], c1[1], t)),
        clamp8(lerp(c0[2], c1[2], t)),
    )


def build_palette():
    raw = []
    # Sky blues
    for i in range(16):
        raw.append(lerp_rgb((20, 70, 180), (150, 210, 255), i / 15.0))
    # Mountains / horizon
    raw.extend([(60, 75, 110), (85, 100, 130), (110, 125, 150)])
    # Grass greens
    for i in range(16):
        raw.append(lerp_rgb((24, 96, 24), (72, 168, 52), i / 15.0))
    # Asphalt grays
    for i in range(16):
        g = int(44 + i * 4)
        raw.append((g, g, g + 4))
    # Road markings (white, yellow, red-white curb)
    raw.extend([
        (248, 248, 248), (220, 220, 220), (250, 210, 40), (220, 40, 40),
        (180, 30, 30), (255, 255, 255), (200, 200, 205),
    ])
    # Pine tree greens & trunk browns
    for i in range(16):
        raw.append(lerp_rgb((12, 54, 18), (64, 172, 68), i / 15.0))
    for i in range(8):
        raw.append(lerp_rgb((72, 42, 20), (140, 88, 44), i / 7.0))
    # Sign colors (red, yellow, black, dark gray, light gray)
    raw.extend([
        (220, 24, 24), (248, 48, 48), (160, 16, 16),
        (248, 216, 32), (20, 20, 24), (120, 126, 136), (190, 196, 206),
    ])
    return enc.order_palette_farthest(raw)


def generate_road_half(phase_idx, total_phases=4):
    """Generate 320x256 left half of perspective road (x=319 is screen center)."""
    W, H = 320, 256
    HORIZON_Y = 92  # horizon at screen y=92 (vpos = 44 + 92 = 136)
    rows_rgb = []
    phase = phase_idx / float(total_phases)

    for y in range(H):
        row = []
        if y < HORIZON_Y:
            # Sky gradient + distant mountain silhouette (no off-center sun to avoid H_FLIP double sun)
            t = y / float(HORIZON_Y)
            sky_col = lerp_rgb((24, 82, 196), (156, 214, 252), t * t)
            for x in range(W):
                m_h = (
                    14.0 * math.sin(x * 0.022 + 0.5)
                    + 8.0 * math.sin(x * 0.055 + 1.8)
                    + 4.0 * math.cos(x * 0.11)
                )
                ridge_y = HORIZON_Y - 12 - m_h
                if y >= ridge_y:
                    mt = (y - ridge_y) / max(1.0, HORIZON_Y - ridge_y)
                    col = lerp_rgb((72, 88, 122), (112, 126, 152), mt)
                    row.append(col)
                else:
                    row.append(sky_col)
        else:
            # Perspective ground plane: dy from horizon
            dy = (y - HORIZON_Y) + 1.0
            # Z depth decreases as dy increases; add phase for scrolling
            z = 120.0 / dy
            z_scroll = z + phase * 2.0
            stripe_on = (int(math.floor(z_scroll * 1.0)) % 2) == 0
            curb_on = (int(math.floor(z_scroll * 2.0)) % 2) == 0
            grass_band = (int(math.floor(z_scroll * 0.8)) % 2) == 0

            # Road half-width in sprite pixels (x=319 is center)
            road_hw = 10.0 + (dy / float(H - HORIZON_Y)) * 225.0
            curb_w = max(2.0, road_hw * 0.065)
            edge_line_w = max(1.5, road_hw * 0.035)
            center_line_w = max(1.5, road_hw * 0.030)

            grass_c0 = (32, 118, 32) if grass_band else (26, 102, 28)
            grass_c1 = (54, 154, 48) if grass_band else (44, 136, 40)
            grass_col = lerp_rgb(grass_c0, grass_c1, min(1.0, dy / 160.0))

            asphalt_base = clamp8(68 - (dy / 164.0) * 16)
            asphalt_col = (asphalt_base, asphalt_base, asphalt_base + 4)

            for x in range(W):
                dist_from_center = (W - 1) - x  # 0 at center (x=319)
                if dist_from_center < center_line_w and stripe_on:
                    row.append((248, 240, 200))
                elif dist_from_center < road_hw - curb_w - edge_line_w:
                    # Subtle asphalt grain
                    grain = ((x * 17 + y * 31) & 7) - 3
                    row.append((
                        clamp8(asphalt_col[0] + grain),
                        clamp8(asphalt_col[1] + grain),
                        clamp8(asphalt_col[2] + grain),
                    ))
                elif dist_from_center < road_hw - curb_w:
                    row.append((236, 236, 240))
                elif dist_from_center < road_hw:
                    row.append((216, 36, 36) if curb_on else (238, 238, 238))
                else:
                    # Grass with slight shoulder darkening
                    shoulder = dist_from_center - road_hw
                    if shoulder < 4.0:
                        row.append(lerp_rgb((36, 80, 32), grass_col, shoulder / 4.0))
                    else:
                        row.append(grass_col)
        rows_rgb.append(row)
    return rows_rgb


def generate_pine_tree():
    """Generate 128x128 RGB + 3-bit alpha (0..7) pine tree sprite."""
    W, H = 128, 128
    rgb = [[(0, 0, 0) for _ in range(W)] for _ in range(H)]
    alpha = [[0 for _ in range(W)] for _ in range(H)]

    cx = 63.5
    # 1. Trunk (y=86..123)
    for y in range(86, 124):
        half_w = 8.0 + (y - 86) * 0.08
        for x in range(W):
            dx = abs(x - cx)
            if dx <= half_w + 0.8:
                cov = clamp8(255.0 * min(1.0, max(0.0, half_w + 0.6 - dx)))
                if cov > 0:
                    shade = (x - (cx - half_w)) / max(1.0, 2.0 * half_w)
                    c = lerp_rgb((128, 82, 42), (68, 40, 18), shade)
                    rgb[y][x] = c
                    alpha[y][x] = max(alpha[y][x], cov)

    # 2. Four overlapping pine foliage tiers (bottom to top)
    tiers = [
        (52, 102, 56.0),
        (36, 80, 46.0),
        (20, 58, 35.0),
        (4, 38, 23.0),
    ]
    for y0, y1, max_hw in tiers:
        th = float(y1 - y0)
        for y in range(y0, y1 + 1):
            t = (y - y0) / th
            # Slight scalloped bottom edge
            for x in range(W):
                dx = x - cx
                adx = abs(dx)
                scallop = 2.5 * math.sin(adx * 0.35) * t
                hw = max_hw * (0.06 + 0.94 * (t ** 0.85)) + scallop
                if adx <= hw + 0.9:
                    cov = int(round(255.0 * min(1.0, max(0.0, hw + 0.6 - adx))))
                    if cov > 0:
                        # Lighting from top-left
                        light = 0.55 - 0.35 * (dx / max(1.0, hw)) - 0.25 * t
                        light = max(0.0, min(1.0, light))
                        dark_g = (14, 58, 20)
                        bright_g = (68, 176, 72)
                        col = lerp_rgb(dark_g, bright_g, light)
                        # Subtle needle texture
                        if ((x * 13 + y * 29) & 15) < 3:
                            col = lerp_rgb(col, (10, 42, 14), 0.35)
                        rgb[y][x] = col
                        alpha[y][x] = max(alpha[y][x], cov)

    return rgb, alpha


def generate_warn_sign():
    """Generate 128x128 RGB + 3-bit alpha triangular warning sign on a post."""
    W, H = 128, 128
    rgb = [[(0, 0, 0) for _ in range(W)] for _ in range(H)]
    alpha = [[0 for _ in range(W)] for _ in range(H)]
    cx = 63.5

    # Post (y=68..125)
    for y in range(68, 126):
        for x in range(59, 69):
            dx = abs(x - cx)
            if dx <= 4.2:
                shade = (x - 59) / 9.0
                rgb[y][x] = lerp_rgb((196, 202, 212), (96, 102, 112), shade)
                alpha[y][x] = 255 if dx <= 3.5 else 146

    # Triangle: apex (63.5, 8), base y=78, half-width at base = 48
    y_top, y_bot = 8.0, 78.0
    max_hw = 48.0
    for y in range(6, 82):
        if y < y_top or y > y_bot:
            continue
        t = (y - y_top) / (y_bot - y_top)
        hw = max_hw * t
        for x in range(W):
            adx = abs(x - cx)
            dist_edge = min(hw - adx, y_bot - y)
            if dist_edge >= -0.8:
                cov = int(round(255.0 * min(1.0, max(0.0, dist_edge + 0.6))))
                if cov > 0:
                    if dist_edge < 8.5:
                        col = (224, 28, 28)  # Red border
                    else:
                        col = (248, 248, 248)  # White interior
                        # Exclamation mark '!'
                        if adx <= 3.5 and ((30 <= y <= 53) or (59 <= y <= 65)):
                            col = (20, 20, 24)
                    rgb[y][x] = col
                    alpha[y][x] = max(alpha[y][x], cov)
    return rgb, alpha


def generate_speed_sign():
    """Generate 128x128 RGB + 3-bit alpha circular speed/highway sign on a post."""
    W, H = 128, 128
    rgb = [[(0, 0, 0) for _ in range(W)] for _ in range(H)]
    alpha = [[0 for _ in range(W)] for _ in range(H)]
    cx, cy = 63.5, 44.0

    # Post (y=70..125)
    for y in range(70, 126):
        for x in range(59, 69):
            dx = abs(x - cx)
            if dx <= 4.2:
                shade = (x - 59) / 9.0
                rgb[y][x] = lerp_rgb((196, 202, 212), (96, 102, 112), shade)
                alpha[y][x] = 255 if dx <= 3.5 else 146

    # Circle radius 36
    R = 36.0
    for y in range(6, 84):
        for x in range(W):
            dx = x - cx
            dy = y - cy
            d = math.sqrt(dx * dx + dy * dy)
            dist_edge = R - d
            if dist_edge >= -0.8:
                cov = int(round(255.0 * min(1.0, max(0.0, dist_edge + 0.6))))
                if cov > 0:
                    if dist_edge < 7.5:
                        col = (224, 28, 28)
                    else:
                        col = (248, 248, 248)
                        # Bold '100' digits in center
                        # '1' at x=43..47, y=33..55
                        if 43 <= x <= 47 and 33 <= y <= 55:
                            col = (20, 20, 24)
                        # '0' at x=53..63, y=33..55
                        elif 53 <= x <= 63 and 33 <= y <= 55 and not (56 <= x <= 60 and 37 <= y <= 51):
                            col = (20, 20, 24)
                        # '0' at x=67..77, y=33..55
                        elif 67 <= x <= 77 and 33 <= y <= 55 and not (70 <= x <= 74 and 37 <= y <= 51):
                            col = (20, 20, 24)
                    rgb[y][x] = col
                    alpha[y][x] = max(alpha[y][x], cov)
    return rgb, alpha


def write_sprite_bin(path, rows_rgb, fmt, pal, luts, rows_alpha=None):
    buf = bytearray()
    for y, row in enumerate(rows_rgb):
        arow = rows_alpha[y] if rows_alpha is not None else None
        buf.extend(enc.encode_row_64(row, fmt, pal, luts=luts, alpha_row=arow))
    with open(path, "wb") as f:
        f.write(buf)
    print(f"Wrote {os.path.basename(path)}: {len(buf)} bytes ({len(rows_rgb[0])}x{len(rows_rgb)}, fmt={fmt})")


def resample_rgba(rgb, alpha, dst_size):
    """Box/bilinear downsample a 128x128 RGB+alpha sprite to dst_size x dst_size."""
    src_size = len(rgb)
    out_rgb = [[(0, 0, 0) for _ in range(dst_size)] for _ in range(dst_size)]
    out_alpha = [[0 for _ in range(dst_size)] for _ in range(dst_size)]
    scale = src_size / float(dst_size)

    for dy in range(dst_size):
        sy0 = dy * scale
        sy1 = (dy + 1) * scale
        iy0 = int(math.floor(sy0))
        iy1 = min(src_size - 1, int(math.floor(sy1)))
        for dx in range(dst_size):
            sx0 = dx * scale
            sx1 = (dx + 1) * scale
            ix0 = int(math.floor(sx0))
            ix1 = min(src_size - 1, int(math.floor(sx1)))

            w_sum = 0.0
            a_sum = 0.0
            r_sum = 0.0
            g_sum = 0.0
            b_sum = 0.0
            rgb_w = 0.0

            for sy in range(iy0, iy1 + 1):
                wy = min(sy1, sy + 1.0) - max(sy0, float(sy))
                if wy <= 0.0:
                    continue
                for sx in range(ix0, ix1 + 1):
                    wx = min(sx1, sx + 1.0) - max(sx0, float(sx))
                    if wx <= 0.0:
                        continue
                    w = wx * wy
                    w_sum += w
                    a = alpha[sy][sx]
                    a_sum += w * a
                    if a > 0:
                        wa = w * a
                        c = rgb[sy][sx]
                        r_sum += wa * c[0]
                        g_sum += wa * c[1]
                        b_sum += wa * c[2]
                        rgb_w += wa

            if w_sum > 0.0:
                avg_a = int(round(a_sum / w_sum))
                avg_a = max(0, min(255, avg_a))
                out_alpha[dy][dx] = avg_a
                if rgb_w > 0.0 and avg_a > 0:
                    out_rgb[dy][dx] = (
                        clamp8(r_sum / rgb_w),
                        clamp8(g_sum / rgb_w),
                        clamp8(b_sum / rgb_w),
                    )
    return out_rgb, out_alpha


def generate_persp_table():
    """Generate 256-entry perspective LUT (8 bytes per entry), 7 stages 1/32..2x (no 4x):
    +0.W vpos (int16)
    +2.W x_off_ticks (uint16, distance from screen center 820 in 28MHz ticks)
    +4.W half_w_ticks (uint16, half scaled width in 28MHz ticks)
    +6.W ctrl_word (uint16, BLEND=11 + X/Y_SCALE + SMOOTH_X on 2x)
    """
    SCALE_INFO = [
        (7,   4,   2, 0x0000),  # 1/32x
        (6,   8,   4, 0x0000),  # 1/16x
        (5,  16,   8, 0x0000),  # 1/8x
        (4,  32,  16, 0x0000),  # 1/4x
        (3,  64,  32, 0x0000),  # 1/2x
        (0, 128,  64, 0x0000),  # 1x
        (1, 256, 128, 0x0100),  # 2x + SMOOTH_X
    ]
    buf = bytearray()
    for t in range(256):
        step = min(6, (t * 7) // 256)
        hw_code, spr_h, half_w, smooth = SCALE_INFO[step]
        # Smooth exponential perspective dy from horizon (y_screen=92) up to dy=175 (y_ground=267)
        dy = 3.5 * (2.0 ** (t / 45.2))
        y_ground = int(round(92.0 + dy))
        vpos = 44 + y_ground - spr_h
        road_hw_ticks = 20.0 + (dy / 164.0) * 450.0
        margin_ticks = 14.0 + (dy / 164.0) * 90.0
        x_off_ticks = int(round(road_hw_ticks + margin_ticks))
        ctrl = 0x0600 | smooth | (hw_code << 3) | hw_code
        buf.extend(struct.pack(">hHHH", vpos, x_off_ticks, half_w, ctrl))
    return buf


def generate_persp_table_smooth():
    """Generate 256-entry smooth mipmap LUT (16 bytes per entry):
    Uses 64, 96, 128 mipmaps (all 32-byte row-aligned: 8, 12, 16 words/row!)
    x 7 hardware scales (1/32..2x, no 4x) = 21 smooth zoom steps.
    +0.W  vpos (int16)
    +2.W  x_off_ticks (uint16)
    +4.W  half_w_ticks (uint16)
    +6.W  ctrl_word (uint16)
    +8.W  src_height (64, 96, 128)
    +10.B src_width_b (8, 12, 16)
    +11.B size_idx (0..2)
    +12.L 0 (pad to 16B)
    """
    HW_SCALES = [
        (7, 1, 32, 0x0000),  # 1/32x
        (6, 1, 16, 0x0000),  # 1/16x
        (5, 1,  8, 0x0000),  # 1/8x
        (4, 1,  4, 0x0000),  # 1/4x
        (3, 1,  2, 0x0000),  # 1/2x
        (0, 1,  1, 0x0000),  # 1x
        (1, 2,  1, 0x0100),  # 2x + SMOOTH_X
    ]
    MIP_SIZES = [64, 96, 128]
    buf = bytearray()
    for t in range(256):
        step21 = min(20, (t * 21) // 256)
        hw_idx = step21 // 3    # 0..6
        size_idx = step21 % 3   # 0..2 (64, 96, 128)
        hw_code, num, den, smooth = HW_SCALES[hw_idx]
        src_sz = MIP_SIZES[size_idx]
        scaled_sz = max(2, (src_sz * num) // den)
        half_w = max(1, scaled_sz // 2)

        dy = 3.0 * (2.0 ** (t / 43.5))
        y_ground = int(round(92.0 + dy))
        vpos = 44 + y_ground - scaled_sz
        road_hw_ticks = 20.0 + (dy / 164.0) * 450.0
        margin_ticks = 14.0 + (dy / 164.0) * 90.0
        x_off_ticks = int(round(road_hw_ticks + margin_ticks))
        ctrl = 0x0600 | smooth | (hw_code << 3) | hw_code
        width_b = src_sz // 8
        buf.extend(struct.pack(">hHHHHBBI", vpos, x_off_ticks, half_w, ctrl, src_sz, width_b, size_idx, 0))
    return buf


def main():
    pal = build_palette()
    while len(pal) < 256:
        pal.append((0, 0, 0))
    luts = enc.build_clut_luts(pal)

    pal_bytes = bytearray()
    for r, g, b in pal:
        pal_bytes.extend(struct.pack(">BBBB", 255, r, g, b))
    pal_path = os.path.join(BINS_DIR, "palette.bin")
    with open(pal_path, "wb") as f:
        f.write(pal_bytes)
    print(f"Wrote palette.bin: {len(pal_bytes)} bytes")

    ptab = generate_persp_table()
    ptab_path = os.path.join(BINS_DIR, "persp_table.bin")
    with open(ptab_path, "wb") as f:
        f.write(ptab)
    print(f"Wrote persp_table.bin: {len(ptab)} bytes")

    ptab_sm = generate_persp_table_smooth()
    ptab_sm_path = os.path.join(BINS_DIR, "persp_table_smooth.bin")
    with open(ptab_sm_path, "wb") as f:
        f.write(ptab_sm)
    print(f"Wrote persp_table_smooth.bin: {len(ptab_sm)} bytes")

    for p in range(4):
        rows = generate_road_half(p, 4)
        write_sprite_bin(os.path.join(BINS_DIR, f"road_bg_{p}.bin"), rows, 22, pal, luts)

    sprites = [
        ("tree", generate_pine_tree()),
        ("sign_warn", generate_warn_sign()),
        ("sign_speed", generate_speed_sign()),
    ]
    for name, (rgb128, a128) in sprites:
        write_sprite_bin(os.path.join(BINS_DIR, f"{name}.bin"), rgb128, 33, pal, luts, a128)
        for sz in (64, 96):
            r_sz, a_sz = resample_rgba(rgb128, a128, sz)
            write_sprite_bin(os.path.join(BINS_DIR, f"{name}_{sz}.bin"), r_sz, 33, pal, luts, a_sz)


if __name__ == "__main__":
    main()
