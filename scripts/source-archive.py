#!/usr/bin/env python3
"""Create and re-read a source ZIP with per-file SHA-256, not just ZIP CRC.
Usage: python3 scripts/source-archive.py /path/IslandCanvas-source.zip
Uses tracked files only; the worktree and index must both be clean.
Validation uses explicit failures, including under python3 -O.
"""
import hashlib, json, pathlib, subprocess, sys, zipfile


def require(condition, message):
    if not condition:
        raise SystemExit(message)


root = pathlib.Path(__file__).resolve().parents[1]
output = pathlib.Path(sys.argv[1]).resolve()
status = subprocess.check_output(
    ['git', '-C', str(root), 'status', '--porcelain', '--untracked-files=all'],
    text=True).strip()
if status:
    raise SystemExit('Refusing source archive from a dirty worktree; commit or clean all tracked/untracked changes first.')
output.parent.mkdir(parents=True, exist_ok=True)
paths = subprocess.check_output(['git', '-C', str(root), 'ls-files', '-z']).decode().split('\0')
manifest, content = {}, {}
for rel in sorted(p for p in paths if p):
    path = root / rel
    require(not path.is_symlink(), f'Source symlink not expected: {rel}')
    require(path.resolve() != output, f'Output must not overwrite source: {rel}')
    data = path.read_bytes()
    require(len(data) == path.stat().st_size, f'File size changed: {rel}')
    content[rel] = data
    manifest[rel] = {'size': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
metadata = json.dumps({'format': 1, 'files': manifest}, ensure_ascii=False, indent=2).encode()
with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
    for rel, data in content.items():
        info = zipfile.ZipInfo('IslandCanvas/' + rel)
        info.external_attr = (root / rel).stat().st_mode << 16
        info.compress_type = zipfile.ZIP_DEFLATED
        archive.writestr(info, data)
    archive.writestr('IslandCanvas/SOURCE-MANIFEST.json', metadata)
with zipfile.ZipFile(output) as archive:
    require(archive.testzip() is None, 'Source ZIP CRC check failed')
    expected_names = {'IslandCanvas/' + rel for rel in manifest}
    expected_names.add('IslandCanvas/SOURCE-MANIFEST.json')
    names = archive.namelist()
    require(len(names) == len(expected_names) and set(names) == expected_names,
            'Source ZIP contains missing, duplicate or unexpected entries')
    require(archive.read('IslandCanvas/SOURCE-MANIFEST.json') == metadata,
            'Source ZIP manifest differs from the checked file list')
    for rel, record in manifest.items():
        data = archive.read('IslandCanvas/' + rel)
        require(len(data) == record['size'], f'Archived file size changed: {rel}')
        require(hashlib.sha256(data).hexdigest() == record['sha256'],
                f'Archived file digest changed: {rel}')
print(json.dumps({'source_archive': str(output), 'verified_files': len(manifest),
                  'sha256': hashlib.sha256(output.read_bytes()).hexdigest()}, indent=2))
