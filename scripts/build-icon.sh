#!/bin/sh
# build-icon.sh -- regenerate assets/icon/AquaTeX.icns from AquaTeX.svg.
#
# Requires macOS `sips` (transparent SVG rasterization) and `python3`.
# Produces legacy 16/32/48/128 px ICNS chunks with masks for Puma 10.1 /
# Tiger 10.4 plus modern PNG chunks for newer systems.  Run automatically by
# build.sh and deploy-ppc.sh on the modern host when these tools are present.
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SVG=${AQX_ICON_SVG:-$ROOT/assets/icon/AquaTeX.svg}
OUT=${AQX_ICON_OUT:-$ROOT/assets/icon/AquaTeX.icns}

if [ ! -f "$SVG" ]; then
    echo "error: icon SVG not found: $SVG" >&2
    exit 1
fi
if ! command -v sips >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    echo "error: sips and python3 are required to build the icon" >&2
    exit 1
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/aqx-icon.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

sips -s format png "$SVG" --out "$TMP/source.png" >/dev/null
for s in 16 32 48 128 256 512; do
    sips -z "$s" "$s" "$TMP/source.png" --out "$TMP/icon-$s.png" >/dev/null
done

python3 - "$TMP" "$OUT" <<'PY'
import struct, sys, zlib
from pathlib import Path

tmp = Path(sys.argv[1])
out_path = Path(sys.argv[2])

def read_png(path):
    data = path.read_bytes()
    if data[:8] != b'\x89PNG\r\n\x1a\n':
        raise SystemExit('not a PNG: %s' % path)
    pos = 8
    idat = bytearray()
    w = h = bd = ct = None
    while pos < len(data):
        ln, typ = struct.unpack('>I4s', data[pos:pos+8])
        pos += 8
        chunk = data[pos:pos+ln]
        pos += ln + 4
        if typ == b'IHDR':
            w, h, bd, ct, comp, filt, inter = struct.unpack('>IIBBBBB', chunk)
            if bd != 8 or inter != 0 or ct not in (2, 6):
                raise SystemExit('unsupported PNG format in %s' % path)
        elif typ == b'IDAT':
            idat += chunk
        elif typ == b'IEND':
            break
    bpp = 4 if ct == 6 else 3
    raw = zlib.decompress(bytes(idat))
    stride = w * bpp
    out = bytearray()
    prev = bytearray(stride)
    p = 0
    for _ in range(h):
        f = raw[p]
        p += 1
        row = bytearray(raw[p:p+stride])
        p += stride
        if f == 1:
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 255
        elif f == 2:
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + pr) & 255
        out += row
        prev = row
    rgba = bytearray(w * h * 4)
    if bpp == 4:
        rgba[:] = out
    else:
        for i in range(w * h):
            rgba[i*4:i*4+3] = out[i*3:i*3+3]
            rgba[i*4+3] = 255
    return w, h, bytes(rgba)

def rle_channel(vals):
    out = bytearray()
    i, n = 0, len(vals)
    while i < n:
        j = i + 1
        while j < n and vals[j] == vals[i] and j - i < 130:
            j += 1
        if j - i >= 3:
            out.append(j - i + 125)
            out.append(vals[i])
            i = j
            continue
        start = i
        while i < n and i - start < 128:
            k = i + 1
            while k < n and vals[k] == vals[i] and k - i < 3:
                k += 1
            if k - i >= 3 and i > start:
                break
            if k - i >= 3 and i == start:
                break
            i += 1
        lit = vals[start:i]
        if not lit:
            lit = vals[i:i+1]
            i += 1
        out.append(len(lit) - 1)
        out.extend(lit)
    return bytes(out)

def legacy_payload(rgba, w, h, it32):
    n = w * h
    r = rle_channel(bytes(rgba[i*4] for i in range(n)))
    g = rle_channel(bytes(rgba[i*4+1] for i in range(n)))
    b = rle_channel(bytes(rgba[i*4+2] for i in range(n)))
    prefix = b'\0\0\0\0' if it32 else b''
    return prefix + r + g + b

def mask_payload(rgba, w, h):
    return bytes(rgba[i*4+3] for i in range(w*h))

def chunk(typ, payload):
    return typ.encode('ascii') + struct.pack('>I', len(payload) + 8) + payload

chunks = []
# Legacy Mac OS X 10.1/10.4 icon family (RGB RLE + uncompressed masks).
for size, rgb_t, mask_t, is_it32 in (
    (16, 'is32', 's8mk', False),
    (32, 'il32', 'l8mk', False),
    (48, 'ih32', 'h8mk', False),
    (128, 'it32', 't8mk', True),
):
    w, h, rgba = read_png(tmp / ('icon-%d.png' % size))
    chunks.append(chunk(rgb_t, legacy_payload(rgba, w, h, is_it32)))
    chunks.append(chunk(mask_t, mask_payload(rgba, w, h)))

# Modern PNG chunks for newer Mac OS X versions (ignored by 10.1/10.4).
for typ, size in (('ic07', 128), ('ic08', 256), ('ic09', 512)):
    png = (tmp / ('icon-%d.png' % size)).read_bytes()
    chunks.append(chunk(typ, png))

body = b''.join(chunks)
icns = b'icns' + struct.pack('>I', len(body) + 8) + body
out_path.write_bytes(icns)
print('Built %s (%d bytes)' % (out_path, len(icns)))
PY
