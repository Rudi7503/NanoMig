import struct
import sys

WORD64_PX = {
    0: 64, 1: 32, 2: 21, 3: 16, 4: 12, 5: 10, 6: 9, 7: 8,
    8: 4, 9: 2,
    16: 16, 17: 16, 18: 14, 19: 14, 20: 12, 21: 12, 22: 10, 23: 10,
    24: 8, 25: 8, 26: 5, 27: 4,
    32: 10, 33: 8, 34: 8, 35: 8, 36: 6, 37: 4, 38: 4,
}

HAM_ALPHA_BITS = {
    32: 2,
    33: 3,
    34: 4,
    35: 4,
    36: 4,
    37: 4,
    38: 4,
}


def get_word64_px(fmt: int) -> int:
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
    return code, r5 << 3, g5 << 3, b5 << 3


def _enc_ham16_554x2(r, g, b, ar, ag, ab, allow_delta=True):
    """Encode 16-bit HAM16: Bit 15=0 -> RGB555 anchor; Bit 15=1 -> 5-5-4x2 turbo delta."""
    anc_code, ar_a, ag_a, ab_a = _enc_anc16_555(r, g, b)
    best_err = abs(r - ar_a) + abs(g - ag_a) + abs(b - ab_a)
    best_code = anc_code
    best_rgb = (ar_a, ag_a, ab_a)
    if allow_delta:
        for turbo, mult in ((0, 4), (1, 16)):
            dr = max(-16, min(15, round((r - ar) / mult)))
            dg = max(-16, min(15, round((g - ag) / mult)))
            db = max(-8, min(7, round((b - ab) / (mult * 2))))
            nr = clamp8(ar + dr * mult)
            ng = clamp8(ag + dg * mult)
            nb_ = clamp8(ab + db * mult * 2)
            e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
            if e < best_err:
                best_err = e
                best_code = 0x8000 | (turbo << 14) | ((dr & 0x1F) << 9) | ((dg & 0x1F) << 4) | (db & 0xF)
                best_rgb = (nr, ng, nb_)
    return best_code, best_rgb[0], best_rgb[1], best_rgb[2]


def _enc_ham_sub(bw, r, g, b, ar, ag, ab, get_clut, pal, is_first_px, pure_delta=False):
    """Encode one HAM03/04/05/06/08/12 pixel following HAM-DATEIFORMAT.md."""
    if bw == 3:
        best_c, best_err, best_rgb = 0, 999999, (ar, ag, ab)
        for c in range(0, 4):
            pr, pg, pb = pal[c]
            e = abs(r - pr) + abs(g - pg) + abs(b - pb)
            if e < best_err:
                best_err, best_c, best_rgb = e, c, (pr, pg, pb)
        if not is_first_px:
            for c in range(4, 8):
                dr = 8 if (c & 2) else -8
                dg = 8 if (c & 1) else -8
                nr, ng, nb_ = clamp8(ar + dr), clamp8(ag + dg), clamp8(ab + dr)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err, best_c, best_rgb = e, c, (nr, ng, nb_)
        return best_c, best_rgb[0], best_rgb[1], best_rgb[2]

    if bw == 4:
        idx = get_clut(r, g, b, 8)
        pr, pg, pb = pal[idx]
        best_c, best_err, best_rgb = idx, abs(r - pr) + abs(g - pg) + abs(b - pb), (pr, pg, pb)
        if not is_first_px:
            sr, nr = _best_1bit_delta(ar, r, 8)
            sg, ng = _best_1bit_delta(ag, g, 8)
            sb, nb_ = _best_1bit_delta(ab, b, 8)
            e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
            if e < best_err:
                best_c = 0x8 | (sr << 2) | (sg << 1) | sb
                best_rgb = (nr, ng, nb_)
        return best_c, best_rgb[0], best_rgb[1], best_rgb[2]

    if bw == 5:
        idx = get_clut(r, g, b, 16)
        pr, pg, pb = pal[idx]
        best_c, best_err, best_rgb = idx, abs(r - pr) + abs(g - pg) + abs(b - pb), (pr, pg, pb)
        if not is_first_px:
            for turbo, mult in ((0, 4), (1, 16)):
                sr, nr = _best_1bit_delta(ar, r, mult)
                sg, ng = _best_1bit_delta(ag, g, mult)
                sb, nb_ = _best_1bit_delta(ab, b, mult)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err = e
                    best_c = 0x10 | (turbo << 3) | (sr << 2) | (sg << 1) | sb
                    best_rgb = (nr, ng, nb_)
        return best_c, best_rgb[0], best_rgb[1], best_rgb[2]

    if bw == 6:
        if pure_delta:
            best_c, best_err, best_rgb = 0, 999999, (ar, ag, ab)
            for tm, mult in ((0, 1), (1, 4), (2, 8), (3, 16)):
                sr, nr = _best_1bit_delta(ar, r, mult)
                sg, ng = _best_two_delta(ag, g, mult)
                sb, nb_ = _best_1bit_delta(ab, b, mult)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err = e
                    best_c = (tm << 4) | (sr << 3) | (sg << 1) | sb
                    best_rgb = (nr, ng, nb_)
            return best_c, best_rgb[0], best_rgb[1], best_rgb[2]
        idx = get_clut(r, g, b, 32)
        pr, pg, pb = pal[idx]
        best_c, best_err, best_rgb = idx, abs(r - pr) + abs(g - pg) + abs(b - pb), (pr, pg, pb)
        if not is_first_px:
            for turbo, mult in ((0, 4), (1, 16)):
                sr, nr = _best_1bit_delta(ar, r, mult)
                sg, ng = _best_two_delta(ag, g, mult)
                sb, nb_ = _best_1bit_delta(ab, b, mult)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err = e
                    best_c = 0x20 | (turbo << 4) | (sr << 3) | (sg << 1) | sb
                    best_rgb = (nr, ng, nb_)
        return best_c, best_rgb[0], best_rgb[1], best_rgb[2]

    if bw == 8:
        if pure_delta:
            best_c, best_err, best_rgb = 0, 999999, (ar, ag, ab)
            for tm, mult in ((0, 1), (1, 4), (2, 8), (3, 16)):
                sr, nr = _best_two_delta(ar, r, mult)
                sg, ng = _best_two_delta(ag, g, mult)
                sb, nb_ = _best_two_delta(ab, b, mult)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err = e
                    best_c = (tm << 6) | (sr << 4) | (sg << 2) | sb
                    best_rgb = (nr, ng, nb_)
            return best_c, best_rgb[0], best_rgb[1], best_rgb[2]
        idx = get_clut(r, g, b, 128)
        pr, pg, pb = pal[idx]
        best_c, best_err, best_rgb = idx, abs(r - pr) + abs(g - pg) + abs(b - pb), (pr, pg, pb)
        if not is_first_px:
            for turbo, mult in ((0, 4), (1, 16)):
                sr, nr = _best_two_delta(ar, r, mult)
                sg, ng = _best_two_delta(ag, g, mult)
                sb, nb_ = _best_two_delta(ab, b, mult)
                e = abs(r - nr) + abs(g - ng) + abs(b - nb_)
                if e < best_err:
                    best_err = e
                    best_c = 0x80 | (turbo << 6) | (sr << 4) | (sg << 2) | sb
                    best_rgb = (nr, ng, nb_)
        return best_c, best_rgb[0], best_rgb[1], best_rgb[2]

    # bw == 12
    anc_c, ar_a, ag_a, ab_a = _enc_anc12(r, g, b)
    best_c, best_err, best_rgb = anc_c, abs(r - ar_a) + abs(g - ag_a) + abs(b - ab_a), (ar_a, ag_a, ab_a)
    if (not pure_delta) and (not is_first_px):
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
    return best_c, best_rgb[0], best_rgb[1], best_rgb[2]


HAM_SEQ = {
    16: (5, 3),
    17: (6, 3, 4, 3),
    18: (5, 4, 5, 4, 5, 4, 5),
    19: (6, 4, 5, 4, 5, 4, 4),
    20: (6, 5, 5),
    21: (6, 4, 6, 5, 6, 5),
    22: (8, 5, 8, 6, 5),
    23: (8, 6, 6, 6, 6),
    24: (8,),
    25: (12, 6, 8, 6),
    26: (16, 12, 12, 12, 12),
    27: (16,),
    32: (6, 3, 5, 3, 5),
    33: (6, 4),
    34: (6, 3, 4, 3),
    35: (5, 3),
    36: (8, 6, 6),
    37: (12,),
    38: (16, 8),
}


def encode_row_64(row_rgb, fmt, pal, luts=None, alpha_row=None):
    """Encode one row of (r, g, b) tuples into self-contained 64-bit containers (fmt 0..38)."""
    w = len(row_rgb)
    eff_ha = HAM_ALPHA_BITS.get(fmt, 0)
    wpx = get_word64_px(fmt)
    nw = (w + wpx - 1) // wpx

    def get_clut(r, g, b, max_slots):
        if luts is not None:
            return luts[max_slots][((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)]
        return nearest_clut_slow(r, g, b, pal, max_slots)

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
    elif fmt == 8:  # RGB565 (0xF81F = transparent)
        for r, g, b in row_rgb:
            code = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
            if code == 0xF81F:
                code = 0xF81E
            items.append((code, 16))
    elif fmt == 9:  # ARGB32
        for x, (r, g, b) in enumerate(row_rgb):
            a8 = 255 if alpha_row is None else clamp8(int(alpha_row[x]))
            items.append(((a8 << 24) | (r << 16) | (g << 8) | b, 32))
    else:
        seq = HAM_SEQ[fmt]
        pure_delta = (fmt in (25, 38))
        for x, (r, g, b) in enumerate(row_rgb):
            lx = x % wpx
            bw = seq[lx % len(seq)]
            if bw == 16:
                c, ar, ag, ab = _enc_ham16_554x2(r, g, b, ar, ag, ab, allow_delta=(x > 0))
            else:
                c, ar, ag, ab = _enc_ham_sub(
                    bw, r, g, b, ar, ag, ab, get_clut, pal,
                    is_first_px=(x == 0), pure_delta=pure_delta
                )
            items.append((c, bw))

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
