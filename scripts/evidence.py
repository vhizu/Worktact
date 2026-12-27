"""Export only explicit synthetic simulator screenshots. Drop ancillary PNG chunks."""
import json
import struct
import sys
from pathlib import Path

name = sys.argv[1]
if name not in ('Tests', 'Compact'):
    raise ValueError('Unknown suite')
base = Path('out') / (name + '-attachments')
out = Path('out/evidence')
out.mkdir(exist_ok=True)
screens = ('welcome', 'editor', 'today', 'settings', 'english', 'cards', 'schedule', 'earnings',
           'workspace', 'modules', 'dark', 'light', 'system', 'discard',
           'active', 'break', 'finish', 'completed', 'summary', 'builder', 'review', 'calendar',
           'multiple', 'targetA', 'restTarget', 'readyB', 'afterB', 'selected', 'returnedA', 'history', 'correction',
           'custom', 'split', 'apply', 'consent', 'upcoming', 'totals', 'projection', 'intervals',
           'payRules', 'payInput', 'template', 'field', 'typeInput', 'typeBase', 'monthDetail', 'cycleMonth',
           'financeNight', 'financeUnpaid', 'financeDiscard', 'financeFixed', 'financePiece', 'financeCombined',
           'financeDeduction', 'financeVersions', 'financeConflict', 'financeResolved', 'financePeriod',
           'financeHourly', 'financeReceipt', 'financeSalary', 'financeEffective', 'financeRestored', 'financeHistory',
           'financeFutureReplacement', 'financeFutureWithdrawal',
           'wsStructure', 'wsTrial', 'wsEmpty', 'wsTyping', 'wsBinding', 'wsRevision', 'wsDone', 'wsOld',
           'wsFilter', 'wsExport', 'wsRepeat', 'wsArchive', 'wsArchivedEntry')
exported = set()
for test in json.loads((base / 'manifest.json').read_text()):
    for item in test['attachments']:
        for screen in screens:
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
            (out / (name + '-' + screen + '.png')).write_bytes(clean)
            exported.add(screen)
print(name, 'synthetic screens:', len(exported), 'of', len(screens))
if exported != set(screens):
    sys.exit('Missing screens: ' + ', '.join(sorted(set(screens) - exported)))
