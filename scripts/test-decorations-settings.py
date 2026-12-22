#!/usr/bin/env python3
"""Independent decorations: static contracts + extracted production C helpers.

Run python3 scripts/test-decorations-settings.py and python3 -O ... . unittest
assertions remain active under -O. No device, network, environment variables,
existing tests or runtime are accessed. Does NOT execute Foundation, UIKit,
CFPreferences, import/decoder code or real iOS process identity/permissions.
"""
import ctypes
import math
import pathlib
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
HEADER = (ROOT / 'Shared/ICDecorations.h').read_text()
SOURCE = (ROOT / 'Shared/ICDecorations.m').read_text()
PREFS = (ROOT / 'prefs/ICDecorationsListController.m').read_text()
PAGES = {name: plistlib.loads((ROOT / ('prefs/Resources/' + name + '.plist')).read_bytes())
         for name in ('RecordingStyle', 'RecordingRight', 'RecordingRightAnimation', 'RecordingRightPosition', 'AlbumStyle', 'ExpandedAlbumStyle')}
BOOLS = dict(enabled=False, recordingEnabled=False,
             recordingSyncCompactPlayback=False, recordingShortcutSyncMaterial=True, heartbeatEnabled=False,
             albumModuleEnabled=False, albumEnabled=False, albumReplacementEnabled=False, albumExpandedEnabled=False, independentSwitches=False,
             albumExpandedReplacementEnabled=True, albumExpandedSyncPlayback=False, albumExpandedHeartbeatEnabled=False, albumHideBackdrop=False,
             albumSyncPlayback=False, albumHeartbeatEnabled=False, albumCircle=True,
             albumExpandedRotation=False, albumRotation=True, albumExpandedCircle=False, albumExpandedHideBackdrop=False)
NUMBERS = dict(recordingPlaybackSpeed=(1,.25,4), recordingOpacity=(1,.25,1),
               albumPlaybackSpeed=(1,.25,4), albumOpacity=(1,0,1), rotationSpeed=(1, .25, 3), heartbeatSpeed=(1, .1, 3),
               shortcutScale=(1, .5, 5), shortcutOffset=(0, -5, 5),
               ccLeftScale=(1, .5, 5), ccRightScale=(1, .5, 5), ccOffset=(-1, -5, 5),
               albumSpeed=(.25, .1, 3), albumLeftScale=(1, .5, 1.5),
               albumRightScale=(1, .5, 1.5), albumLeftOffset=(0, -5, 5),
               albumExpandedSpeed=(.25, .1, 3), albumExpandedPlaybackSpeed=(1, .25, 4),
               albumExpandedOpacity=(1, 0, 1), albumExpandedScale=(1, .5, 5),
               albumExpandedRightScale=(1, .5, 5), albumExpandedHeartbeatSpeed=(1, .1, 3),
               albumSyncPlaybackSpeed=(1, .25, 4), albumHeartbeatSpeed=(1, .1, 3),
               albumExpandedOffsetX=(0, -5, 5), albumExpandedOffsetY=(0, -5, 5))
DIRECTIONS = dict(rotationDirection=1, albumRotationDirection=1, albumExpandedRotationDirection=1)
SELECTIONS = {'recordingSelectedID', 'albumSelectedID', 'albumExpandedSelectedID'}


def fields(kind):
    block = HEADER.split('#define IC_DECORATION_' + kind + '_FIELDS(X)', 1)[1]
    block = block.split('\n\n', 1)[0].split('\n#define ', 1)[0]
    return [tuple(piece.strip() for piece in item.split(','))
            for item in re.findall(r'X\(([^)]+)\)', block)]


class DecorationsContracts(unittest.TestCase):
    def test_closed_schema_and_exact_defaults(self):
        self.assertEqual({k: v == 'YES' for k, v in fields('BOOL')}, BOOLS)
        self.assertEqual(sum(len(fields(kind)) for kind in ('BOOL', 'NUMBER', 'DIRECTION', 'SELECTION')), 52)
        self.assertEqual({k: tuple(map(float, values))
                          for k, *values in fields('NUMBER')}, NUMBERS)
        self.assertEqual({k: int(v) for k, v in fields('DIRECTION')}, DIRECTIONS)
        self.assertEqual({k for k, in fields('SELECTION')}, SELECTIONS)
        for kind in ('BOOL', 'NUMBER', 'DIRECTION', 'SELECTION'):
            self.assertIn('IC_DECORATION_' + kind + '_FIELDS(IC_DEFAULT_', SOURCE)
            self.assertIn('IC_DECORATION_' + kind + '_FIELDS(IC_NORMAL_', SOURCE)

    def test_legacy_module_projection_is_ephemeral_and_preserves_style_keys(self):
        read = SOURCE.split('static NSDictionary *ICReadDecorationsLocked(', 1)[1].split(
            '\nBOOL ICWriteDecorations(', 1)[0]
        self.assertIn('active[@"albumModuleEnabled"] = @([stored[@"albumEnabled"] boolValue] || [stored[@"albumReplacementEnabled"] boolValue]);', read)
        self.assertNotIn('active[@"albumEnabled"] =', read)
        self.assertNotIn('active[@"albumReplacementEnabled"] =', read)
        self.assertIn('else if (![stored[@"independentSwitches"] boolValue])', read)
        self.assertRegex(read, r'CFPreferencesCopyMultiple[\s\S]*?return \[active copy\];')
        self.assertNotRegex(read, r'CFPreferencesSet|ICWriteDecorations|PostNotification|notify_post')
        write = SOURCE.split('BOOL ICWriteDecorations(', 1)[1].split('\nBOOL ICClearDecorationSelectionsMatchingAsset(', 1)[0]
        self.assertIn('changes[@"albumModuleEnabled"] || changes[@"albumExpandedEnabled"] || changes[@"recordingEnabled"]', write)
        self.assertIn('ICDecorationPlanModules(stored, mask, values, &writeMask, &moduleValues)', write)
        self.assertIn('changes[@"independentSwitches"] = @YES;', write)
        self.assertIn('changes[@"enabled"] = @(moduleValues != 0);', write)
        self.assertIn('ICCopyDecorationValuesLocked(keys)', write)
        self.assertNotIn('ICReadDecorationsLocked()', write)
        self.assertNotIn('changes[@"albumEnabled"]', write)
        self.assertNotIn('changes[@"albumReplacementEnabled"]', write)

    def test_independent_module_truth_table_and_ephemeral_legacy_projection_model(self):
        # Independent model; static checks above bind the source branches. This
        # does not execute Foundation or pretend that reads persist migration.
        import itertools
        modules = ('albumModuleEnabled', 'albumExpandedEnabled', 'recordingEnabled')
        for enabled, sentinel, style, replacement, album, expanded, recording in itertools.product((False, True), repeat=7):
            raw = dict(enabled=enabled, independentSwitches=sentinel, albumEnabled=style,
                       albumReplacementEnabled=replacement, albumModuleEnabled=album,
                       albumExpandedEnabled=expanded, recordingEnabled=recording,
                       albumSelectedID='unchanged-selection')
            frozen = dict(raw)
            active = dict(raw)
            if not enabled:
                active.update({key: False for key in modules})
            elif not sentinel:
                active['albumModuleEnabled'] = style or replacement
            self.assertEqual(raw, frozen)
            self.assertEqual((active['albumEnabled'], active['albumReplacementEnabled']), (style, replacement))
            self.assertEqual(active['albumSelectedID'], raw['albumSelectedID'])
            self.assertEqual(active['albumModuleEnabled'], enabled and (album if sentinel else style or replacement))
            for key in modules:
                for value in (False, True):
                    merged = dict(active, **{key: value})
                    merged['enabled'] = any(merged[name] for name in modules)
                    merged['independentSwitches'] = True
                    self.assertEqual(merged['enabled'], any(merged[name] for name in modules))
                    self.assertEqual((merged['albumEnabled'], merged['albumReplacementEnabled']), (style, replacement))
                    for other in set(modules) - {key}:
                        self.assertEqual(merged[other], active[other])
            for key in ('albumEnabled', 'albumReplacementEnabled', 'albumSelectedID'):
                styled = dict(active, **{key: not active[key] if key != 'albumSelectedID' else ''})
                self.assertEqual([styled[name] for name in modules], [active[name] for name in modules])
                self.assertEqual(styled['enabled'], active['enabled'])
                self.assertEqual(styled['independentSwitches'], active['independentSwitches'])

    def test_normalizer_is_pure_strict_and_uuid_only(self):
        normalizer = SOURCE.split('ICNormalizeDecorations(id input)', 1)[1].split(
            'BOOL ICDecorationsCanAccessSource', 1)[0]
        self.assertNotIn('CFPreferences', normalizer)
        self.assertNotIn('ICDecorationsCanAccessSource', normalizer)
        self.assertIn('![key isKindOfClass:NSString.class] || !defaults[key]', normalizer)
        self.assertIn('ICDecorationFinite([value doubleValue])', normalizer)
        self.assertIn('ICDecorationUUID([value UTF8String])', normalizer)
        self.assertIn('[value lowercaseString]', normalizer)
        self.assertIn('return [result copy]', normalizer)
        self.assertIn('return nil', normalizer)
        for disallowed in ('NSUserDefaults', 'NSData', 'getenv(', 'NSHomeDirectory',
                           'stringWithContentsOfFile', 'dictionaryWithContentsOfFile',
                           'writeToFile:', 'NSFileManager', 'kCFPreferencesAnyUser',
                           'kCFPreferencesCurrentApplication', 'materialData'):
            self.assertNotIn(disallowed, SOURCE)

    def test_fixed_domain_uid_gate_and_preference_scope(self):
        self.assertIn('@"com.jsxl.islandcanvas.decorations"', SOURCE)
        self.assertIn('@"com.jsxl.islandcanvas.decorations.changed"', SOURCE)
        self.assertIn('_NSGetExecutablePath', SOURCE)
        self.assertIn('getuid(), geteuid()', SOURCE)
        for call in re.findall(r'CFPreferences(?:Synchronize|CopyMultiple|SetMultiple)\([\s\S]*?\);', SOURCE):
            self.assertIn('ICDecorationApplicationID()', call)
            self.assertIn('kCFPreferencesCurrentUser, kCFPreferencesAnyHost', call)
        read = SOURCE.split('NSDictionary<NSString *, id> *ICReadDecorations(void)', 1)[1]
        self.assertLess(read.index('ICDecorationsCanAccessSource()'), read.index('ICReadDecorationsLocked()'))

    def test_partial_writes_do_not_restore_defaults_or_notify_failure(self):
        write = SOURCE.split('BOOL ICWriteDecorations(', 1)[1].split('\nBOOL ICClearDecorationSelectionsMatchingAsset(', 1)[0]
        self.assertLess(write.index('ICNormalizeDecorations(patch)'), write.index('pthread_mutex_lock'))
        self.assertIn('changes[key] = validated[key]', write)
        self.assertIn('CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL', write)
        self.assertNotIn('ICReadDecorationsLocked()', write)
        self.assertNotIn('ICNormalizeDecorations(merged)', write)
        self.assertLess(write.index('if (!saved)'), write.index('CFNotificationCenterPostNotification'))
        self.assertIn('if (!changes.count) return YES', write)

    def test_all_settings_exposed_and_ranges_match(self):
        items = {item['key']: item for name, page in PAGES.items() if not name.startswith('RecordingRight')
                 for item in page['items'] if 'key' in item}
        public_numbers = set(NUMBERS) - {'albumSyncPlaybackSpeed'}
        self.assertEqual(set(items), (set(BOOLS) - {'enabled', 'independentSwitches'}) | public_numbers | set(DIRECTIONS))
        right_items = [item for name, page in PAGES.items() if name.startswith('RecordingRight')
                       for item in page['items'] if 'key' in item]
        self.assertTrue(right_items)
        self.assertTrue(all(item['defaults'] == 'com.jsxl.islandcanvas.recordingright' for item in right_items))
        self.assertTrue(set(item['key'] for item in right_items).isdisjoint(items))
        defaults = dict({k:v for k,v in BOOLS.items() if k not in ('enabled','independentSwitches')}, **{key: val[0] for key, val in NUMBERS.items() if key in public_numbers}, **DIRECTIONS)
        for key, default in defaults.items():
            with self.subTest(key=key):
                item = items[key]
                self.assertEqual(item['default'], default)
                self.assertEqual(item['get'], 'readPreferenceValue:')
                self.assertEqual(item['set'], 'setPreferenceValue:specifier:')
                self.assertEqual(item['defaults'], 'com.jsxl.islandcanvas.decorations')
        self.assertNotIn('albumSyncPlaybackSpeed', items) # Derived bridge clock rate is internal, not a user control.
        for key, (_, low, high) in NUMBERS.items():
            if key in public_numbers:
                self.assertEqual((items[key]['min'], items[key]['max']), (low, high))
                self.assertEqual(items[key]['cellClass'], 'ICRecordingRightSliderCell' if key.startswith('recordingRight') else 'ICDecorationSliderCell')
        for key in DIRECTIONS:
            self.assertEqual(items[key]['validValues'], [0, 1, -1])
            self.assertEqual(items[key]['validTitles'], ['关闭', '顺时针', '逆时针'])
            self.assertEqual(items[key]['cell'], 'PSLinkListCell')

    def test_controller_independent_async_and_local_only(self):
        h = (ROOT / 'prefs/ICDecorationsListController.h').read_text()
        self.assertIn('ICDecorationsListController : PSListController', h)
        self.assertNotIn('ICReadSettings', PREFS)
        self.assertNotIn('ICWriteSettings', PREFS)
        self.assertNotIn('ICLibraryController', PREFS)
        self.assertIn('#import "ICDecorationMaterialController.h"', PREFS)
        for key in SELECTIONS:
            self.assertIn('initWithSelectionKey:@"' + key + '"', PREFS)
        getter = PREFS.split('- (id)readPreferenceValue:', 1)[1].split('\n- (', 1)[0]
        self.assertNotIn('ICReadDecorations', getter)
        self.assertIn('dispatch_async(ICDecorationPreferencesQueue()', PREFS)
        self.assertIn('recordingRight ? ICRightWrite(patch, error) : ICWriteDecorations(patch, error)', PREFS)
        self.assertIn('ICDecorationPageUsesRightStore(self.pageName)', PREFS)
        self.assertIn('dispatch_async(dispatch_get_main_queue()', PREFS)
        self.assertIn('notify_cancel', PREFS)
        self.assertIn('generation != strongSelf.refreshGeneration', PREFS)
        self.assertIn('self.pendingWrites', PREFS)
        self.assertNotIn('setPreferenceValue:value specifier:specifier]', PREFS)
        self.assertIn('@property(nonatomic, readonly) NSString *pageName;', h)
        self.assertNotIn('@synthesize pageName', PREFS)
        self.assertNotIn('self.pageName =', PREFS)
        for controller, page in (('ICRecordingStyleListController', 'RecordingStyle'),
                                 ('ICRecordingRightListController', 'RecordingRight'),
                                 ('ICRecordingRightAnimationListController', 'RecordingRightAnimation'),
                                 ('ICRecordingRightPositionListController', 'RecordingRightPosition'),
                                 ('ICAlbumStyleListController', 'AlbumStyle'),
                                 ('ICExpandedAlbumStyleListController', 'ExpandedAlbumStyle')):
            implementation = PREFS.split('@implementation ' + controller, 1)[1].split('@end', 1)[0]
            self.assertIn('- (NSString *)pageName { return @"' + page + '"; }', implementation)
        self.assertIn('scanner.isAtEnd', PREFS)
        self.assertIn('isfinite(number) && number >= low && number <= high', PREFS)
        self.assertIn('round(slider.value * 100.0)', PREFS)

    def test_navigation_actions_and_privacy_copy(self):
        links = {item['detail'] for item in plistlib.loads((ROOT/'prefs/Resources/Root.plist').read_bytes())['items'] if item.get('cell') == 'PSLinkCell'}
        self.assertEqual(links, {'ICRecordingStyleListController', 'ICRecordingRightListController', 'ICAlbumStyleListController', 'ICExpandedAlbumStyleListController', 'ICCompactListController', 'ICExpandedListController', 'ICExpandedRightListController', 'ICVideoBackgroundListController', 'ICNotificationFlightListController'})
        for name, page in PAGES.items():
            for item in page['items']:
                if item.get('cell') == 'PSButtonCell':
                    self.assertIn('- (void)' + item['action'], PREFS)
            if any('min' in i and 'max' in i for i in page['items']):
                expected_cell = 'ICRecordingRightSliderCell' if name.startswith('RecordingRight') else 'ICDecorationSliderCell'
                self.assertTrue(all(i.get('cellClass') == expected_cell for i in page['items'] if 'min' in i and 'max' in i))
                if name.startswith('RecordingRight'):
                    self.assertIn('beginPreciseInput:', PREFS)
        copy = ''.join(i.get('footerText', '') for p in PAGES.values() for i in p['items'])
        self.assertIn('不改录屏或麦克风/摄像头指示', copy)
        self.assertIn('麦克风', copy)
        self.assertIn('摄像头', copy)
        self.assertIn('不代表', copy)
        self.assertIn('30 MiB', copy)
        self.assertIn('31,457,280 字节', copy)
        self.assertIn('不支持视频', copy)
        self.assertNotIn('8 MiB', copy)


class ProductionCHelpers(unittest.TestCase):
    """Compiles exact production helpers at -O0 and -O2, NOT an ObjC model."""
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise unittest.SkipTest('No local C compiler: native helper tests NOT executed')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-decorations-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = pathlib.Path(cls.temp.name)
        helpers = SOURCE.split('// BEGIN PORTABLE DECORATIONS HELPERS', 1)[1]
        helpers = helpers.split('\n', 1)[1].split('// END PORTABLE DECORATIONS HELPERS', 1)[0]
        code = '#include <math.h>\n#include <string.h>\n' + helpers + '''
int finiteValue(double v) { return ICDecorationFinite(v); }
double boundValue(double v, double a, double b) { return ICDecorationBound(v, a, b); }
int boolValue(double v) { return ICDecorationBoolean(v); }
int directionValue(double v) { return ICDecorationDirection(v); }
int uuidValue(const char *v) { return ICDecorationUUID(v); }
int actorValue(const char *b, const char *p, const char *e, unsigned r, unsigned u) {
    return ICDecorationActor(b, p, e, r, u);
}
int planValue(const int *stored, unsigned mask, unsigned values, unsigned *writeMask, unsigned *moduleValues) {
    return ICDecorationPlanModules(stored, mask, values, writeMask, moduleValues);
}
'''
        path = directory / 'helpers.c'
        path.write_text(code)
        cls.libraries = []
        for optimization in ('-O0', '-O2'):
            target = directory / (optimization + '.so')
            subprocess.run([compiler, '-std=c11', '-shared', '-fPIC', optimization,
                            '-Wall', '-Wextra', '-Werror', str(path), '-lm', '-o', str(target)],
                           check=True, capture_output=True, text=True)
            lib = ctypes.CDLL(str(target))
            for name in ('finiteValue', 'boolValue', 'directionValue'):
                getattr(lib, name).argtypes = [ctypes.c_double]
                getattr(lib, name).restype = ctypes.c_int
            lib.boundValue.argtypes = [ctypes.c_double] * 3
            lib.boundValue.restype = ctypes.c_double
            lib.uuidValue.argtypes = [ctypes.c_char_p]
            lib.uuidValue.restype = ctypes.c_int
            lib.actorValue.argtypes = [ctypes.c_char_p] * 3 + [ctypes.c_uint] * 2
            lib.actorValue.restype = ctypes.c_int
            lib.planValue.argtypes = [ctypes.POINTER(ctypes.c_int), ctypes.c_uint, ctypes.c_uint,
                                      ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint)]
            lib.planValue.restype = ctypes.c_int
            cls.libraries.append(lib)

    def test_finite_numbers_and_every_production_range(self):
        for lib in self.libraries:
            for value in (math.nan, math.inf, -math.inf):
                self.assertEqual(lib.finiteValue(value), 0)
            for value in (0, 1, -1, 1e300, -1e300):
                self.assertEqual(lib.finiteValue(value), 1)
            for _, low, high in NUMBERS.values():
                self.assertEqual(lib.boundValue(low - 100, low, high), low)
                self.assertEqual(lib.boundValue(high + 100, low, high), high)
                self.assertEqual(lib.boundValue(low, low, high), low)
                self.assertEqual(lib.boundValue(high, low, high), high)
                middle = (low + high) / 2
                self.assertEqual(lib.boundValue(middle, low, high), middle)

    def test_booleans_and_single_direction_enum(self):
        for lib in self.libraries:
            for value in (-3, -1, 0, .5, 1, 2, math.nan, math.inf):
                self.assertEqual(bool(lib.boolValue(value)), value in (0, 1))
                self.assertEqual(bool(lib.directionValue(value)), value in (-1, 0, 1))

    def test_uuid_rejects_paths_urls_and_malformed_strings(self):
        valid = b'12345678-90ab-cdef-1234-567890abcdef'
        for lib in self.libraries:
            self.assertEqual(lib.uuidValue(valid), 1)
            self.assertEqual(lib.uuidValue(valid.upper()), 1)
            for bad in (None, b'', b'/var/mobile/test', b'https://example.invalid/a',
                        valid + b'x', valid[:-1], valid.replace(b'-', b'_'),
                        valid.replace(b'a', b'g'), b'../../../../' + valid[12:],
                        valid[:10] + b'\x00' + valid[11:]):
                self.assertEqual(lib.uuidValue(bad), 0)

    def test_production_module_patch_planner_preserves_legacy_and_unrelated_state(self):
        cases = [
            ([1,1,1,0,1,0,0], 1, 0, (1,4)),
            ([1,0,0,0,0,1,0], 2, 2, (7,3)),
            ([0,0,1,1,1,0,1], 4, 4, (7,4)),
            ([0,0,0,0,0,-1,-1], 2, 2, (7,2)),
        ]
        for lib in self.libraries:
            for stored, mask, values, expected in cases:
                data=(ctypes.c_int*7)(*stored); writes=ctypes.c_uint(); active=ctypes.c_uint()
                self.assertEqual(lib.planValue(data,mask,values,ctypes.byref(writes),ctypes.byref(active)),1)
                self.assertEqual((writes.value,active.value),expected)
            for stored, mask, values in (([1,1,1,-1,0,0,0],1,0),
                                         ([-1,1,0,0,0,0,0],1,0),
                                         ([1,-1,0,0,0,0,0],1,0),
                                         ([1,1,0,0,0,0,0],0,0),
                                         ([1,1,0,0,0,0,0],8,0)):
                data=(ctypes.c_int*7)(*stored); writes=ctypes.c_uint(); active=ctypes.c_uint()
                self.assertEqual(lib.planValue(data,mask,values,ctypes.byref(writes),ctypes.byref(active)),0)

    def test_actor_gate_requires_all_identities_and_mobile_credentials(self):
        prefs = (b'com.apple.Preferences', b'Preferences', b'/Applications/Preferences.app/Preferences')
        sb = (b'com.apple.springboard', b'SpringBoard', b'/System/Library/CoreServices/SpringBoard.app/SpringBoard')
        mrui = (b'com.apple.mediaremoteui', b'MediaRemoteUI', b'/Applications/MediaRemoteUI.app/MediaRemoteUI')
        for lib in self.libraries:
            for actor in (prefs, sb):
                self.assertEqual(lib.actorValue(*actor, 501, 501), 1)
                for real_uid, effective_uid in ((0, 0), (0, 501), (501, 0), (502, 501), (501, 502)):
                    self.assertEqual(lib.actorValue(*actor, real_uid, effective_uid), 0)
                for position in range(3):
                    for bad in (None, b'', b'wrong', actor[position] + b'/suffix'):
                        changed = list(actor)
                        changed[position] = bad
                        self.assertEqual(lib.actorValue(*changed, 501, 501), 0)
            self.assertEqual(lib.actorValue(*mrui, 501, 501), 0)
            self.assertEqual(lib.actorValue(prefs[0], sb[1], sb[2], 501, 501), 0)
            self.assertEqual(lib.actorValue(sb[0], prefs[1], prefs[2], 501, 501), 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
