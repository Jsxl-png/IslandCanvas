#!/usr/bin/env python3
"""Validate package layout, both CPU slices, minimum OS and ad-hoc signature presence.
This is a static check, not a device installation or runtime test.
"""
import json, pathlib, plistlib, struct, subprocess, sys, tempfile


def macho_slices(blob):
    magic = struct.unpack_from('>I', blob)[0]
    if magic == 0xcafebabe:
        count = struct.unpack_from('>I', blob, 4)[0]
        result = []
        for i in range(count):
            cpu, sub, off, size, align = struct.unpack_from('>IIIII', blob, 8 + i * 20)
            result.append(blob[off:off + size])
        return result
    if magic == 0xcafebabf:
        count = struct.unpack_from('>I', blob, 4)[0]
        return [blob[off:off + size] for cpu, sub, off, size, align, reserved in
                (struct.unpack_from('>IIQQII', blob, 8 + i * 32) for i in range(count))]
    return [blob]


def inspect_macho(path):
    records = []
    for data in macho_slices(path.read_bytes()):
        magic, cpu, sub, typ, ncmds, sizeofcmds, flags, reserved = struct.unpack_from('<8I', data)
        assert magic == 0xfeedfacf and cpu == 0x100000c, (path, 'not arm64 Mach-O')
        arch = 'arm64e' if sub & 0xffffff == 2 else 'arm64'
        offset = 32
        minimum, signature, dependencies = None, False, []
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', data, offset)
            assert size >= 8 and offset + size <= len(data), 'Invalid load command'
            if cmd == 0x32:
                platform, minos = struct.unpack_from('<II', data, offset + 8)
                assert platform == 2, 'Expected iOS platform'
                minimum = minos
            elif cmd == 0x25:
                minimum = struct.unpack_from('<I', data, offset + 8)[0]
            elif cmd == 0x1d:
                sigoff, sigsize = struct.unpack_from('<II', data, offset + 8)
                signature = sigsize > 0 and sigoff + sigsize <= len(data)
            elif cmd in (0xc, 0x80000018, 0x8000001f):
                str_off = struct.unpack_from('<I', data, offset + 8)[0]
                dependencies.append(data[offset + str_off:offset + size].split(b'\0')[0].decode())
            offset += size
        assert minimum == 15 << 16, (path, arch, 'minimum OS', minimum)
        assert signature, (path, arch, 'missing LC_CODE_SIGNATURE')
        records.append(dict(arch=arch, minos='15.0', signature=True, dependencies=dependencies))
    assert sorted(x['arch'] for x in records) == ['arm64', 'arm64e'], (path, 'missing CPU slice')
    return records


def check(scheme, deb):
    assert scheme in ('rootless', 'roothide')
    with tempfile.TemporaryDirectory(prefix='islandcanvas-package-') as tmp:
        root = pathlib.Path(tmp)
        subprocess.run(['dpkg-deb', '-x', str(deb), str(root)], check=True)
        arch = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Architecture'], text=True).strip()
        version = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Version'], text=True).strip()
        assert version == '0.1.0~beta10', ('Wrong Debian version', version)
        assert arch == ('iphoneos-arm64' if scheme == 'rootless' else 'iphoneos-arm64e'), arch
        prefix = root / 'var/jb' if scheme == 'rootless' else root
        assert prefix.is_dir()
        library = prefix / 'Library'
        dylib = library / 'MobileSubstrate/DynamicLibraries/IslandCanvas.dylib'
        bundle = library / 'PreferenceBundles/IslandCanvasPrefs.bundle'
        prefs = bundle / 'IslandCanvasPrefs'
        entry_icon = library / 'PreferenceLoader/Preferences/IslandCanvas.png'
        bundle_icon = bundle / 'IslandCanvas.png'
        for file in (dylib, prefs, bundle / 'Root.plist', bundle / 'Expanded.plist', bundle / 'Info.plist', bundle_icon, entry_icon,
                     library / 'MobileSubstrate/DynamicLibraries/IslandCanvas.plist',
                     library / 'PreferenceLoader/Preferences/IslandCanvas.plist'):
            assert file.is_file() and file.stat().st_size > 0, str(file)
        info = plistlib.loads((bundle / 'Info.plist').read_bytes())
        assert info['NSPrincipalClass'] == 'ICRootListController'
        assert info['CFBundleExecutable'] == 'IslandCanvasPrefs'
        plistlib.loads((bundle / 'Root.plist').read_bytes())
        expanded = plistlib.loads((bundle / 'Expanded.plist').read_bytes())
        keys = {item['key'] for item in expanded['items'] if 'key' in item}
        assert 'expandedEnabled' in keys and 'expandedMode' not in keys and all(k.startswith('expanded') for k in keys), 'Expanded keys not isolated'
        entry_filter = plistlib.loads((library / 'MobileSubstrate/DynamicLibraries/IslandCanvas.plist').read_bytes())
        assert set(entry_filter['Filter']['Bundles']) == {'com.apple.springboard', 'com.apple.MediaRemoteUI'}, 'Incorrect process filter'
        assert info['CFBundleShortVersionString'] == '0.1.0-beta.10', 'Wrong Preferences display version'
        assert info['CFBundleVersion'] == '10', 'Wrong Preferences build'
        for marker in (b'ICExpandedState', b'ICExpandedMediaView', b'MRUActivityNowPlayingView', b'bridge-request.plist'):
            for binary in macho_slices(dylib.read_bytes()):
                assert marker in binary, ('Expanded integration missing in slice', marker)
        assert b'ICExpandedListController' in prefs.read_bytes(), 'Expanded preferences class missing'
        loader = plistlib.loads((library / 'PreferenceLoader/Preferences/IslandCanvas.plist').read_bytes())
        assert loader['entry']['bundle'] == 'IslandCanvasPrefs'
        assert loader['entry']['icon'] == info['CFBundleIconFile'] == 'IslandCanvas.png'
        assert loader['entry']['label'] == info['CFBundleDisplayName'] == '鹏的灵动岛跳舞'
        source_root = pathlib.Path(__file__).resolve().parents[1]
        for scale in (1, 2, 3):
            suffix = '' if scale == 1 else f'@{scale}x'
            name = f'IslandCanvas{suffix}.png'
            small = (bundle / name).read_bytes()
            assert small == (entry_icon.parent / name).read_bytes() == (source_root / 'prefs/Resources' / name).read_bytes(), 'Icon mismatch'
            assert small[:8] == b'\x89PNG\r\n\x1a\n', 'Not a PNG'
            assert struct.unpack('>IIBB', small[16:26]) == (29*scale, 29*scale, 8, 2), 'Settings icon not 29pt'
        assert bundle_icon.read_bytes() != (source_root / 'branding/icon.png').read_bytes(), 'Raw store icon used in Settings'
        fields = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Name', 'Author', 'Maintainer'], text=True)
        assert 'Name: 鹏的灵动岛跳舞' in fields and 'Author: Pgg' in fields and 'Maintainer: Pgg' in fields, fields
        binaries = {str(p.relative_to(prefix)): inspect_macho(p) for p in (dylib, prefs)}
        print(json.dumps(dict(package=deb.name, scheme=scheme, architecture=arch,
                              static_checks='passed; no device test', binaries=binaries), indent=2))


if __name__ == '__main__':
    scheme, *files = sys.argv[1:]
    assert files, 'Provide scheme and .deb paths'
    for file in files:
        check(scheme, pathlib.Path(file).resolve())
