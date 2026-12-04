import struct
import pathlib
from PIL import Image
import sprite_encoders as enc

IMG_PATH = pathlib.Path(r"C:\Users\Papa\.gemini\antigravity\brain\16653b04-3e22-41cd-81b8-a1c6cb3c45c9\.user_uploaded\media_1795945464968_8bd56022.jpg")
OUT_DIR = pathlib.Path(r"d:\programmier_ordner\FPGA\NanoMig\mister\tests\sprite_640x512\full_bins")
OUT_DIR.mkdir(parents=True, exist_ok=True)


def main():
    src = Image.open(IMG_PATH).convert("RGB")
    assert src.size == (640, 512), f"Expected 640x512, got {src.size}"

    pal_bytes = pathlib.Path(r"d:\programmier_ordner\FPGA\NanoMig\mister\tests\sprite_640x512\bins\palette.bin").read_bytes()
    pal = []
    for i in range(256):
        _, r, g, b = struct.unpack_from(">BBBB", pal_bytes, i * 4)
        pal.append((r, g, b))

    luts = enc.build_clut_luts(pal)
    px = src.load()
    FIELD_H = 246
    HALF_W = 320

    for fmt in range(20):
        if fmt == 19:
            # HAM08_D: single 640px sprite per field (no center seam)
            chunks = [bytearray() for _ in range(2)]  # EvenFull, OddFull
            for fy in range(FIELD_H):
                ye = 20 + fy * 2
                yo = 21 + fy * 2
                chunks[0].extend(enc.encode_row_64([px[x, ye] for x in range(640)], fmt, pal, luts))
                chunks[1].extend(enc.encode_row_64([px[x, yo] for x in range(640)], fmt, pal, luts))
        else:
            chunks = [bytearray() for _ in range(4)]  # EvenLeft, EvenRight, OddLeft, OddRight
            for fy in range(FIELD_H):
                ye = 20 + fy * 2
                yo = 21 + fy * 2
                chunks[0].extend(enc.encode_row_64([px[x, ye] for x in range(0, HALF_W)], fmt, pal, luts))
                chunks[1].extend(enc.encode_row_64([px[x, ye] for x in range(HALF_W, 640)], fmt, pal, luts))
                chunks[2].extend(enc.encode_row_64([px[x, yo] for x in range(0, HALF_W)], fmt, pal, luts))
                chunks[3].extend(enc.encode_row_64([px[x, yo] for x in range(HALF_W, 640)], fmt, pal, luts))
        # Pad each quarter to 32-byte alignment for d_data_ptr[4:0] == 0
        for c in chunks:
            rem = len(c) % 32
            if rem:
                c.extend(b"\x00" * (32 - rem))
        out_path = OUT_DIR / f"full_{fmt:02d}.bin"
        out_path.write_bytes(b"".join(chunks))
        print(f"Wrote {out_path.name}: {out_path.stat().st_size} bytes")


if __name__ == "__main__":
    main()
