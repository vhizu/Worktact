"""Reject signed, unexpected or sensitive payloads and simulator builds."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

app = Path('Payload/Worktact.app')
info = plistlib.loads((app / 'Info.plist').read_bytes())
expected = {
    'CFBundleIdentifier': 'app.worktact.local',
    'CFBundleSupportedPlatforms': ['iPhoneOS'],
    'MinimumOSVersion': '26.0',
    'UIDeviceFamily': [1],
    'UISupportedInterfaceOrientations': ['UIInterfaceOrientationPortrait'],
}
wrong = [field for field, value in expected.items() if info.get(field) != value]
if wrong:
    sys.exit('Unexpected device metadata fields: ' + ', '.join(wrong))
bad = re.compile(rb'(?i)-----BEGIN|github_pat_|gh[pousr]_[0-9a-z]{15}|[a-z0-9_.+-]+@[a-z0-9.-]+\.[a-z]{2,}|/Us' +
                 rb'ers/(?!runner/)|[A-Z]:\\Us' + rb'ers\\', re.S)
for path in app.rglob('*'):
    if path.is_symlink() or path.name in ('_CodeSignature', 'embedded.mobileprovision'):
        sys.exit('Forbidden bundle item')
    if path.is_dir():
        continue
    if path.name not in ('Worktact', 'Info.plist', 'PkgInfo', 'PrivacyInfo.xcprivacy',
                         'Localizable.strings', 'Localizable.stringsdict', 'Assets.car'):
        sys.exit('Unexpected file type in app')
    data = path.read_bytes()
    if bad.search(data) or data.startswith(b'SQLite format 3'):
        sys.exit('Unexpected content in app')
binary = str(app / 'Worktact')
if subprocess.check_output(['lipo', '-archs', binary]).strip() != b'arm64':
    sys.exit('Wrong architecture')
if b'LC_CODE_SIGNATURE' in subprocess.check_output(['otool', '-l', binary]):
    sys.exit('Unexpected code signature')
print('Unsigned arm64 device bundle checked')
