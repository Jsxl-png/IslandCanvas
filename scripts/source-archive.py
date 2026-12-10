#!/usr/bin/env python3
"""Create and re-read a source ZIP with per-file SHA-256, not just ZIP CRC.
Usage: python3 scripts/source-archive.py /path/IslandCanvas-source.zip
Uses tracked files only; commit or stage new source files before running.
"""
import hashlib, json, pathlib, subprocess, sys, zipfile
root = pathlib.Path(__file__).resolve().parents[1]
output = pathlib.Path(sys.argv[1]).resolve()
output.parent.mkdir(parents=True, exist_ok=True)
paths = subprocess.check_output(['git', '-C', str(root), 'ls-files', '-z']).decode().split('\0')
manifest, content = {}, {}
for rel in sorted(p for p in paths if p):
    path = root / rel
    assert not path.is_symlink(), f'Source symlink not expected: {rel}'
    data = path.read_bytes()
    assert len(data) == path.stat().st_size, f'File size changed: {rel}'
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
    assert archive.testzip() is None
    for rel, record in manifest.items():
        data = archive.read('IslandCanvas/' + rel)
        assert len(data) == record['size']
        assert hashlib.sha256(data).hexdigest() == record['sha256']
print(json.dumps({'source_archive': str(output), 'verified_files': len(manifest),
                  'sha256': hashlib.sha256(output.read_bytes()).hexdigest()}, indent=2))
