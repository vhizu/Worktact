"""Reject signed, unexpected or sensitive payloads and simulator builds."""
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

app = Path('Payload/Worktact.app')
info = plistlib.loads((app / 'Info.plist').read_bytes())
expected = {
    'CFBundleIdentifier': 'app.worktact.local',
    'CFBundleVersion': os.environ['GITHUB_RUN_NUMBER'],
    'CFBundleShortVersionString': '1.0',
    'CFBundleExecutable': 'Worktact',
    'CFBundleSupportedPlatforms': ['iPhoneOS'],
    'MinimumOSVersion': '26.0',
    'UIDeviceFamily': [1],
    'UISupportedInterfaceOrientations': ['UIInterfaceOrientationPortrait'],
    'NSCameraUsageDescription': 'Сделайте снимок, чтобы прикрепить его к записи, объекту или форме в Worktact.',
}
wrong = [field for field, value in expected.items() if info.get(field) != value]
if wrong:
    sys.exit('Unexpected device metadata fields: ' + ', '.join(wrong))
if any(key.endswith('UsageDescription') and key != 'NSCameraUsageDescription' for key in info):
    sys.exit('Unexpected permission prompt')
bad = re.compile(rb'(?i)-----BEGIN|github_pat_|gh[pousr]_[0-9a-z]{15}|[a-z0-9_.+-]+@[a-z0-9.-]+\.[a-z]{2,}|/Us' +
                 rb'ers/(?!runner/)|[A-Z]:\\Us' + rb'ers\\', re.S)
allowed = {
    'Info.plist', 'Worktact', 'PkgInfo',
    'ru.lproj/Localizable.strings', 'en.lproj/Localizable.strings',
    'ru.lproj/InfoPlist.strings', 'en.lproj/InfoPlist.strings',
    'GRDB_GRDB.bundle/Info.plist', 'GRDB_GRDB.bundle/PrivacyInfo.xcprivacy'
}
found = set()
for path in app.rglob('*'):
    if path.is_symlink() or path.name in ('_CodeSignature', 'embedded.mobileprovision'):
        sys.exit('Forbidden bundle item')
    name = path.relative_to(app).as_posix()
    if path.is_dir():
        if name not in ('ru.lproj', 'en.lproj', 'GRDB_GRDB.bundle'):
            sys.exit('Unexpected directory in app')
        continue
    if name not in allowed or not path.is_file():
        sys.exit('Unexpected file type in app')
    found.add(name)
    data = path.read_bytes()
    if bad.search(data) or data.startswith(b'SQLite format 3'):
        sys.exit('Unexpected content in app')
if found != allowed:
    sys.exit('Incomplete device bundle')
catalog = Path(__file__).resolve().parents[1] / 'Worktact/Resources/Localizable.xcstrings'
strings = json.loads(catalog.read_text(encoding='utf-8'))['strings']
camera = json.loads(catalog.with_name('InfoPlist.xcstrings').read_text(encoding='utf-8'))['strings']
if set(camera) != {'NSCameraUsageDescription'}:
    sys.exit('Unexpected permission localization')
for language in ('en', 'ru'):
    prompts = plistlib.loads((app / (language + '.lproj') / 'InfoPlist.strings').read_bytes())
    if prompts != {key: item['localizations'][language]['stringUnit']['value'] for key, item in camera.items()}:
        sys.exit('Unexpected camera localization')
    compiled = plistlib.loads((app / (language + '.lproj') / 'Localizable.strings').read_bytes())
    translated = {key: item['localizations'][language]['stringUnit']['value'] for key, item in strings.items()}
    if compiled != translated:
        sys.exit('Compiled localization does not match source')
print('Verified all compiled RU and EN string units:', 2 * len(strings))
binary = str(app / 'Worktact')
if subprocess.check_output(['lipo', '-archs', binary]).strip() != b'arm64':
    sys.exit('Wrong architecture')
if b'LC_CODE_SIGNATURE' in subprocess.check_output(['otool', '-l', binary]):
    sys.exit('Unexpected code signature')
print('Unsigned arm64 device bundle checked')
