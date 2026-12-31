"""Prints a BMP (24 or 32 bits, as SDL saves it) as a PNG at half size: for the pictures in the build log."""
import struct, sys, zlib
d = open(sys.argv[1], "rb").read()
off, = struct.unpack_from("<I", d, 10)
w, h, _, bpp = struct.unpack_from("<iiHH", d, 18)
n = bpp // 8; stride = (w * n + 3) & ~3; up = h > 0; h = abs(h)
rows = b""
for y in range(0, h - 1, 2):
    o = off + ((h - 1 - y) if up else y) * stride
    r = d[o:o + w * n]
    line = bytearray(w // 2 * 3)
    for c in range(3):
        line[c::3] = r[2 - c::2 * n][:w // 2]
    rows += b"\0" + bytes(line)
def chunk(t, b): return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w // 2, len(rows) // (w // 2 * 3 + 1), 8, 2, 0, 0, 0))
                        + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))
