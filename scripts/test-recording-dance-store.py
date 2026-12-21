#!/usr/bin/env python3
"""Independent recording-dance store contracts and exact production C helpers.

The script uses source contracts for Objective-C/Foundation/CFPreferences paths
and compiles the helper block copied from ICRecordingDanceStore.m. It does not
pretend to exercise iOS process identity, Preferences, SpringBoard, or disk I/O.
"""
import ctypes
import math
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
HEADER = (ROOT / 'Shared/ICRecordingDanceStore.h').read_text()
SOURCE = (ROOT / 'Shared/ICRecordingDanceStore.m').read_text()
MAKEFILE = (ROOT / 'Makefile').read_text()
PREFS_MAKEFILE = (ROOT / 'prefs/Makefile').read_text()

BOOLS = {
    'recordingDanceEnabled': True,
    'recordingDanceClockwiseEnabled': True,
    'recordingDanceCounterclockwiseEnabled': False,
    'recordingDanceHeartbeatEnabled': False,
}
NUMBERS = {
    'recordingDanceRotationSpeed': (1.0, .25, 3.0),
    'recordingDanceHeartbeatSpeed': (1.0, .1, 3.0),
    'recordingDanceShortcutScale': (1.0, .5, 5.0),
    'recordingDanceShortcutOffset': (0.0, -5.0, 5.0),
    'recordingDanceCCLeftScale': (1.0, .5, 5.0),
    'recordingDanceCCRightScale': (1.0, .5, 5.0),
    'recordingDanceCCOffset': (-1.0, -5.0, 5.0),
}
SELECTION = 'recordingDanceSelectedID'
EXPECTED_KEYS = set(BOOLS) | set(NUMBERS) | {SELECTION}


def macro_fields(name):
    tail = SOURCE.split('#define IC_DANCE_' + name + '_FIELDS(X)', 1)[1]
    tail = tail.split('\n#define ', 1)[0]
    return [tuple(part.strip() for part in match.split(','))
            for match in re.findall(r'X\(([^)]+)\)', tail)]


class RecordingDanceStoreContracts(unittest.TestCase):
    def test_closed_store_schema_defaults_and_ranges(self):
        self.assertEqual({key: value == 'YES' for key, value in macro_fields('BOOL')}, BOOLS)
        self.assertEqual({key: tuple(map(float, values))
                          for key, *values in macro_fields('NUMBER')}, NUMBERS)
        self.assertIn('#define IC_DANCE_SELECTION_KEY @"recordingDanceSelectedID"', SOURCE)
        self.assertEqual(set(re.findall(r'X\((\w+),', SOURCE.split('#define IC_DANCE_BOOL_FIELDS(X)', 1)[1].split('#define IC_DANCE_NUMBER_FIELDS(X)', 1)[0]))
                         | set(re.findall(r'X\((\w+),', SOURCE.split('#define IC_DANCE_NUMBER_FIELDS(X)', 1)[1].split('#define IC_DANCE_SELECTION_KEY', 1)[0]))
                         | {SELECTION}, EXPECTED_KEYS)
        self.assertIn('IC_DANCE_BOOL_FIELDS(IC_DANCE_DEFAULT_BOOL)', SOURCE)
        self.assertIn('IC_DANCE_NUMBER_FIELDS(IC_DANCE_DEFAULT_NUMBER)', SOURCE)
        self.assertIn('d[IC_DANCE_SELECTION_KEY] = @"";', SOURCE)

    def test_api_validation_and_normalizer_are_pure(self):
        for declaration in ('ICDanceDefaults(void)', 'ICDanceNormalize(id _Nullable input)',
                            'ICDanceRead(void)', 'ICDanceWrite(NSDictionary *patch,'):
            self.assertIn(declaration, HEADER)
        normalize = SOURCE.split('NSDictionary<NSString *, id> *ICDanceNormalize(id input)', 1)[1].split(
            'static CFStringRef ICDanceApplicationID', 1)[0]
        self.assertIn('![key isKindOfClass:NSString.class] || defaults[key] == nil', normalize)
        self.assertIn('![value isKindOfClass:NSNumber.class] || !ICDanceBoolean([value doubleValue])', normalize)
        self.assertIn('![value isKindOfClass:NSNumber.class] || !ICDanceFinite([value doubleValue])', normalize)
        self.assertIn('ICDanceBound([value doubleValue], low, high)', normalize)
        self.assertIn('ICDanceUUID([selection UTF8String])', normalize)
        self.assertIn('[selection lowercaseString]', normalize)
        self.assertIn('return [result copy]', normalize)
        for forbidden in ('ICReadDecorations(', 'ICWriteDecorations(', 'ICDecorationDefaults(',
                          'NSUserDefaults', 'kCFPreferencesCurrentApplication', 'kCFPreferencesAnyUser',
                          'materialData', 'albumArtwork', 'ICVideoBackground'):
            self.assertNotIn(forbidden, SOURCE)
        self.assertIn('ICDecorationsCanAccessSource()', SOURCE)

    def test_isolated_fixed_domain_and_synchronized_preferences_scope(self):
        self.assertIn('@"com.jsxl.islandcanvas.recordingdance"', SOURCE)
        self.assertIn('@"com.jsxl.islandcanvas.recordingdance.changed"', SOURCE)
        for call in re.findall(r'CFPreferences(?:Synchronize|CopyMultiple|SetMultiple)\([\s\S]*?\);', SOURCE):
            self.assertIn('ICDanceApplicationID()', call)
            self.assertIn('kCFPreferencesCurrentUser, kCFPreferencesAnyHost', call)
        read = SOURCE.split('NSDictionary<NSString *, id> *ICDanceRead(void)', 1)[1].split(
            'static BOOL ICDanceFailure', 1)[0]
        self.assertIn('NSThread.isMainThread || !ICDecorationsCanAccessSource()', read)
        self.assertRegex(SOURCE, r'CFPreferencesCopyMultiple\(NULL,[\s\S]*?ICDanceCopyValues\(ICDanceDefaults\(\)\.allKeys\)')
        self.assertIn('if (![raw isKindOfClass:NSDictionary.class]) return nil;', SOURCE)
        self.assertIn('for (NSString *key in ICDanceDefaults()) if (raw[key]) known[key] = raw[key];', SOURCE)

    def test_patch_write_is_validated_changed_only_and_notifies_after_success(self):
        write = SOURCE.split('BOOL ICDanceWrite(NSDictionary *patch, NSError **error)', 1)[1]
        self.assertLess(write.index('ICDanceNormalize(patch)'), write.index('pthread_mutex_lock'))
        self.assertIn('if (NSThread.isMainThread)', write)
        self.assertIn('if (!ICDecorationsCanAccessSource())', write)
        self.assertIn('ICDanceCopyValues(keys)', write)
        self.assertIn('if (!old || ![old isEqual:next]) changes[key] = next;', write)
        self.assertIn('CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL', write)
        self.assertNotIn('CFPreferencesSetMultiple', write.split('if (!changes.count)', 1)[0])
        self.assertLess(write.index('if (!saved)'), write.index('CFNotificationCenterPostNotification'))
        self.assertIn('if (!changes.count)', write)
        self.assertNotIn('ICDanceDefaults() mutableCopy', write)
        self.assertNotIn('ICDanceReadLocked()', write)
        self.assertNotIn('CFPreferencesRemoveValue', write)

        self.assertIn('BOOL ICDanceClearSelectionMatchingAsset(NSString *assetID, BOOL *cleared, NSError **error)', SOURCE)
        self.assertIn('if (cleared) *cleared = YES;', SOURCE)
        restore = SOURCE.split('BOOL ICDanceRestoreSelectionIfEmpty(', 1)[1]
        self.assertIn('selected.length && [selected caseInsensitiveCompare:canonical] != NSOrderedSame', restore)
        self.assertIn('return YES; // A newer independent choice wins; never overwrite it.', restore)
        self.assertIn('CFPreferencesSetMultiple((__bridge CFDictionaryRef)@{IC_DANCE_SELECTION_KEY:canonical}', restore)
        self.assertIn('if (cleared) *cleared = NO;', SOURCE)
        self.assertIn('if (!ICDanceSynchronize())', SOURCE)

    def test_both_production_targets_link_new_store(self):
        self.assertIn('Shared/ICRecordingDanceStore.m', MAKEFILE)
        self.assertIn('../Shared/ICRecordingDanceStore.m', PREFS_MAKEFILE)


class ProductionDanceHelpers(unittest.TestCase):
    """Compiles exact production helper text at -O0 and -O2."""
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise unittest.SkipTest('No local C compiler: production helpers NOT executed')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-recording-dance-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = pathlib.Path(cls.temp.name)
        helpers = SOURCE.split('// BEGIN PORTABLE RECORDING-DANCE HELPERS', 1)[1]
        helpers = helpers.split('\n', 1)[1].split('// END PORTABLE RECORDING-DANCE HELPERS', 1)[0]
        code = '#include <math.h>\n#include <string.h>\n' + helpers + '''
int finiteValue(double value) { return ICDanceFinite(value); }
double boundValue(double value, double low, double high) { return ICDanceBound(value, low, high); }
int boolValue(double value) { return ICDanceBoolean(value); }
int uuidValue(const char *value) { return ICDanceUUID(value); }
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
            lib.finiteValue.argtypes = [ctypes.c_double]
            lib.finiteValue.restype = ctypes.c_int
            lib.boolValue.argtypes = [ctypes.c_double]
            lib.boolValue.restype = ctypes.c_int
            lib.boundValue.argtypes = [ctypes.c_double] * 3
            lib.boundValue.restype = ctypes.c_double
            lib.uuidValue.argtypes = [ctypes.c_char_p]
            lib.uuidValue.restype = ctypes.c_int
            cls.libraries.append(lib)

    def test_finite_boolean_and_numeric_bound_helpers(self):
        for lib in self.libraries:
            for value in (math.nan, math.inf, -math.inf):
                self.assertEqual(lib.finiteValue(value), 0)
                self.assertEqual(lib.boolValue(value), 0)
            for value in (-1, 0, .5, 1, 2):
                self.assertEqual(lib.boolValue(value), int(value in (0, 1)))
            for value, low, high in ((-.5, .25, 3), (10, .5, 5), (0, -5, 5), (-10, -5, 5)):
                self.assertEqual(lib.boundValue(value, low, high), min(high, max(low, value)))

    def test_uuid_validation_accepts_canonical_format_only(self):
        valid = b'12345678-90ab-cdef-1234-567890abcdef'
        for lib in self.libraries:
            self.assertEqual(lib.uuidValue(valid), 1)
            self.assertEqual(lib.uuidValue(valid.upper()), 1)  # normalize lowercases after validation
            for bad in (None, b'', b'/var/mobile/file', b'https://invalid/', valid + b'x',
                        valid[:-1], valid.replace(b'-', b'_'), valid.replace(b'a', b'g')):
                self.assertEqual(lib.uuidValue(bad), 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
