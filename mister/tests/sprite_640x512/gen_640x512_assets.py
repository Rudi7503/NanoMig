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

    # 1. All 20 formats for 96x30 overview tiles
    px = tile_im.load()
    rows_96 = [[px[x, y] for x in range(96)] for y in range(30)]
    for fmt in range(20):
        data = bytearray()
        for row in rows_96:
            data.extend(enc.encode_row_64(row, fmt, pal, luts))
        (OUT_DIR / f"fmt_{fmt:02d}.bin").write_bytes(data)

    # 2. Small 64x30 RGB16
    spx = small_im.load()
    data = bytearray()
    for y in range(30):
        data.extend(enc.encode_row_64([spx[x, y] for x in range(64)], 15, pal, luts))
    (OUT_DIR / "small_rgb16.bin").write_bytes(data)

    # 3. Hero 128x128 RGB16
    hpx = hero_crop.load()
    data = bytearray()
    for y in range(128):
        data.extend(enc.encode_row_64([hpx[x, y] for x in range(128)], 15, pal, luts))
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
    print("Generated bins/ successfully.")


if __name__ == "__main__":
    main()
