import struct
import pathlib
from PIL import Image
import sprite_encoders as enc

IMG_PATH = pathlib.Path(r"C:\Users\Papa\.gemini\antigravity\brain\16653b04-3e22-41cd-81b8-a1c6cb3c45c9\.user_uploaded\media_1795945464968_8bd56022.jpg")
OUT_DIR = pathlib.Path(r"d:\programmier_ordner\FPGA\NanoMig\mister\tests\sprite_640x512\bins")
OUT_DIR.mkdir(parents=True, exist_ok=True)


def main():
    src = Image.open(IMG_PATH).convert("RGB")
    tile_im = src.resize((96, 30), Image.Resampling.LANCZOS)
    hero_crop = src.crop((120, 0, 560, 440)).resize((128, 128), Image.Resampling.LANCZOS)
    small_im = src.resize((64, 30), Image.Resampling.LANCZOS)

    # Hierarchical farthest-point-sampled 256-entry palette (slot 0 = transparent)
    q_im = src.quantize(colors=255, method=Image.Quantize.MEDIANCUT)
    raw_pal = q_im.getpalette()[:255 * 3]
    raw_colors = [(raw_pal[i * 3], raw_pal[i * 3 + 1], raw_pal[i * 3 + 2]) for i in range(255)]
    pal = enc.order_palette_farthest(raw_colors)

    with open(OUT_DIR / "palette.bin", "wb") as f:
        for idx, (r, g, b) in enumerate(pal):
            a = 0x00 if idx == 0 else 0xFF
            f.write(struct.pack(">BBBB", a, r, g, b))

    luts = enc.build_clut_luts(pal)

    # 1. All active v2 formats (0..9, 16..27) for 96x30 overview tiles
    px = tile_im.load()
    rows_96 = [[px[x, y] for x in range(96)] for y in range(30)]
    for fmt in list(range(10)) + list(range(16, 28)):
        data = bytearray()
        for row in rows_96:
            data.extend(enc.encode_row_64(row, fmt, pal, luts))
        (OUT_DIR / f"fmt_{fmt:02d}.bin").write_bytes(data)

    # 2. Small 64x30 RGB565 (fmt=8)
    spx = small_im.load()
    data = bytearray()
    for y in range(30):
        data.extend(enc.encode_row_64([spx[x, y] for x in range(64)], 8, pal, luts))
    (OUT_DIR / "small_rgb16.bin").write_bytes(data)

    # 3. Hero 128x128 RGB565 (fmt=8)
    hpx = hero_crop.load()
    data = bytearray()
    for y in range(128):
        data.extend(enc.encode_row_64([hpx[x, y] for x in range(128)], 8, pal, luts))
    (OUT_DIR / "hero_128_rgb16.bin").write_bytes(data)

    # 4. ARGB32 horizontal alpha gradient (96x30)
    data = bytearray()
    for y in range(30):
        row = bytearray()
        for x in range(96):
            r, g, b = px[x, y]
            a = int((x / 95.0) * 255)
            row.extend(struct.pack(">BBBB", a, r, g, b))
        data.extend(row)
    (OUT_DIR / "argb32_alpha.bin").write_bytes(data)

    # 5. CLUT8 high-contrast dark-slate/navy/teal/violet checkerboard (320x40, 2x X-scale)
    chk_colors = [
        (28, 36, 72), (56, 84, 148), (36, 92, 96), (76, 44, 112),
    ]
    chk_indices = []
    for r, g, b in chk_colors:
        idx = luts[256][((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)]
        chk_indices.append(max(1, idx))
    chk_data = bytearray()
    for y in range(40):
        by = y // 8
        row_bytes = bytearray()
        for x in range(320):
            bx = x // 12
            c_idx = chk_indices[(bx + by) % len(chk_indices)]
            row_bytes.append(c_idx)
        chk_data.extend(row_bytes)
    (OUT_DIR / "bg_checker_clut8.bin").write_bytes(chk_data)

    # Right-half checkerboard strip (192x40, 24 words/row, matching x=320..511 stride)
    chk_right = bytearray()
    for y in range(40):
        by = y // 8
        row_bytes = bytearray()
        for x in range(192):
            bx = (x + 320) // 12
            c_idx = chk_indices[(bx + by) % len(chk_indices)]
            row_bytes.append(c_idx)
        chk_right.extend(row_bytes)
    (OUT_DIR / "bg_checker_right.bin").write_bytes(chk_right)

    # 6. Clean 80x40 synthetic rainbow + white crosshair/border test graphic for Alpha tiles
    def make_alpha_tile_rgb(x, y):
        # White 2px border & diagonal crosshairs for sharp edge/alpha-step visibility
        if x < 2 or x >= 78 or y < 2 or y >= 38 or abs(x - y * 2) <= 1 or abs((79 - x) - y * 2) <= 1:
            return (255, 255, 255)
        # Vertical rainbow bands (R -> Y -> G -> C -> B -> M)
        t = (y * 6.0) / 40.0
        sec = int(t) % 6
        f = t - int(t)
        if sec == 0:   rgb = (255, int(255 * f), 20)
        elif sec == 1: rgb = (int(255 * (1 - f)), 255, 20)
        elif sec == 2: rgb = (20, 255, int(255 * f))
        elif sec == 3: rgb = (20, int(255 * (1 - f)), 255)
        elif sec == 4: rgb = (int(255 * f), 20, 255)
        else:          rgb = (255, 20, int(255 * (1 - f)))
        return rgb

    alpha_grad = [int((x / 79.0) * 255) for x in range(80)]

    # ARGB32 80x40 with 8-bit alpha gradient
    argb80 = bytearray()
    for y in range(40):
        for x in range(80):
            r, g, b = make_alpha_tile_rgb(x, y)
            argb80.extend(struct.pack(">BBBB", alpha_grad[x], r, g, b))
    (OUT_DIR / "argb32_alpha_80.bin").write_bytes(argb80)

    # CLUT8 80x40 for 50-50 / ADD
    clut8_80 = bytearray()
    for y in range(40):
        row_rgb = [make_alpha_tile_rgb(x, y) for x in range(80)]
        clut8_80.extend(enc.encode_row_64(row_rgb, 7, pal, luts))
    (OUT_DIR / "clut8_alpha_80.bin").write_bytes(clut8_80)

    # RGB565 80x40 (fmt=8) with 0xF81F transparent corners and 0x0000 black center bar
    rgb16_80 = bytearray()
    for y in range(40):
        row = bytearray()
        for x in range(80):
            if (x < 10 and y < 10) or (x >= 70 and y >= 30):
                code = 0xF81F  # transparent magic pink
            elif 28 <= x < 52 and 12 <= y < 28:
                code = 0x0000  # opaque pure black
            else:
                r, g, b = make_alpha_tile_rgb(x, y)
                code = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
                if code == 0xF81F:
                    code = 0xF81E
            row.extend(struct.pack(">H", code))
        rgb16_80.extend(row)
    (OUT_DIR / "rgb16_alpha_80.bin").write_bytes(rgb16_80)

    # HAM-Alpha 80x40 tiles (formats 32..38) with horizontal alpha gradient (0..255)
    for fmt in range(32, 39):
        hdata = bytearray()
        for y in range(40):
            row_rgb = [make_alpha_tile_rgb(x, y) for x in range(80)]
            hdata.extend(enc.encode_row_64(row_rgb, fmt, pal, luts, alpha_row=alpha_grad))
        (OUT_DIR / f"ha_{fmt:02d}.bin").write_bytes(hdata)

    print("Generated bins/ successfully.")


if __name__ == "__main__":
    main()
