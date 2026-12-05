import struct
import sys

sys.path.insert(0, r"d:\programmier_ordner\FPGA\NanoMig\mister\tests\sprite_engine")
import sprite_ref_model as ref

WORD64_PX = {
    0: 64, 1: 32, 2: 21, 3: 16, 4: 12, 5: 10, 6: 9, 7: 8,
    8: 16, 9: 16, 10: 8, 11: 8, 12: 10, 13: 5, 14: 4,
    15: 4, 16: 2, 17: 10, 18: 8, 19: 8,
}

WORD64_PX_HAM_ALPHA = {
    8:  {0: 16, 2: 10, 3: 9, 4: 8},
    9:  {0: 16, 2: 10, 3: 8, 4: 8},
    10: {0:  8, 2:  6, 3: 5, 4: 5},
    11: {0:  8, 2:  6, 3: 5, 4: 5},
    12: {0: 10, 2:  7, 3: 6, 4: 5},
    13: {0:  5, 2:  4, 3: 4, 4: 3},
    14: {0:  4, 2:  3, 3: 3, 4: 3},
    17: {0: 10, 2:  7, 3: 6, 4: 5},
    18: {0:  8, 2:  6, 3: 5, 4: 5},
    19: {0:  8, 2:  6, 3: 5, 4: 5},
}


def get_word64_px(fmt: int, ham_alpha_bits: int = 0) -> int:
    if ham_alpha_bits in (2, 3, 4) and fmt in WORD64_PX_HAM_ALPHA:
        return WORD64_PX_HAM_ALPHA[fmt][ham_alpha_bits]
    return WORD64_PX[fmt]

TWO_LEVELS = (-2, -1, 1, 2)


def clamp8(v: int) -> int:
    return 0 if v < 0 else (255 if v > 255 else v)


def pack_bits_msb_64(items) -> bytes:
    """Pack list of (val, bw) MSB-first into an 8-byte (64-bit) container."""
    acc = 0
    nbits = 0
    out = bytearray()
    for val, bw in items:
        acc = (acc << bw) | (val & ((1 << bw) - 1))
        nbits += bw
        while nbits >= 8:
            nbits -= 8
            out.append((acc >> nbits) & 0xFF)
            acc &= (1 << nbits) - 1
    if nbits > 0:
        out.append((acc << (8 - nbits)) & 0xFF)
    return bytes(out[:8]).ljust(8, b"\x00")


def order_palette_farthest(raw_colors):
    """Order 255 RGB tuples via farthest-point sampling so every prefix 1..N spans the gamut."""
    rem = list(raw_colors)
    # Pick brightest color for slot 1 (great for CLUT1 foreground!)
    best_i = max(range(len(rem)), key=lambda i: rem[i][0] * 30 + rem[i][1] * 59 + rem[i][2] * 11)
    ordered = [(0, 0, 0), rem.pop(best_i)]
    min_d = [
        (r - ordered[1][0]) ** 2 + (g - ordered[1][1]) ** 2 + (b - ordered[1][2]) ** 2
        for (r, g, b) in rem
    ]
    while rem:
        idx = max(range(len(rem)), key=lambda i: min_d[i])
        c = rem.pop(idx)
        min_d.pop(idx)
        ordered.append(c)
        cr, cg, cb = c
        for i, (r, g, b) in enumerate(rem):
            d = (r - cr) ** 2 + (g - cg) ** 2 + (b - cb) ** 2
            if d < min_d[i]:
                min_d[i] = d
    return ordered


def build_clut_luts(pal):
    """Build fast 15-bit RGB555 -> palette index LUTs for CLUT2..CLUT8."""
    luts = {}
    for max_slots in (4, 8, 16, 32, 64, 128, 256):
        lut = bytearray(32768)
        sub_pal = pal[1:max_slots]
        for r5 in range(32):
            r = (r5 << 3) | (r5 >> 2)
            for g5 in range(32):
                g = (g5 << 3) | (g5 >> 2)
                for b5 in range(32):
                    b = (b5 << 3) | (b5 >> 2)
                    best_i = 1
                    best_d = 9999999
                    for idx, (pr, pg, pb) in enumerate(sub_pal, start=1):
                        d = (r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2
                        if d < best_d:
                            best_d = d
                            best_i = idx
                    lut[(r5 << 10) | (g5 << 5) | b5] = best_i
        luts[max_slots] = lut
    return luts


def nearest_clut_slow(r, g, b, pal, max_slots):
    best_i = 1
    best_d = 9999999
    for i in range(1, max_slots):
        pr, pg, pb = pal[i]
        d = (r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2
        if d < best_d:
            best_d = d
            best_i = i
    return best_i


def _best_two_delta(cur, tgt, mult):
    best_code = 0
    best_val = cur
    best_err = 999999
    for code, lvl in enumerate(TWO_LEVELS):
        v = clamp8(cur + lvl * mult)
        e = abs(v - tgt)
        if e < best_err:
            best_err = e
            best_code = code
            best_val = v
    return best_code, best_val


def _best_1bit_delta(cur, tgt, step):
    vp = clamp8(cur + step)
    vn = clamp8(cur - step)
    if abs(vp - tgt) <= abs(vn - tgt):
        return 1, vp
    return 0, vn


def _enc_anc12(r, g, b):
    r3, g4, b3 = r >> 5, g >> 4, b >> 5
    b10 = 1 if ((r >> 4) & 1) or ((b >> 4) & 1) else 0
    if (b10, r3, g4, b3) == (0, 0, 0, 0):
        b3 = 1
    code = (b10 << 10) | (r3 << 7) | (g4 << 3) | b3
    ar = ((r3 << 1) | b10) << 4
    ag = g4 << 4
    ab = ((b3 << 1) | b10) << 4
    return code, ar, ag, ab


def _enc_anc16_555(r, g, b):
    r5, g5, b5 = r >> 3, g >> 3, b >> 3
    code = (r5 << 10) | (g5 << 5) | b5
    if code == 0:
        code = 0x0421
        r5 = g5 = b5 = 1
    return code, r5 << 3, g5 << 3, b5 << 3


def encode_row_64(row_rgb, fmt, pal, luts=None, alpha_row=None, ham_alpha_bits=0):
    """Encode one row of (r, g, b) tuples into self-contained 64-bit containers."""
    w = len(row_rgb)
    eff_ha = ham_alpha_bits if (ham_alpha_bits in (2, 3, 4) and fmt in WORD64_PX_HAM_ALPHA) else 0
    wpx = get_word64_px(fmt, eff_ha)
    nw = (w + wpx - 1) // wpx

    def get_clut(r, g, b, max_slots):
        if luts is not None:
            return luts[max_slots][((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)]
        return nearest_clut_slow(r, g, b, pal, max_slots)

    # First encode all w pixels into (code, bw)
    items = []
    ar = ag = ab = 0

    if fmt <= 7:
        bpp = fmt + 1
        max_c = 1 << bpp
        for r, g, b in row_rgb:
            if bpp == 1:
                lum = (r * 30 + g * 59 + b * 11) // 100
                idx = 1 if lum > 110 else 0
            else:
                idx = get_clut(r, g, b, max_c)
            items.append((idx, bpp))

    elif fmt == 8:  # HAM04
        for x, (r, g, b) in enumerate(row_rgb):
            if (x & 7) == 0:
                idx = get_clut(r, g, b, 8)
                pr, pg, pb = pal[idx]
                err_anc = abs(r - pr) + abs(g - pg) + abs(b - pb)
            else:
                err_anc = 999999
            sr, nr = _best_1bit_delta(ar, r, 8)
            sg, ng = _best_1bit_delta(ag, g, 8)
            sb, nb_ = _best_1bit_delta(ab, b, 8)
            err_d = abs(r - nr) + abs(g - ng) + abs(b - nb_)
            if x == 0 or err_anc < err_d:
                idx = get_clut(r, g, b, 8)
                ar, ag, ab = pal[idx]
                items.append((idx, 4))
            else:
                ar, ag, ab = nr, ng, nb_
                items.append((0x8 | (sr << 2) | (sg << 1) | sb, 4))

    elif fmt == 9:  # HAM06: [6, 3, 4, 3]
        seq = (6, 3, 4, 3)
        for x, (r, g, b) in enumerate(row_rgb):
            lx = x % wpx
            bw = seq[lx & 3]
            if bw == 6:
                idx = get_clut(r, g, b, 32)
                pr, pg, pb = pal[idx]
                err_anc = abs(r - pr) + abs(g - pg) + abs(b - pb)
                # Try mult=4 and mult=16
                best_c = 0x20
                best_err = 999999
                best_rgb = (ar, ag, ab)
                for turbo, mult in ((0, 4), (1, 16)):
                    sr, nr = _best_1bit_delta(ar, r, mult)
                    sg, ng = _best_two_delta(ag, g, mult)
                    sb, nb_ = _best_1bit_delta(ab, b, mult)
                    e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                    if e < best_err:
                        best_err = e
                        best_c = 0x20 | (turbo << 4) | (sr << 3) | (sg << 1) | sb
                        best_rgb = (nr, ng, nb_)
                if x == 0 or err_anc <= best_err:
                    ar, ag, ab = pr, pg, pb
                    items.append((idx, 6))
                else:
                    ar, ag, ab = best_rgb
                    items.append((best_c, 6))
            elif bw == 3:
                best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
                for c in range(1, 4):  # palette anchor 1..3
                    pr, pg, pb = pal[c]
                    e = abs(r - pr) + abs(g - pg) + abs(b - pb)
                    if e < best_err:
                        best_err, best_c, best_rgb = e, c, (pr, pg, pb)
                for c in range(4, 8):  # delta (msb=1)
                    dr = 8 if (c & 2) else -8
                    dg = 8 if (c & 1) else -8
                    nr, ng, nb_ = clamp8(ar + dr), clamp8(ag + dg), clamp8(ab + dr)
                    e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                    if e < best_err:
                        best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                ar, ag, ab = best_rgb
                items.append((best_c, 3))
            else:  # bw == 4
                best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
                for c in range(1, 8):  # palette anchor 1..7
                    pr, pg, pb = pal[c]
                    e = abs(r - pr) + abs(g - pg) + abs(b - pb)
                    if e < best_err:
                        best_err, best_c, best_rgb = e, c, (pr, pg, pb)
                for c in range(8, 16):  # delta (msb=1)
                    nr = clamp8(ar + (8 if (c & 4) else -8))
                    ng = clamp8(ag + (8 if (c & 2) else -8))
                    nb_ = clamp8(ab + (8 if (c & 1) else -8))
                    e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                    if e < best_err:
                        best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                ar, ag, ab = best_rgb
                items.append((best_c, 4))

    elif fmt == 10:  # HAM08
        for x, (r, g, b) in enumerate(row_rgb):
            idx = get_clut(r, g, b, 128)
            pr, pg, pb = pal[idx]
            err_anc = abs(r - pr) + abs(g - pg) + abs(b - pb)
            best_c, best_err, best_rgb = 0x80, 999999, (ar, ag, ab)
            for turbo, mult in ((0, 4), (1, 16)):
                sr, nr = _best_two_delta(ar, r, mult)
                sg, ng = _best_two_delta(ag, g, mult)
                sb, nb_ = _best_two_delta(ab, b, mult)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err = e
                    best_c = 0x80 | (turbo << 6) | (sr << 4) | (sg << 2) | sb
                    best_rgb = (nr, ng, nb_)
            if x == 0 or err_anc < best_err:
                ar, ag, ab = pr, pg, pb
                items.append((idx, 8))
            else:
                ar, ag, ab = best_rgb
                items.append((best_c, 8))

    elif fmt in (11, 18):  # HAM12_686 / HAM12_686D: [12, 6, 8, 6]
        seq = (12, 6, 8, 6)
        for x, (r, g, b) in enumerate(row_rgb):
            lx = x % wpx
            bw = seq[lx & 3]
            if bw == 12:
                code, ar, ag, ab = _enc_anc12(r, g, b)
                items.append((code, 12))
            elif bw == 6:
                if fmt == 11:
                    best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
                    for turbo, mult in ((0, 4), (1, 16)):
                        sr, nr = _best_1bit_delta(ar, r, mult)
                        sg, ng = _best_two_delta(ag, g, mult)
                        sb, nb_ = _best_1bit_delta(ab, b, mult)
                        c = 0x20 | (turbo << 4) | (sr << 3) | (sg << 1) | sb
                        e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                        if e < best_err:
                            best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                    ar, ag, ab = best_rgb
                    items.append((best_c, 6))
                else:
                    best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
                    for tm, mult in ((0, 1), (1, 4), (2, 8), (3, 16)):
                        sr, nr = _best_1bit_delta(ar, r, mult)
                        sg, ng = _best_two_delta(ag, g, mult)
                        sb, nb_ = _best_1bit_delta(ab, b, mult)
                        c = (tm << 4) | (sr << 3) | (sg << 1) | sb
                        if c == 0:
                            continue
                        e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                        if e < best_err:
                            best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                    ar, ag, ab = best_rgb
                    items.append((best_c, 6))
            else:  # bw == 8
                if fmt == 11:
                    best_c, best_err, best_rgb = 0x80, 999999, (ar, ag, ab)
                    for turbo, mult in ((0, 4), (1, 16)):
                        sr, nr = _best_two_delta(ar, r, mult)
                        sg, ng = _best_two_delta(ag, g, mult)
                        sb, nb_ = _best_two_delta(ab, b, mult)
                        c = 0x80 | (turbo << 6) | (sr << 4) | (sg << 2) | sb
                        e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                        if e < best_err:
                            best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                    ar, ag, ab = best_rgb
                    items.append((best_c, 8))
                else:
                    best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
                    for tm, mult in ((0, 1), (1, 4), (2, 8), (3, 16)):
                        sr, nr = _best_two_delta(ar, r, mult)
                        sg, ng = _best_two_delta(ag, g, mult)
                        sb, nb_ = _best_two_delta(ab, b, mult)
                        c = (tm << 6) | (sr << 4) | (sg << 2) | sb
                        if c == 0:
                            continue
                        e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                        if e < best_err:
                            best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                    ar, ag, ab = best_rgb
                    items.append((best_c, 8))

    elif fmt in (12, 17):  # HAM12_5555 / HAM12_5D: [12, 5, 5, 5, 5]
        for x, (r, g, b) in enumerate(row_rgb):
            lx = x % wpx
            if (lx % 5) == 0:
                code, ar, ag, ab = _enc_anc12(r, g, b)
                items.append((code, 12))
            else:
                best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
                if fmt == 12:
                    for turbo, mult in ((0, 4), (1, 16)):
                        sr, nr = _best_1bit_delta(ar, r, mult)
                        sg, ng = _best_1bit_delta(ag, g, mult)
                        sb, nb_ = _best_1bit_delta(ab, b, mult)
                        c = 0x10 | (turbo << 3) | (sr << 2) | (sg << 1) | sb
                        e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                        if e < best_err:
                            best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                else:
                    for turbo, mult in ((0, 4), (1, 16)):
                        sr, nr = _best_1bit_delta(ar, r, mult)
                        sg, ng = _best_two_delta(ag, g, mult)
                        sb, nb_ = _best_1bit_delta(ab, b, mult)
                        c = (turbo << 4) | (sr << 3) | (sg << 1) | sb
                        if c == 0:
                            continue
                        e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                        if e < best_err:
                            best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
                ar, ag, ab = best_rgb
                items.append((best_c, 5))

    elif fmt == 13:  # HAM16_12x4: [16, 12, 12, 12, 12]
        for x, (r, g, b) in enumerate(row_rgb):
            lx = x % wpx
            if (lx % 5) == 0:
                code, ar, ag, ab = _enc_anc16_555(r, g, b)
                items.append((code, 16))
            else:
                best_c, best_err, best_rgb = 0x800, 999999, (ar, ag, ab)
                for turbo, mult in ((0, 4), (1, 16)):
                    dr = max(-4, min(3, round((r - ar) / mult)))
                    dg = max(-8, min(7, round((g - ag) / mult)))
                    db = max(-4, min(3, round((b - ab) / mult)))
                    nr, ng, nb_ = clamp8(ar + dr * mult), clamp8(ag + dg * mult), clamp8(ab + db * mult)
                    e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                    if e < best_err:
                        best_err = e
                        best_c = 0x800 | (turbo << 10) | ((dr & 0x7) << 7) | ((dg & 0xF) << 3) | (db & 0x7)
                        best_rgb = (nr, ng, nb_)
                ar, ag, ab = best_rgb
                items.append((best_c, 12))

    elif fmt == 14:  # HAM16_DIR
        for r, g, b in row_rgb:
            code, ar, ag, ab = _enc_anc16_555(r, g, b)
            items.append((code, 16))

    elif fmt == 15:  # RGB16
        for r, g, b in row_rgb:
            code = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
            if code == 0:
                code = 0x0821
            items.append((code, 16))

    elif fmt == 16:  # ARGB32
        for r, g, b in row_rgb:
            items.append((0xFF000000 | (r << 16) | (g << 8) | b, 32))

    elif fmt == 19:  # HAM08_D
        for r, g, b in row_rgb:
            best_c, best_err, best_rgb = 1, 999999, (ar, ag, ab)
            for tm, mult in ((0, 1), (1, 4), (2, 8), (3, 16)):
                sr, nr = _best_two_delta(ar, r, mult)
                sg, ng = _best_two_delta(ag, g, mult)
                sb, nb_ = _best_two_delta(ab, b, mult)
                c = (tm << 6) | (sr << 4) | (sg << 2) | sb
                if c == 0:
                    continue
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
            ar, ag, ab = best_rgb
            items.append((best_c, 8))

    # Pack into nw 64-bit (8-byte) containers
    if eff_ha > 0:
        max_q = (1 << eff_ha) - 1
        packed_items = []
        for x, (code, bw) in enumerate(items):
            a8 = 255 if alpha_row is None else clamp8(int(alpha_row[x]))
            aq = (a8 * max_q + 127) // 255
            packed_items.append((aq, eff_ha))
            packed_items.append((code, bw))
        src_items = packed_items
        stride = wpx * 2
    else:
        src_items = items
        stride = wpx

    out = bytearray()
    for w_idx in range(nw):
        chunk = src_items[w_idx * stride : (w_idx + 1) * stride]
        out.extend(pack_bits_msb_64(chunk))
    return bytes(out)
