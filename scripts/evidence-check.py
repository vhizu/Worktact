"""Exercise screenshot naming and stripping with a generated, single-pixel PNG."""
import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import struct
import sys
import tempfile
import zlib


def chunk(kind, payload=b''):
    return struct.pack('>I', len(payload)) + kind + payload + struct.pack('>I', zlib.crc32(kind + payload))


@contextlib.contextmanager
def isolated():
    cwd, args = os.getcwd(), sys.argv
    with tempfile.TemporaryDirectory() as folder:
        try:
            os.chdir(folder)
            yield
        finally:
            os.chdir(cwd)
            sys.argv = args


def check():
    script = Path('scripts/evidence.py').resolve()
    plan = runpy.run_path(str(script.with_name('ui-plan.py')))
    image = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0))
             + chunk(b'tEXt', b'Fixture\x00Drop this')
             + chunk(b'IDAT', zlib.compress(b'\0\0\0\0')) + chunk(b'IEND'))
    with isolated():
        base = Path('out/Tests-attachments')
        base.mkdir(parents=True)
        target = Path('out/evidence')
        items = [{'suggestedHumanReadableName': name, 'exportedFileName': 'pixel.png'} for name in (
            'synthetic-wsArchivedEntry_0.png', 'synthetic-welcomeExtra.png', 'synthetic-financeNight.png',
            'synthetic-today', 'synthetic-today2', 'unsolicited'
        )]
        (base / 'manifest.json').write_text(json.dumps([{'attachments': items}]))
        sys.argv = [str(script), 'Tests']
        (base / 'pixel.png').write_bytes(image)
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                runpy.run_path(str(script))
        except SystemExit as error:
            assert str(error).startswith('Missing screens: ')
            assert 'wsArchive' in str(error).split(': ')[1].split(', ')
        else:
            raise AssertionError('A partial manifest must fail')
        assert {p.name for p in target.iterdir()} == {
            'Tests-wsArchivedEntry.png', 'Tests-financeNight.png', 'Tests-today.png'
        }
        assert b'Drop this' not in (target / 'Tests-today.png').read_bytes()
        duplicate = dict(items[3], suggestedHumanReadableName='synthetic-today_1.png')
        (base / 'manifest.json').write_text(json.dumps([{'attachments': items}, {'attachments': [duplicate]}]))
        try:
            runpy.run_path(str(script))
        except ValueError as error:
            assert str(error) == 'Duplicate evidence attachment'
        else:
            raise AssertionError('Duplicate proof accepted')
        (base / 'manifest.json').write_text(json.dumps([{'attachments': items}]))
        for invalid in (image[:-12], image[:-1], image[:-1] + bytes([image[-1] ^ 1]), image + b'extra'):
            (base / 'pixel.png').write_bytes(invalid)
            try:
                runpy.run_path(str(script))
            except ValueError:
                continue
            raise AssertionError('Invalid evidence accepted')
        (base / 'pixel.png').write_bytes(image)
        for group, names in plan['SCREENS'].items():
            sys.argv = [str(script), 'Tests', group]
            records = [dict(suggestedHumanReadableName='synthetic-' + name, exportedFileName='pixel.png')
                       for name in names]
            (base / 'manifest.json').write_text(json.dumps([{'attachments': records}]))
            with contextlib.redirect_stdout(io.StringIO()):
                runpy.run_path(str(script))
            for invalid in [records[1:], records + records[:1], records + [items[4]]]:
                (base / 'manifest.json').write_text(json.dumps([{'attachments': invalid}]))
                try:
                    with contextlib.redirect_stdout(io.StringIO()):
                        runpy.run_path(str(script))
                except (SystemExit, ValueError):
                    continue
                raise AssertionError('Accepted missing, duplicate or unassigned evidence')


check()
print('Synthetic evidence boundaries and PNG integrity passed')
