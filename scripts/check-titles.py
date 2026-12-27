"""Detect a blank inline navigation title on the two fixed simulator sizes.

The accessibility tree still contained Today when a toolbar covered every
glyph. Check visible ink separately from the functional UI tests. Decode
only the top rows of our own sanitized synthetic PNGs, without image tools.
"""
import struct
import sys
import zlib
from pathlib import Path


def ink(path):
    data = path.read_bytes()
    width, height, depth, mode, compression, filtering, interlace = struct.unpack_from(">2I5B", data, 16)
    if (depth, compression, filtering, interlace) != (8, 0, 0, 0) or mode not in (2, 6):
        raise ValueError("Unexpected pixel format")
    top, bottom, scale = {(1206, 2622): (186, 321, 3), (750, 1334): (40, 144, 2)}[width, height]
    channels = 3 if mode == 2 else 4
    stride = width * channels
    offset = 8
    compressed = bytearray()
    while offset < len(data):
        size = struct.unpack_from(">I", data, offset)[0]
        if data[offset + 4:offset + 8] == b"IDAT":
            compressed.extend(data[offset + 8:offset + 8 + size])
        offset += 12 + size
    raw = zlib.decompressobj().decompress(compressed, (stride + 1) * bottom)
    previous = bytearray(stride)
    pixels = []
    for y in range(bottom):
        base = y * (stride + 1)
        method = raw[base]
        line = bytearray(raw[base + 1:base + stride + 1])
        if method > 4:
            raise ValueError("Unexpected row filter")
        if method:
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                above = previous[i]
                if method == 4:
                    corner = previous[i - channels] if i >= channels else 0
                    p = left + above - corner
                    a, b, c = abs(p - left), abs(p - above), abs(p - corner)
                    predictor = left if a <= b and a <= c else (above if b <= c else corner)
                elif method == 3:
                    predictor = (above + left) // 2
                else:
                    predictor = left if method == 1 else above
                line[i] = (line[i] + predictor) & 255
        if y >= top:
            middle = width // 2
            pixels.extend(line[(middle - 42 * scale) * channels:(middle + 42 * scale) * channels:channels])
        previous = line
    # Check both polarities to accommodate dark appearance and bold text.
    return min(sum(v < 90 for v in pixels), sum(v > 170 for v in pixels)) // (scale * scale)


if __name__ == "__main__":
    for image in sys.argv[1:]:
        coverage = ink(Path(image))
        print("Navigation title contrast area", Path(image).name, coverage)
        if coverage < 40:
            sys.exit("UI-C08: missing visible inline title")
