'''Export xcresult attachments using stable screenshot names.'''
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

LANGUAGES = ('en', 'zh-Hans', 'zh-Hant', 'ja')
PAGES = ('01-home', '02-editor', '03-result', '04-batch', '05-delivery')
SHOT_NAME = re.compile(r'^(store-(?:en|zh-Hans|zh-Hant|ja)-\d{2}-[a-z-]+)(?=[_.]|$)')


def name_attachments(folder):
    manifest = folder / 'manifest.json'
    if not manifest.is_file():
        return []
    named = []
    for test in json.loads(manifest.read_text(encoding='utf-8')):
        for attachment in test['attachments']:
            match = SHOT_NAME.match(attachment.get('suggestedHumanReadableName') or '')
            name = attachment['exportedFileName']
            if not match or '/' in name or '\\' in name or Path(name).suffix.lower() != '.png':
                continue
            source = folder / name
            if not source.is_file():
                continue
            target = folder / (match[1] + '.png')
            if source != target:
                shutil.copy2(source, target)
            named.append(target)
    return named


def main(result, output, require_store=False):
    folder = Path(output)
    folder.mkdir(parents=True, exist_ok=True)
    subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', result,
                    '--output-path', str(folder)], check=True)
    named = name_attachments(folder)
    if require_store:
        expected = {f'store-{lang}-{page}.png' for lang in LANGUAGES for page in PAGES}
        counts = {p.name for p in named}
        if counts != expected or len(named) != len(expected):
            sys.exit(f'Expected exactly 20 store attachments. Missing: {sorted(expected - counts)}')
    elif not list(folder.rglob('*.png')):
        sys.exit('No PNG screenshot attachments were exported.')
    print(f'Exported {len(named)} named screenshots to {folder}')



EFFECT_SAMPLES = (
    'low-light-noise',
    'fast-texture-pan',
    'portrait-1080x1920',
    '60-fps',
    'fine-text',
    '61-second-video',
)
EFFECT_NAME = re.compile(r'^effect-([a-z0-9-]+)(?=[_.\s]|$)')
EFFECT_OUTPUTS = {f'effect-{sample}.png' for sample in EFFECT_SAMPLES} | {'effect.json'}


def export_effect_manifest(source, destination):
    '''Extract effect evidence independently of the store screenshot bundle.'''
    manifest = json.loads((source / 'manifest.json').read_text(encoding='utf-8'))
    files = {}
    for test in manifest:
        for attachment in test.get('attachments', []):
            match = EFFECT_NAME.match(attachment.get('suggestedHumanReadableName') or '')
            if not match:
                continue
            sample = match[1]
            name = 'effect.json' if sample == 'summary' else f'effect-{sample}.png'
            if name not in EFFECT_OUTPUTS:
                continue
            if name in files:
                raise ValueError(f'Duplicate effect attachment: {name}')
            filename = attachment['exportedFileName']
            file = source / filename
            if (Path(filename).name != filename or '/' in filename or '\\' in filename
                    or not file.resolve().is_relative_to(source.resolve())):
                raise ValueError(f'Invalid effect attachment path: {filename}')
            if name.endswith('.png'):
                with file.open('rb') as stream:
                    header = stream.read(24)
                    complete = False
                    if file.stat().st_size >= 45:
                        stream.seek(-12, 2)
                        complete = stream.read(12) == b'\x00\x00\x00\x00IEND\xaeB\x60\x82'
                if not complete or header[:8] != b'\x89PNG\r\n\x1a\n' or header[12:16] != b'IHDR':
                    raise ValueError(f'Expected effect PNG: {name}')
            files[name] = file
    if missing := EFFECT_OUTPUTS - files.keys():
        raise ValueError('Missing effect attachments: ' + ', '.join(sorted(missing)))

    rows = json.loads(files['effect.json'].read_text(encoding='utf-8'))
    required = {'sample', 'originalBytes', 'outputBytes', 'target', 'passed', 'metric', 'errorValue'}
    if not isinstance(rows, list) or len(rows) != len(EFFECT_SAMPLES):
        raise ValueError('Expected exactly one effect result per sample')
    for row in rows:
        if (not isinstance(row, dict) or not required <= row.keys()
                or not isinstance(row['sample'], str)
                or not isinstance(row['target'], str) or not row['target'].strip()
                or type(row['passed']) is not bool):
            raise ValueError('Invalid effect result')
        for field in ('originalBytes', 'outputBytes'):
            size = row[field]
            if size is None and not row['passed']:
                continue
            if type(size) is not int or size <= 0:
                raise ValueError(f'Invalid size in effect result: {field}')
        value = row['errorValue']
        if value is not None or row['passed']:
            if type(value) not in (int, float) or not math.isfinite(value) or not row['metric']:
                raise ValueError('Invalid effect metric')
    if {row['sample'] for row in rows} != set(EFFECT_SAMPLES):
        raise ValueError('Unexpected or duplicated sample in effect.json')

    folder = destination / 'effect'
    folder.mkdir(parents=True, exist_ok=True)
    for name, file in files.items():
        shutil.copy2(file, folder / name)
    return set(files)


def export_effects(result, destination):
    with tempfile.TemporaryDirectory(prefix='effect-attachments-') as folder:
        raw = Path(folder) / 'attachments'
        subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(result),
                        '--output-path', str(raw)], check=True)
        return export_effect_manifest(raw, destination)


if __name__ == '__main__' and '--effects' in sys.argv:
    if len(sys.argv) != 4 or sys.argv[3] != '--effects':
        sys.exit('Usage: export_shots.py <unit.xcresult> <output-directory> --effects')
    print(f'Exported {len(export_effects(Path(sys.argv[1]), Path(sys.argv[2])))} effect attachments')
    sys.exit(0)


if __name__ == '__main__':
    main(*sys.argv[1:3], require_store='--store' in sys.argv[3:])
