#!/usr/bin/env python3
"""Record interactive control declarations/families, not runtime instance counts."""
import argparse
import json
import plistlib
import re
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
pattern = re.compile(r'\b(CaptureChoice|CaptureSegments|CaptureSlider|CaptureColorWell|CapturePanelButton|CapturePopup|CaptureNativeSegments|CaptureNativeSlider|CapturePanelField|RecorderView|ShareImageButton|Button|Menu|Picker|Stepper|Toggle|TextField|TextEditor|NSButton|NSPopUpButton|NSSlider|NSSegmentedControl|NSTextField|NSMenuItem)\s*[({]')
recipes = {
    'CaptureChoice': 'choice/native-menu', 'CapturePopup': 'choice/native-menu',
    'CaptureSegments': 'segments', 'CaptureNativeSegments': 'segments',
    'CaptureSlider': 'slider', 'CaptureNativeSlider': 'slider',
    'CaptureColorWell': 'color/system-popover', 'CapturePanelField': 'field/native-editor',
    'CapturePanelButton': 'button/primary-or-secondary', 'TextField': 'field/shared-style',
    'TextEditor': 'text/system-editor', 'RecorderView': 'shortcut-recorder',
    'ShareImageButton': 'button/system-share', 'Toggle': 'toggle/system',
    'Stepper': 'stepper/system', 'Picker': 'choice/system-menu-radio', 'Menu': 'menu/system-tracking',
    'NSMenuItem': 'menu/system-item', 'NSButton': 'toggle-or-color-chip/native',
    'NSTextField': 'field/system-dialog', 'Button': 'button/shared-or-explicit-plain'
}
entries=[]
for path in sorted((ROOT/'Sources/Capture').glob('*.swift')):
    if 'Checks' in path.stem or path.stem == 'StudioControls': continue
    text=path.read_text(); lines=text.splitlines()
    for match in pattern.finditer(text):
        kind=match.group(1); line=text.count('\n',0,match.start())+1
        fragment=lines[line-1].strip()
        if kind=='NSTextField' and 'labelWithString:' in fragment: continue
        entries.append(dict(file=str(path.relative_to(ROOT)),line=line,control=kind,recipe=recipes.get(kind,'native'),declaration=fragment[:280]))
release=plistlib.loads((ROOT/'Resources/Info.plist').read_bytes())['CFBundleShortVersionString']
payload=dict(schemaVersion=1,release=release,scope='Every interactive constructor declaration or repeated family in production UI; labels and component internals excluded. System file/share/alert dialogs keep native semantics. Plain cards/icons/rows have explicit hit areas and labels at call sites.',spec='docs/design/flow/README.md',declarations=entries)
encoded=json.dumps(payload,ensure_ascii=False,indent=2)+'\n'
output=ROOT/'docs/design/flow/controls.json'
args=argparse.ArgumentParser();args.add_argument('--check',action='store_true');opts=args.parse_args()
if opts.check:
    if output.read_text()!=encoded: raise SystemExit('Control inventory is stale; run scripts/ui-controls.py')
else: output.write_text(encoded)
print(f'UI inventory: {len(entries)} declarations/families across {len({x["file"] for x in entries})} files')
