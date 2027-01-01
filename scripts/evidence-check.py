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


def check_workspace_title():
    visible = runpy.run_path('scripts/check-titles.py')['workspace_title']
    for scale in (2, 3):
        for dark in (False, True):
            ink, paper = (255, 0) if dark else (0, 255)
            clear = [paper] * (84 * scale)
            behind = [ink] * (84 * scale)
            glyphs = ([paper] * 9 + [ink] * 3) * (7 * scale)
            lines = [glyphs] * (11 * scale)
            assert visible(lines, scale, dark)
            assert not visible(lines, scale, not dark)
            assert not visible([clear] * (24 * scale), scale, dark)
            split = [behind] * (12 * scale) + [clear] * (12 * scale)
            assert not visible(split, scale, dark)
            assert not visible(split + lines[:5 * scale], scale, dark)
            stripe = [ink] * (41 * scale) + [paper] * (43 * scale)
            assert not visible([stripe] * (14 * scale), scale, dark)
            assert not visible([glyphs, clear] * (12 * scale), scale, dark)


check_workspace_title()
check()
print('Synthetic evidence boundaries and PNG integrity passed')
