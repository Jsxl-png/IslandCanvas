#!/usr/bin/env python3
"""Validate package layout, both CPU slices, minimum OS and ad-hoc signature presence.
This is a static check, not a device installation or runtime test.
"""
import hashlib, json, pathlib, plistlib, re, stat, struct, subprocess, sys, tempfile

NOTIFICATION_ASSETS = {
    'ListIcon.png': (29, 'f46fc830df4918dbb4fab272b5e6e22e9db5eccc56e5b0634cfb8633d4285a58'),
    'ListIcon@2x.png': (58, 'df6cd116886220292bfd5f41ec61358aff272e7b31b38881c5da767d7fb8731b'),
    'ListIcon@3x.png': (87, 'b284cef04653ef63db26085877b1628fe8ddebdc59ce34f590d367ad9044bc2d'),
    'avatar.png': (60, '4a400f2dc4e0ee9fedded9d439187a1cb181cd019cb51d312a2c00ff3bf70c12'),
    'avatar@2x.png': (120, 'a1f54ffbd9c7987283793bcac4781e4529cc78fe3faee397589a01f44de3437e'),
    'avatar@3x.png': (180, 'd66358a2e83ca62c5e736ec373b19e8411c6f1cc0fc7cf46c6b006db1f7bc691'),
    'custom-icon.png': (96, '3f79dabd8378e21316d661bdfc86cab7c4e39b42aed6f7e24bc32090631e9225'),
    'custom-icon@2x.png': (192, '011f0c77b3e42a34d76cec41df5020d0d602350ff1340fc541b488299d19997a'),
    'custom-icon@3x.png': (288, '2d320acf57cb572ab9f227f5f59b2b88437016b63dd0f5ee0c9e2e023a142d37'),
}
NOTIFICATION_NOTICE_SHA256 = '63c7dc5434574031c0251e013959263f8ce119385689bc8eaa4f97ffc1fa30e2'


def require(condition, message='Package contract failed'):
    # Explicit checks remain active under python -O.
    if not condition:
        raise ValueError(message)


def check_home_settings(document):
    require(isinstance(document, dict) and isinstance(document.get('items'), list), 'Invalid homepage')
    require(document.get('title') == '鹏的灵动岛跳舞', 'Homepage branding changed')
    routes = [
        ('Compact', '右侧波形独立设置'),
        ('Expanded', '展开波形独立设置'),
        ('ExpandedAlbumStyle', '展开专辑独立设置'),
        ('AlbumStyle', '专辑样式独立设置'),
        ('RecordingStyle', '录屏样式独立设置'),
        ('VideoBackground', '视频背景独立设置'),
        ('NotificationFlight', '通知弹幕独立设置'),
    ]
    require(all(isinstance(item, dict) for item in document['items']), 'Invalid homepage item')
    links = [item for item in document['items'] if item.get('cell') == 'PSLinkCell']
    require([(item.get('detail'), item.get('label'), item.get('ICHomeIcon')) for item in links] ==
            [('IC' + route + 'ListController', label, route) for route, label in routes],
            'Wrong homepage labels/order/routes/icons')
    require(not any('key' in item or 'action' in item for item in document['items']),
            'Homepage must remain navigation-only')


def check_postinst(path, expected=None):
    require(path.is_file() and not path.is_symlink(), 'Missing regular control/postinst')
    mode = stat.S_IMODE(path.stat().st_mode)
    require(mode & 0o111 == 0o111 and not mode & 0o022, 'postinst must be executable and not group/world-writable')
    data = path.read_bytes()
    text = data.decode('utf-8')
    require(text.startswith('#!/bin/sh\n'), 'postinst must use POSIX sh')
    require('case "${1:-}" in\n    configure) ;;\n    *) exit 0 ;;\nesac' in text,
            'postinst must be configure-only')
    require(re.findall(r'^refresh_host (\w+)$', text, re.M) == ['Preferences', 'MediaRemoteUI', 'SpringBoard'],
            'postinst must refresh exactly the three fixed hosts once')
    require(text.count('"$killall_path" -TERM "$1"') == 1, 'Only bounded TERM is allowed')
    require(not re.search(r'\b(?:kill|pkill|killall5|reboot|ldrestart|sbreload|launchctl|eval|exec|while|until|for)\b|-(?:9|KILL)\b',
                          '\n'.join(line for line in text.splitlines() if not line.lstrip().startswith('#'))),
            'Dangerous or unbounded process action')
    require(text.rstrip().endswith('exit 0'), 'Absent host must not fail installation')
    if expected is not None:
        require(data == expected.read_bytes(), 'Packaged postinst differs from audited source')
    return hashlib.sha256(data).hexdigest()


def check_plist_resource(resource, expected):
    require(resource.is_file() and not resource.is_symlink() and resource.stat().st_size > 0,
            ('Missing regular decoration resource', resource.name))
    parsed = plistlib.loads(resource.read_bytes())
    source = plistlib.loads(expected.read_bytes())
    require(isinstance(parsed, dict) and isinstance(parsed.get('items'), list),
            ('Invalid decoration resource', resource.name))
    # Theos converts staged XML plists to binary on macOS. Compare the entire
    # parsed document in one canonical encoding, not its transport bytes.
    # Canonical serialization preserves BOOL/integer/real types, unlike ==.
    require(plistlib.dumps(parsed, fmt=plistlib.FMT_XML, sort_keys=True) ==
            plistlib.dumps(source, fmt=plistlib.FMT_XML, sort_keys=True),
            ('Packaged decoration resource differs from source', resource.name))
    return parsed


def check_video_settings(document):
    """Check static controls; selection IDs/allow-list belong to dynamic routes."""
    require(isinstance(document, dict) and isinstance(document.get('items'), list),
            'Invalid independent video settings document')
    items = document['items']
    require(all(isinstance(item, dict) for item in items), 'Invalid video settings item')
    expected_defaults = {
        'enabled': False, 'mainEnabled': True, 'compactEnabled': True,
        'expandedEnabled': True, 'sideEnabled': False, 'notificationEnabled': False,
        'lockScreenEnabled': False, 'hideWhenLocked': True, 'hideBlackPill': True,
        'glassEnabled': False, 'loopEnabled': True, 'opacity': 1.0,
        'diagnosticLogging': False, 'triggerMode': 0,
    }
    controls = [item for item in items if 'key' in item]
    require(len(controls) == len(expected_defaults) and
            {item['key'] for item in controls} == set(expected_defaults),
            'Independent video interactive settings keys missing, duplicated or unexpected')
    for item in controls:
        key = item['key']
        expected = expected_defaults[key]
        value = item.get('default')
        require(type(value) is type(expected) and value == expected,
                ('Independent video default mismatch', key))
        require(item.get('defaults') == 'com.jsxl.islandcanvas.videobackground' and
                item.get('get') == 'readPreferenceValue:' and
                item.get('set') == 'setPreferenceValue:specifier:',
                ('Independent video preference domain/accessors mismatch', key))
    actions = {item['action'] for item in items if 'action' in item}
    require({'openAppPicker', 'openMainLibrary', 'openCompactLibrary', 'openExpandedLibrary',
             'openSideLibrary', 'openLockScreenLibrary',
             'openMainMaterialDirectory', 'openCompactMaterialDirectory', 'openExpandedMaterialDirectory',
             'openSideMaterialDirectory', 'openLockScreenMaterialDirectory', 'reloadConfiguration'} <= actions,
            'Independent video dynamic settings routes missing from packaged plist')
    # selectedApps and the three selected IDs are intentionally not plist controls.
    # Their validated writers are reached through the app picker/library routes.
    return document


def check_control_center_video_settings(document):
    """The CC controls only store intent; runtime attachment is deliberately gated."""
    require(isinstance(document, dict) and isinstance(document.get('items'), list),
            'Invalid Control Center video settings document')
    items = document['items']
    controls = [item for item in items if 'key' in item]
    require(len(controls) == 1 and controls[0].get('key') == 'controlCenterEnabled' and
            controls[0].get('default') is False and
            controls[0].get('defaults') == 'com.jsxl.islandcanvas.videobackground' and
            controls[0].get('get') == 'readPreferenceValue:' and
            controls[0].get('set') == 'setPreferenceValue:specifier:',
            'Control Center video toggle must be isolated and default-off')
    actions = {item['action'] for item in items if 'action' in item}
    require({'openControlCenterLibrary', 'openControlCenterMaterialDirectory',
             'reloadConfiguration'} <= actions,
            'Control Center material settings routes missing')
    require('不会挂载背景' in str(items[0].get('footerText', '')),
            'Control Center page must disclose runtime host is not verified')
    return document


def check_notification_assets(bundle, source_root):
    source = source_root / 'prefs/Resources/NotificationFlight'
    staged = bundle / 'NotificationFlight'
    for name, (points, expected_sha256) in NOTIFICATION_ASSETS.items():
        source_file, staged_file = source / name, staged / name
        require(source_file.is_file() and not source_file.is_symlink(), ('Missing source notification asset', name))
        require(staged_file.is_file() and not staged_file.is_symlink(), ('Missing packaged notification asset', name))
        data = staged_file.read_bytes()
        require(data == source_file.read_bytes(), ('Packaged notification asset differs from source', name))
        require(hashlib.sha256(data).hexdigest() == expected_sha256, ('Notification asset identity mismatch', name))
        require(data.startswith(b'\x89PNG\r\n\x1a\n'), ('Notification asset is not PNG', name))
        require(struct.unpack('>II', data[16:24]) == (points, points), ('Notification asset dimensions mismatch', name))
    notice = source_root / 'ThirdParty/NotificationIconFlight/NOTICE.md'
    require(notice.is_file() and hashlib.sha256(notice.read_bytes()).hexdigest() == NOTIFICATION_NOTICE_SHA256,
            'ThirdParty notification NOTICE identity mismatch')


def check_notification_runtime_asset(library, source_root):
    relative = 'Library/MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png'
    packaged = library / 'MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png'
    source = source_root / 'layout' / relative
    require(packaged.parent.is_dir() and not packaged.parent.is_symlink(), 'Missing regular notification runtime bundle')
    require(packaged.is_file() and not packaged.is_symlink(), 'Missing regular notification runtime image')
    data = packaged.read_bytes()
    require(data.startswith(b'\x89PNG\r\n\x1a\n'), 'Runtime notification image is not PNG')
    require(data == source.read_bytes(), 'Runtime notification image differs from source')
    require(hashlib.sha256(data).hexdigest() == '8e29c3c8caa8e0314aa4a458dd361638263b3b2ab92c1ccd8524bea7a103b112',
            'Runtime notification image identity mismatch')


def check_notification_runtime_slice(binary):
    # Presence evidence only, never a claim that the hook ran on a device.
    for marker in (b'com.jsxl.islandcanvas.notificationflight',
                   b'com.jsxl.islandcanvas.notificationflight/changed',
                   b'IslandCanvasNotificationFlight.bundle',
                   b'postNotificationWithRequest:'):
        require(marker in binary, ('Notification runtime missing from tweak slice', marker))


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
        require(magic == 0xfeedfacf and cpu == 0x100000c, (path, 'not arm64 Mach-O'))
        arch = 'arm64e' if sub & 0xffffff == 2 else 'arm64'
        offset = 32
        minimum, signature, dependencies = None, False, []
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', data, offset)
            require(size >= 8 and offset + size <= len(data), 'Invalid load command')
            if cmd == 0x32:
                platform, minos = struct.unpack_from('<II', data, offset + 8)
                require(platform == 2, 'Expected iOS platform')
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
        require(minimum == 16 << 16, (path, arch, 'minimum OS', minimum))
        require(signature, (path, arch, 'missing LC_CODE_SIGNATURE'))
        records.append(dict(arch=arch, minos='16.0', signature=True, dependencies=dependencies))
    require(sorted(x['arch'] for x in records) == ['arm64', 'arm64e'], (path, 'missing CPU slice'))
    return records


def check(scheme, deb):
    require(scheme in ('rootless', 'roothide'), 'Package contract failed')
    with tempfile.TemporaryDirectory(prefix='islandcanvas-package-') as tmp:
        root = pathlib.Path(tmp)
        subprocess.run(['dpkg-deb', '-x', str(deb), str(root)], check=True)
        arch = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Architecture'], text=True).strip()
        version = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Version'], text=True).strip()
        require(version == '0.1.0~beta22', ('Wrong Debian version', version))
        require(arch == ('iphoneos-arm64' if scheme == 'rootless' else 'iphoneos-arm64e'), arch)
        source_root = pathlib.Path(__file__).resolve().parents[1]
        control_root = root / '_control'
        subprocess.run(['dpkg-deb', '-e', str(deb), str(control_root)], check=True)
        postinst_sha256 = check_postinst(control_root / 'postinst', source_root / 'layout/DEBIAN/postinst')
        subprocess.run(['sh', '-n', str(control_root / 'postinst')], check=True)
        prefix = root / 'var/jb' if scheme == 'rootless' else root
        require(prefix.is_dir(), 'Package contract failed')
        library = prefix / 'Library'
        dylib = library / 'MobileSubstrate/DynamicLibraries/IslandCanvas.dylib'
        bundle = library / 'PreferenceBundles/IslandCanvasPrefs.bundle'
        prefs = bundle / 'IslandCanvasPrefs'
        entry_icon = library / 'PreferenceLoader/Preferences/IslandCanvas.png'
        bundle_icon = bundle / 'IslandCanvas.png'
        home_badge = bundle / 'HomeBadge.png'
        for file in (dylib, prefs, bundle / 'Root.plist', bundle / 'Expanded.plist', bundle / 'VideoBackground.plist', bundle / 'ControlCenterVideoBackground.plist', bundle / 'Info.plist', bundle_icon, home_badge, entry_icon,
                     library / 'MobileSubstrate/DynamicLibraries/IslandCanvas.plist',
                     library / 'PreferenceLoader/Preferences/IslandCanvas.plist'):
            require(file.is_file() and file.stat().st_size > 0, str(file))
        info = plistlib.loads((bundle / 'Info.plist').read_bytes())
        require(info['NSPrincipalClass'] == 'ICRootListController', 'Package contract failed')
        require(info['CFBundleExecutable'] == 'IslandCanvasPrefs', 'Package contract failed')
        plistlib.loads((bundle / 'Root.plist').read_bytes())
        expanded = plistlib.loads((bundle / 'Expanded.plist').read_bytes())
        keys = {item['key'] for item in expanded['items'] if 'key' in item}
        require('expandedEnabled' in keys and 'expandedMode' not in keys and all(k.startswith('expanded') for k in keys), 'Expanded keys not isolated')
        entry_filter = plistlib.loads((library / 'MobileSubstrate/DynamicLibraries/IslandCanvas.plist').read_bytes())
        require(set(entry_filter['Filter']['Bundles']) == {'com.apple.springboard', 'com.apple.MediaRemoteUI'}, 'Incorrect process filter')
        require(info['CFBundleShortVersionString'] == '0.1.0-beta.22', 'Wrong Preferences display version')
        require(info['CFBundleVersion'] == '22', 'Wrong Preferences build')
        for marker in (b'ICExpandedState', b'ICExpandedMediaView', b'MRUActivityNowPlayingView', b'bridge-request.plist'):
            for binary in macho_slices(dylib.read_bytes()):
                require(marker in binary, ('Expanded integration missing in slice', marker))
        require(b'ICExpandedListController' in prefs.read_bytes(), 'Expanded preferences class missing')
        expanded_album = plistlib.loads((bundle / 'ExpandedAlbumStyle.plist').read_bytes())
        expanded_album_keys = {item['key'] for item in expanded_album['items'] if 'key' in item}
        require('albumExpandedScale' in expanded_album_keys and 'albumExpandedOpacity' in expanded_album_keys and
                all(key.startswith('albumExpanded') for key in expanded_album_keys), 'Expanded album keys not isolated')
        album = plistlib.loads((bundle / 'AlbumStyle.plist').read_bytes())
        require(not (bundle / 'Decorations.plist').exists(), 'Obsolete intermediate settings page')
        require(not any(x.get('action') == 'openExpandedAlbumStyle' for x in album['items']), 'Nested link')
        home = plistlib.loads((bundle / 'Root.plist').read_bytes())
        check_home_settings(home)
        require(not (bundle / 'NotificationFlight.plist').exists(),
                'Notification settings page is a dynamic controller, not a specifier plist')
        video_settings = plistlib.loads((bundle / 'VideoBackground.plist').read_bytes())
        check_video_settings(video_settings)
        cc_video_settings = check_plist_resource(bundle / 'ControlCenterVideoBackground.plist',
            source_root / 'prefs/Resources/ControlCenterVideoBackground.plist')
        check_control_center_video_settings(cc_video_settings)
        notification_markers = (
            b'ICNotificationFlightListController',
            b'com.jsxl.islandcanvas.notificationflight',
            b'Enabled', b'IslandEnabled', b'FlightTrailEnabledV3',
            b'FlightTrailStyleV10', b'FlightCount',
            b'NotificationFlight/avatar', b'NotificationFlight/ListIcon',
        )
        for binary in macho_slices(prefs.read_bytes()):
            for marker in notification_markers:
                require(marker in binary, ('Notification settings missing from Preferences slice', marker))
        check_notification_assets(bundle, source_root)
        check_notification_runtime_asset(library, source_root)
        for notification_slice in macho_slices(dylib.read_bytes()):
            check_notification_runtime_slice(notification_slice)
        for item in expanded_album['items']:
            if item.get('key') in ('albumExpandedScale', 'albumExpandedRightScale'):
                require(item.get('max') == 5, 'Expanded scale cap mismatch')
        for name in ('Root.plist', 'Expanded.plist', 'RecordingStyle.plist', 'AlbumStyle.plist', 'ExpandedAlbumStyle.plist', 'Compact.plist', 'VideoBackground.plist', 'ControlCenterVideoBackground.plist'):
            check_plist_resource(bundle / name, source_root / 'prefs/Resources' / name)
        for binary in macho_slices(dylib.read_bytes()):
            for marker in (b'ICRState', b'ICADState', b'ICDecorationImageView',
                           b'com.jsxl.islandcanvas.decorations', b'request.plist',
                           b'SBSystemApertureSceneElementAccessoryPortalView', b'MRUActivityArtworkView'):
                require(marker in binary, ('Decoration integration missing in runtime slice', marker))
        for binary in macho_slices(prefs.read_bytes()):
            for marker in (b'ICDecorationsListController', b'ICRecordingStyleListController',
                           b'ICAlbumStyleListController', b'ICExpandedAlbumStyleListController', b'ICCompactListController', b'ICDecorationMaterialController',
                           b'ICVideoBackgroundController', b'ICControlCenterVideoController',
                           b'ICDecorationImageView'):
                require(marker in binary, ('Decoration integration missing in Preferences slice', marker))
        loader = plistlib.loads((library / 'PreferenceLoader/Preferences/IslandCanvas.plist').read_bytes())
        require(loader['entry']['bundle'] == 'IslandCanvasPrefs', 'Package contract failed')
        require(loader['entry']['icon'] == info['CFBundleIconFile'] == 'IslandCanvas.png', 'Package contract failed')
        require(loader['entry']['label'] == info['CFBundleDisplayName'] == '鹏的灵动岛跳舞', 'Package contract failed')
        for scale in (1, 2, 3):
            suffix = '' if scale == 1 else f'@{scale}x'
            name = f'IslandCanvas{suffix}.png'
            small = (bundle / name).read_bytes()
            require(small == (entry_icon.parent / name).read_bytes() == (source_root / 'prefs/Resources' / name).read_bytes(), 'Icon mismatch')
            require(small[:8] == b'\x89PNG\r\n\x1a\n', 'Not a PNG')
            require(struct.unpack('>IIBB', small[16:26]) == (29*scale, 29*scale, 8, 2), 'Settings icon not 29pt')
        require(bundle_icon.read_bytes() != (source_root / 'branding/icon.png').read_bytes(), 'Raw store icon used in Settings')
        require(home_badge.read_bytes() == (source_root / 'prefs/Resources/HomeBadge.png').read_bytes() == (source_root / 'branding/icon.png').read_bytes(), 'Home card icon mismatch')
        fields = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Name', 'Author', 'Maintainer'], text=True)
        require('Name: 鹏的灵动岛跳舞' in fields and 'Author: Pgg' in fields and 'Maintainer: Pgg' in fields, fields)
        binaries = {str(p.relative_to(prefix)): inspect_macho(p) for p in (dylib, prefs)}
        print(json.dumps(dict(package=deb.name, scheme=scheme, architecture=arch,
                              static_checks='passed; no device test', postinst_sha256=postinst_sha256, binaries=binaries), indent=2))


if __name__ == '__main__':
    scheme, *files = sys.argv[1:]
    require(files, 'Provide scheme and .deb paths')
    for file in files:
        check(scheme, pathlib.Path(file).resolve())
