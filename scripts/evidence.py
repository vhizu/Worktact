"""Export only explicit synthetic simulator screenshots. Drop ancillary PNG chunks."""
import json
import struct
from pathlib import Path

base = Path('out/attachments')
out = Path('out/evidence')
out.mkdir(exist_ok=True)
for test in json.loads((base / 'manifest.json').read_text()):
    for item in test['attachments']:
        for screen in ('welcome', 'editor', 'today', 'settings'):
            if not item.get('suggestedHumanReadableName', '').startswith('synthetic-' + screen):
                continue
            path = base / item['exportedFileName']
            if path.parent != base or path.suffix.lower() != '.png' or path.is_symlink():
                raise ValueError('Unexpected evidence format')
            data = path.read_bytes()
            if data[:8] != bytes.fromhex('89504e470d0a1a0a'):
                raise ValueError('Not PNG')
            clean = bytearray(data[:8])
            index = 8
            while index < len(data):
                size = struct.unpack_from('>I', data, index)[0] + 12
                if index + size > len(data):
                    raise ValueError('Truncated PNG')
                if data[index+4:index+8] in (b'IHDR', b'PLTE', b'IDAT', b'IEND', b'tRNS', b'sRGB'):
                    clean.extend(data[index:index+size])
                index += size
            (out / (screen + '.png')).write_bytes(clean)
