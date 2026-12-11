#!/usr/bin/env python3
"""Static contracts + an INDEPENDENT Python model, NOT Objective-C execution.

No device, SDK, filesystem-store simulation or third-party modules are used.
The model specifies settings/selection transactions with an asset-validity oracle;
actual ObjC locking, plist I/O, media decoding and on-device behavior are untested.
Run with python3 [-O] scripts/test-expanded-settings.py. unittest assertions work
in both modes; ordinary Python assert statements are intentionally not used.
"""
import copy
import hashlib
import math
import pathlib
import re
import unittest
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
HEADER = (ROOT / 'Shared/ICShared.h').read_text(encoding='utf-8')
SOURCE = (ROOT / 'Shared/ICShared.m').read_text(encoding='utf-8')
BASELINE = '98750fbf3b10a9e06fa0129f91e6c9a6ce837030'
A = '12345678-1234-4ABC-8DEF-1234567890AB'
B = 'ABCDEF12-3456-4789-ABCD-0123456789AB'
MISSING = 'FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF'
INVALID = 'DEADBEEF-1234-4567-890A-123456789ABC'

# These specifications are deliberately independent of the Objective-C source.
LEGACY_DEFAULTS = {
    'enabled': '@NO', 'mode': '@0', 'selectedID': '@""', 'speed': '@1.0',
    'size': '@28.0', 'offsetX': '@0.0', 'offsetY': '@0.0', 'opacity': '@1.0',
    'fitMode': '@0', 'showWhenPaused': '@NO', 'rotateArtwork': '@NO',
    'rotationDuration': '@8.0',
}
EXPANDED_DEFAULTS = {
    'expandedEnabled': '@NO', 'expandedSelectedID': '@""', 'expandedSpeed': '@1.0',
    'expandedSize': '@28.0', 'expandedOffsetX': '@0.0', 'expandedOffsetY': '@0.0',
    'expandedOpacity': '@1.0', 'expandedFitMode': '@0',
    'expandedShowWhenPaused': '@NO', 'expandedRotateArtwork': '@NO',
    'expandedRotationDuration': '@8.0',
}
MAPPING = {
    'enabled': 'expandedEnabled', 'selectedID': 'expandedSelectedID',
    'speed': 'expandedSpeed', 'size': 'expandedSize', 'offsetX': 'expandedOffsetX',
    'offsetY': 'expandedOffsetY', 'opacity': 'expandedOpacity',
    'fitMode': 'expandedFitMode', 'showWhenPaused': 'expandedShowWhenPaused',
    'rotateArtwork': 'expandedRotateArtwork',
    'rotationDuration': 'expandedRotationDuration',
}
# fallback, lower bound, upper bound, integral result
RANGES = {
    'mode': (0, 0, 2, True), 'speed': (1, .25, 4, False),
    'size': (28, 16, 64, False), 'offsetX': (0, -120, 120, False),
    'offsetY': (0, -60, 160, False), 'opacity': (1, 0, 1, False),
    'fitMode': (0, 0, 1, True), 'rotationDuration': (8, 2, 30, False),
}
BOOLEAN_KEYS = ('enabled', 'showWhenPaused', 'rotateArtwork')
DEFAULT_ROOT = '/var/mobile/Library/IslandCanvas'
REMOTE_SUFFIX = 'com.jsxl.islandcanvas.expanded'
REMOTE_ROOT_DECLARATION = (
    "/* Only ICUseExpandedRemoteStore's main-thread, process-and-bundle gate may\n"
    ' * switch this root to the private MediaRemoteUI cache. Other callers keep it. */\n'
    'static NSString *ICRoot = @"/var/mobile/Library/IslandCanvas";'
)


def block(source, signature):
    start = source.index(signature)
    return source[start:source.index('\n}', start) + 2]


def sha(text):
    return hashlib.sha256(text.encode('utf-8')).hexdigest()


def defaults_entries():
    body = block(SOURCE, 'static NSDictionary *ICDefaults(')
    return re.findall(r'@"(\w+)"\s*:\s*(@NO|@YES|@""|@[-\d.]+)', body)


def normalize_entries():
    body = block(SOURCE, 'static NSDictionary *ICNormalizeSettings(')
    return [(match.group(1), match.group(2).strip()) for match in re.finditer(
        r'@"(\w+)"\s*:\s*(.*?)(?=,\s*@"\w+"\s*:|\s*};)', body, re.S)]


def expected_normalization(key, fallback, low, high, integral):
    # Keep the legacy numeric spelling, including .25 (not 0.25).
    args = ', '.join('.25' if n == .25 else str(n) for n in (fallback, low, high))
    return '@(' + ('(NSInteger)' if integral else '') + 'ICNumber(s[@"' + key + '"], ' + args + '))'


def canonical_uuid(value):
    if not isinstance(value, str) or len(value) != 36:
        return ''
    try:
        return value if str(uuid.UUID(value)).upper() == value else ''
    except (ValueError, AttributeError):
        return ''


def model_normalize(settings):
    """Independent numeric subset of NSNumber semantics; no ObjC is invoked."""
    settings = settings if isinstance(settings, dict) else {}
    result = {}
    for prefix in ('', 'expanded'):
        def key(name):
            return prefix + name[0].upper() + name[1:] if prefix else name
        for name in BOOLEAN_KEYS:
            value = settings.get(key(name))
            result[key(name)] = bool(value) if type(value) in (bool, int, float) else False
        result[key('selectedID')] = canonical_uuid(settings.get(key('selectedID')))
        for name, (fallback, low, high, integral) in RANGES.items():
            if prefix and name == 'mode':
                continue
            value = settings.get(key(name))
            number = float(value) if type(value) in (bool, int, float) else fallback
            number = min(high, max(low, number)) if math.isfinite(number) else fallback
            result[key(name)] = int(number) if integral else number
    return result


def model_display(settings):
    normalized = model_normalize(settings)
    return {canonical: normalized[expanded] for canonical, expanded in MAPPING.items()}


def model_remote_store(process, bundle, cache, main_thread=True, root=DEFAULT_ROOT):
    """Independent gate model; cache stands for the trusted system search result."""
    if not main_thread or process != 'MediaRemoteUI' or not isinstance(bundle, str):
        return False, root
    if bundle.lower() != 'com.apple.mediaremoteui' or not cache:
        return False, root
    return True, cache.rstrip('/') + '/' + REMOTE_SUFFIX


class StoreModel:
    """Independent transaction specification, not an ObjC/OS/store emulator.

    Library entries carry an explicit 'valid' oracle result standing for the
    existing metadata/file validation. Save failures model commit rollback only.
    """
    def __init__(self, settings=None):
        self.settings = model_normalize(settings)
        self.library = {item: {'id': item, 'valid': True} for item in (A, B)}
        self.library[INVALID] = {'id': INVALID, 'valid': False}
        self.saves = 0
        self.notifications = 0

    def asset(self, item):
        canonical = canonical_uuid(item)
        stored = self.library.get(canonical)
        return copy.deepcopy(stored) if stored and stored.get('valid') and stored.get('id') == canonical else None

    def selected_asset(self, expanded=False):
        key = 'expandedSelectedID' if expanded else 'selectedID'
        return self.asset(model_normalize(self.settings)[key])

    def write(self, update, fail_save=False):
        if not isinstance(update, dict):
            return False
        merged = model_normalize(self.settings)
        merged.update(copy.deepcopy(update))
        normalized = model_normalize(merged)
        for key in ('selectedID', 'expandedSelectedID'):
            if normalized[key] and not self.asset(normalized[key]):
                normalized[key] = ''
        self.saves += 1
        if fail_save:
            return False
        self.settings = normalized
        self.notifications += 1
        return True

    def delete(self, item, fail_save=False):
        if not self.asset(item):
            return False
        settings = model_normalize(self.settings)
        matches = [key for key in ('selectedID', 'expandedSelectedID') if settings[key] == item]
        if matches:
            for key in matches:
                settings[key] = ''
            self.saves += 1
            if fail_save:
                return False
            self.settings = settings
        del self.library[item]
        self.notifications += 1
        return True


class ExpandedSourceContracts(unittest.TestCase):
    def test_legacy_defaults_preserved_value_by_value(self):
        entries = defaults_entries()
        self.assertEqual(entries[:len(LEGACY_DEFAULTS)], list(LEGACY_DEFAULTS.items()))
        for key, value in LEGACY_DEFAULTS.items():
            with self.subTest(key=key):
                self.assertEqual(dict(entries)[key], value)

    def test_expanded_defaults_appended_and_exact_whitelist(self):
        self.assertEqual(defaults_entries(), list(LEGACY_DEFAULTS.items()) + list(EXPANDED_DEFAULTS.items()))
        self.assertEqual([key for key, _ in normalize_entries()], list(LEGACY_DEFAULTS) + list(EXPANDED_DEFAULTS))

    def test_legacy_normalization_preserved_value_by_value(self):
        entries = dict(normalize_entries())
        for key, bounds in RANGES.items():
            with self.subTest(key=key):
                self.assertEqual(entries[key], expected_normalization(key, *bounds))
        for key in BOOLEAN_KEYS:
            self.assertEqual(entries[key], '@(ICBoolean(s[@"' + key + '"], NO))')
        self.assertEqual(entries['selectedID'], 'ICUUID(s[@"selectedID"]) ?: @""')

    def test_expanded_normalization_has_independent_keys_and_identical_bounds(self):
        entries = dict(normalize_entries())
        for canonical, expanded in MAPPING.items():
            with self.subTest(key=expanded):
                self.assertEqual(entries[expanded], entries[canonical].replace('@"' + canonical + '"', '@"' + expanded + '"'))

    def test_numeric_boolean_and_uuid_helpers_are_byte_identical(self):
        hashes = {
            'static NSString *ICUUID(': '53fbf910f0af9bedaef04c73a2de0b86f4ed09450975caa19e86e9b37fbf25a0',
            'static double ICNumber(': '515322f802485a26757a57b935780952ce167b627a6a3f351c2d889b69b74ebe',
            'static BOOL ICBoolean(': '71586a2316cd177efcf95dc1b7fce3aeb41dd3abd1053e71ea5fb5644e395954',
        }
        for signature, expected in hashes.items():
            with self.subTest(signature=signature):
                self.assertEqual(sha(block(SOURCE, signature)), expected)

    def test_compact_asset_reader_is_byte_identical(self):
        self.assertEqual(sha(block(SOURCE, 'NSDictionary *ICSelectedAsset(')),
                         '740e91b032656b9f330d43d501e1b9b13cdfa6bb6f9fb84811c4511909039376')

    def test_entire_media_tail_is_byte_identical(self):
        self.assertEqual(sha(SOURCE[SOURCE.index('/* A cancellation ticket'):]),
                         '2dd49d50d334d4bf4f44be5412298b025045c68741e20c64a0646de360f12bb7')

    def test_header_only_adds_documented_expanded_apis(self):
        additions = (
            '/* Own-process capability, initialized ONLY by the gate above. Before success,\n'
            ' * path is nil and open fails; neither API initializes or accepts a path.\n'
            ' * The snapshot is readonly/canonical. Open revalidates no-follow fullpath,\n'
            ' * directory/owner and process-lifetime pinned dev/inode; caller closes its fd.\n'
            ' * No MCM sidecar is needed for this own capability. Foreign-container bridge\n'
            ' * discovery/publication must continue to verify its MCM sidecar separately. */\n'
            'FOUNDATION_EXPORT NSString * _Nullable ICExpandedOwnCachePath(void);\n'
            'FOUNDATION_EXPORT int ICOpenExpandedOwnCache(void);\n',
            '/* Pure, immutable path snapshot: never opens, creates or locks the store. */\n'
            'FOUNDATION_EXPORT NSString *ICRootDirectoryPath(void);\n',
            '/* MediaRemoteUI only: call once on the main queue before ANY shared-store\n'
            ' * operation. Failure leaves the root unchanged; no caller-supplied path. */\n'
            'FOUNDATION_EXPORT BOOL ICUseExpandedRemoteStore(void);\n',
            '/* Pure normalized expanded-only projection for runtime and preview. Does not\n'
            ' * inherit compact settings or enable either presentation. */\n'
            'FOUNDATION_EXPORT NSDictionary *ICExpandedDisplaySettings(NSDictionary *settings);\n',
            '/* Shares the media store/validation, never the compact selection. */\n'
            'FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedExpandedAsset(void);\n',
        )
        old = HEADER
        for addition in additions:
            self.assertEqual(old.count(addition), 1)
            old = old.replace(addition, '')
        self.assertEqual(sha(old), '03425b1fc06e18ec0d293b8f264aa9218a052bc37156b5e31ed7b45e82c3d5f8')

    def test_display_projection_is_normalized_pure_and_expanded_only(self):
        body = block(SOURCE, 'NSDictionary *ICExpandedDisplaySettings(')
        self.assertIn('ICNormalizeSettings([settings isKindOfClass:NSDictionary.class] ? settings : @{})', body)
        self.assertEqual(re.findall(r'@"(\w+)"\s*:\s*normalized\[@"(\w+)"\]', body), list(MAPPING.items()))
        self.assertNotRegex(body, r'ICWithStore|ICReadSettings|ICWriteSettings|ICDefaults|ICAssetLocked')
        self.assertNotRegex(body, r'normalized\[@"(?!expanded)')
        self.assertEqual(len(MAPPING), 11)
        self.assertNotIn('mode', MAPPING)

    def test_expanded_asset_reader_only_changes_selection_key(self):
        compact = block(SOURCE, 'NSDictionary *ICSelectedAsset(')
        expanded = block(SOURCE, 'NSDictionary *ICSelectedExpandedAsset(')
        self.assertEqual(expanded, compact.replace('ICSelectedAsset(', 'ICSelectedExpandedAsset(')
                         .replace('@"selectedID"', '@"expandedSelectedID"'))
        self.assertEqual(expanded.count('ICWithStore('), 1)
        self.assertEqual(expanded.count('ICAssetLocked(root, ICSettingsLocked(root)[@"expandedSelectedID"])'), 1)
        self.assertNotIn('ICWriteSettings', expanded)

    def test_write_only_adds_expanded_validation_before_one_atomic_save(self):
        body = block(SOURCE, 'BOOL ICWriteSettings(')
        addition = ('        NSString *expandedSelected = normalized[@"expandedSelectedID"];\n'
                    '        if (expandedSelected.length && !ICAssetLocked(root, expandedSelected)) '
                    'normalized[@"expandedSelectedID"] = @"";\n')
        self.assertEqual(body.count(addition), 1)
        self.assertEqual(sha(body.replace(addition, '')),
                         'd065edea8b229e5f9dd63ed123e8755ca62536fbf93d37f31464aa96ddb1c7a3')
        steps = ['ICWithStore(', '[ICSettingsLocked(root) mutableCopy]',
                 '[merged addEntriesFromDictionary:input]', 'ICNormalizeSettings(merged)',
                 'if (selected.length && !ICAssetLocked(root, selected))',
                 'if (expandedSelected.length && !ICAssetLocked(root, expandedSelected))',
                 'ICAtomicPlist(root, @"settings.plist", normalized, inner)', 'if (ok) ICNotify()']
        positions = [body.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(body.count('ICAtomicPlist('), 1)

    def test_delete_only_adds_independent_clears_before_one_atomic_save(self):
        body = block(SOURCE, 'BOOL ICDeleteAsset(')
        changed = ('        BOOL selected = [settings[@"selectedID"] isEqualToString:uuid];\n'
                   '        BOOL expandedSelected = [settings[@"expandedSelectedID"] isEqualToString:uuid];\n'
                   '        if (selected || expandedSelected) {\n'
                   '            if (selected) settings[@"selectedID"] = @"";\n'
                   '            if (expandedSelected) settings[@"expandedSelectedID"] = @"";\n')
        original = ('        if ([settings[@"selectedID"] isEqualToString:uuid]) {\n'
                    '            settings[@"selectedID"] = @"";\n')
        self.assertEqual(body.count(changed), 1)
        self.assertEqual(sha(body.replace(changed, original)),
                         'ebcdf582c8a19527222bccd523ae9b5438c16be05949de39a5174e554ea9037f')
        self.assertEqual(body.count('ICAtomicPlist('), 1)
        save = body.index('ICAtomicPlist(')
        self.assertLess(body.index('if (selected) settings[@"selectedID"] = @"";'), save)
        self.assertLess(body.index('if (expandedSelected) settings[@"expandedSelectedID"] = @"";'), save)
        self.assertIn('(void)renameat(library, trash.fileSystemRepresentation, library, uuid.fileSystemRepresentation);', body)
        self.assertLess(save, body.index('ICRemoveDirectory('))

    def test_remote_store_uses_exact_process_bundle_and_main_thread_gate(self):
        body = block(SOURCE, 'BOOL ICUseExpandedRemoteStore(')
        guard = ('    if (!NSThread.isMainThread ||\n'
                 '        ![NSProcessInfo.processInfo.processName isEqualToString:@"MediaRemoteUI"] ||\n'
                 '        ![NSBundle.mainBundle.bundleIdentifier.lowercaseString '
                 'isEqualToString:@"com.apple.mediaremoteui"]) return NO;')
        self.assertIn(guard, body)
        self.assertIn('BOOL ICUseExpandedRemoteStore(void)', body)
        self.assertLess(body.index(guard), body.index('pthread_mutex_lock(&ICOwnCacheMutex)'))
        self.assertLess(body.index(guard), body.index('NSHomeDirectory()'))
        self.assertNotRegex(body, r'ICReadSettings|ICSettingsLocked|ICWriteSettings|ICWithStore|ICPlistAt|NSUserDefaults|ICDefaults')

    def test_remote_store_has_fixed_cache_destination_and_other_paths_unchanged(self):
        body = block(SOURCE, 'BOOL ICUseExpandedRemoteStore(')
        steps = ['NSHomeDirectory()', 'URLForDirectory:NSCachesDirectory',
                 'inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL',
                 'ICCanonicalOwnCache(home.fileSystemRepresentation, cache.fileSystemRepresentation, canonical)',
                 'ICOpenPinnedOwnCache(canonical, strlen(canonical), NULL)',
                 'ICOwnCachePin = st;', 'ICOwnCacheFD = fd;',
                 'ICRoot = [[ICOwnCache stringByAppendingPathComponent:@"com.jsxl.islandcanvas.expanded"] copy];',
                 'ICRemoteStore = YES;', 'return valid;']
        positions = [body.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(SOURCE.count(REMOTE_ROOT_DECLARATION), 1)
        self.assertEqual(len(re.findall(r'(?m)^\s+ICRoot\s*=', SOURCE)), 1)
        self.assertEqual(re.findall(r'(?m)^\s+ICRemoteStore\s*=\s*(YES|NO);', SOURCE), ['YES'])
        self.assertIn('static BOOL ICRemoteStore = NO;', SOURCE)
        self.assertIn('NSString * const ICSettingsPath = @"/var/mobile/Library/IslandCanvas/settings.plist";', SOURCE)
        self.assertNotRegex(body, r'mkdir|open\(|write\(|ICNotify|ICSelectedAsset')

    def test_own_cache_read_source_is_pinned_readonly_and_separate_from_foreign_sidecar(self):
        gate = block(SOURCE, 'BOOL ICUseExpandedRemoteStore(')
        getter = block(SOURCE, 'NSString *ICExpandedOwnCachePath(')
        capability = block(SOURCE, 'int ICOpenExpandedOwnCache(')
        pin = block(SOURCE, 'static int ICOpenPinnedOwnCache(')
        root = block(SOURCE, 'static int ICOpenRemoteRoot(')
        fullpath = block(SOURCE, 'static int ICOpenRemoteRootPath(')
        for body in (getter, capability):
            self.assertIn('pthread_mutex_lock(&ICOwnCacheMutex)', body)
            self.assertIn('pthread_mutex_unlock(&ICOwnCacheMutex)', body)
            self.assertNotRegex(body, r'ICUseExpandedRemoteStore\(|NSHomeDirectory\(|URLForDirectory:')
        self.assertIn('ICOwnCacheFD >= 0 ? [ICOwnCache copy] : nil', getter)
        self.assertNotRegex(getter, r'\b(?:open|openat|fstat|write|mkdir|flock)\s*\(')
        self.assertIn('if (ICOwnCacheFD < 0) errno = EPERM;', capability)
        self.assertIn('&ICOwnCachePin', capability)
        self.assertIn('ICOwnCacheFD >= 0', gate)
        self.assertLess(gate.index('ICOwnCacheFD >= 0'), gate.index('NSHomeDirectory()'))
        for token in ('ICOpenRemoteRootPath(path, length)', 'fstat(fd, &st)',
                      '!S_ISDIR(st.st_mode)', 'st.st_uid != geteuid()',
                      'st.st_dev != pin->st_dev', 'st.st_ino != pin->st_ino', 'ESTALE'):
            self.assertIn(token, pin)
        self.assertIn('O_NOFOLLOW_ANY', fullpath)
        self.assertIn('ICOpenExpandedOwnCache()', root)
        self.assertIn('openat(caches, "com.jsxl.islandcanvas.expanded",', root)
        self.assertIn('O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC', root)
        self.assertIn('st.st_uid != geteuid() || (st.st_mode & 07777) != 0700', root)
        self.assertNotRegex(getter + capability + pin + root + fullpath,
                            r'\b(?:mkdir|mkdirat|fchmod|write|pwrite)\s*\(|O_CREAT|O_RDWR|O_WRONLY|'
                            r'ICRootDirectory\(|ICBVerifyContainer|MCMMetadata')
        bridge = (ROOT / 'src/ICExpandedBridge.m').read_text()
        foreign = block(bridge, 'static int ICBOpenDestination(')
        self.assertIn('ICBContainerMatches(container)', foreign)
        verifier = block(bridge, 'static BOOL ICBContainerMatchesWithError(')
        self.assertIn('ICBDataAtWithError(container, ".com.apple.mobile_container_manager.metadata.plist"', verifier)
        self.assertLess(foreign.index('ICBContainerMatches(container)'), foreign.index('ICBDirectoryAt(container'))

    def test_root_path_getter_is_pure_and_legacy_getter_only_ensures_compact(self):
        self.assertEqual(block(SOURCE, 'NSString *ICRootDirectoryPath('),
                         'NSString *ICRootDirectoryPath(void) {\n    return [ICRoot copy];\n}')
        self.assertEqual(block(SOURCE, 'NSString *ICRootDirectory('),
                         'NSString *ICRootDirectory(void) {\n'
                         '    if (!ICRemoteStore)\n'
                         '        ICWithStore(^BOOL(int root, NSError **error) { (void)root; (void)error; return YES; }, NULL);\n'
                         '    return ICRootDirectoryPath();\n}')

    def test_all_other_source_is_unchanged_from_beta6(self):
        # Root/store-only beta10 changes have dedicated source/native contracts
        # in test-expanded-root-shared.py, not a blanket new whole-file hash.
        self.assertEqual(SOURCE.count(REMOTE_ROOT_DECLARATION), 1)
        masked = SOURCE.replace(REMOTE_ROOT_DECLARATION,
                                'static NSString * const ICRoot = @"/var/mobile/Library/IslandCanvas";')
        masked = masked.replace('#import <limits.h>\n', '').replace('static BOOL ICRemoteStore = NO;\n', '')
        masked = masked.replace('#import <pthread.h>\n', '')
        own_statics = (
            '/* Published only by the MRUI main-thread gate. Retaining the descriptor for\n'
            ' * process lifetime prevents inode reuse from impersonating the pinned cache. */\n'
            'static pthread_mutex_t ICOwnCacheMutex = PTHREAD_MUTEX_INITIALIZER;\n'
            'static NSString *ICOwnCache;\n'
            'static int ICOwnCacheFD = -1;\n'
            'static struct stat ICOwnCachePin;\n')
        self.assertEqual(masked.count(own_statics), 1)
        masked = masked.replace(own_statics, '')
        for signature in ('static NSDictionary *ICDefaults(', 'static NSDictionary *ICNormalizeSettings(',
                          'BOOL ICWriteSettings(', 'BOOL ICDeleteAsset(', 'static BOOL ICWithStore(',
                          'NSString *ICRootDirectory('):
            masked = masked.replace(block(masked, signature), signature)
        for signature in ('NSDictionary *ICExpandedDisplaySettings(', 'NSDictionary *ICSelectedExpandedAsset(',
                          'BOOL ICUseExpandedRemoteStore(', 'NSString *ICRootDirectoryPath(',
                          'static int ICOpenRemoteRootPath(', 'static int ICOpenRemoteRoot(',
                          'static BOOL ICCanonicalOwnCache(', 'static int ICOpenPinnedOwnCache(',
                          'NSString *ICExpandedOwnCachePath(', 'int ICOpenExpandedOwnCache('):
            masked = masked.replace(block(masked, signature), '')
        masked = masked.replace(
            '/* No path standardization or realpath: only Darwin\'s system /var alias may be\n'
            ' * rewritten. O_NOFOLLOW_ANY rejects symlinks in EVERY component with one open,\n'
            ' * without requiring read access to the container\'s shared ancestor directories. */\n', '')
        masked = masked.replace(
            '/* This shape/relationship check is NOT authorization by UUID. Its only\n'
            ' * production caller supplies Foundation\'s own process home and cache URL,\n'
            ' * behind the main-thread/process/bundle gate, never getenv("HOME") or a path\n'
            ' * argument. Normalize ONLY the system /var alias; reject every other spelling. */\n', '')
        # Ignore blank separators required when inserting functions.
        masked = '\n'.join(line for line in masked.splitlines() if line.strip())
        self.assertEqual(sha(masked), '04c881bbea365793bde394e432f8939090ddb194a9b853e8782dd6f0024b292e')


class ExpandedIndependentModelContracts(unittest.TestCase):
    def assert_keys_equal(self, left, right, keys):
        for key in keys:
            with self.subTest(key=key):
                self.assertEqual(left[key], right[key])

    def test_remote_store_rejects_non_mru_and_spoofed_process_bundle_pairs(self):
        cases = (('SpringBoard', 'com.apple.springboard'),
                 ('Preferences', 'com.apple.Preferences'),
                 ('MediaRemoteUI', 'com.apple.springboard'),
                 ('SpringBoard', 'com.apple.mediaremoteui'),
                 ('mediaremoteui', 'com.apple.mediaremoteui'),
                 ('MediaRemoteUIHelper', 'com.apple.mediaremoteui'),
                 ('MediaRemoteUI', 'com.apple.mediaremoteui.helper'),
                 ('MediaRemoteUI', ' com.apple.mediaremoteui'),
                 ('../MediaRemoteUI', 'com.apple.mediaremoteui'),
                 ('MediaRemoteUI', None), (None, 'com.apple.mediaremoteui'),
                 ('', ''), ('MediaRemoteUI', ''))
        for process, bundle in cases:
            with self.subTest(process=process, bundle=bundle):
                self.assertEqual(model_remote_store(process, bundle, '/Container/Library/Caches'),
                                 (False, DEFAULT_ROOT))
                self.assertEqual(model_remote_store(process, bundle, '/Container/Library/Caches',
                                                    root='/already-selected-root'),
                                 (False, '/already-selected-root'))

    def test_remote_store_requires_main_thread_and_nonempty_system_cache(self):
        for cache, main_thread in ((None, True), ('', True), ('/Caches', False), ('', False)):
            with self.subTest(cache=cache, main_thread=main_thread):
                self.assertEqual(model_remote_store('MediaRemoteUI', 'com.apple.MediaRemoteUI',
                                                    cache, main_thread), (False, DEFAULT_ROOT))

    def test_remote_store_accepts_only_fixed_suffix_in_mru_system_cache(self):
        for bundle in ('com.apple.mediaremoteui', 'com.apple.MediaRemoteUI', 'COM.APPLE.MEDIAREMOTEUI'):
            with self.subTest(bundle=bundle):
                result = model_remote_store('MediaRemoteUI', bundle, '/Container/Library/Caches')
                self.assertEqual(result, (True, '/Container/Library/Caches/' + REMOTE_SUFFIX))
                self.assertNotEqual(result[1], DEFAULT_ROOT)
                self.assertEqual(model_remote_store('MediaRemoteUI', bundle, '/Container/Library/Caches',
                                                    root=result[1]), result)

    def test_defaults_are_off_empty_and_exact_for_both_presentations(self):
        compact = {'enabled': False, 'mode': 0, 'selectedID': '', 'speed': 1, 'size': 28,
                   'offsetX': 0, 'offsetY': 0, 'opacity': 1, 'fitMode': 0,
                   'showWhenPaused': False, 'rotateArtwork': False, 'rotationDuration': 8}
        expanded = {expanded: compact[canonical] for canonical, expanded in MAPPING.items()}
        self.assertEqual(model_normalize({}), dict(compact, **expanded))
        self.assertEqual(model_display({}), {key: compact[key] for key in MAPPING})

    def test_legacy_full_dictionary_does_not_seed_expanded_settings(self):
        legacy = {'enabled': True, 'mode': 2, 'selectedID': A, 'speed': 3, 'size': 61,
                  'offsetX': -100, 'offsetY': 150, 'opacity': .2, 'fitMode': 1,
                  'showWhenPaused': True, 'rotateArtwork': True, 'rotationDuration': 27}
        normalized = model_normalize(legacy)
        self.assert_keys_equal(normalized, legacy, LEGACY_DEFAULTS)
        self.assertEqual(model_display(legacy), model_display({}))

    def test_selection_does_not_auto_enable_either_presentation(self):
        for update in ({'selectedID': A}, {'expandedSelectedID': B},
                       {'selectedID': A, 'expandedSelectedID': B}):
            with self.subTest(update=update):
                store = StoreModel()
                self.assertTrue(store.write(update))
                self.assertFalse(store.settings['enabled'])
                self.assertFalse(store.settings['expandedEnabled'])

    def test_enable_does_not_auto_select_or_enable_the_other_presentation(self):
        for switch, other in (('enabled', 'expandedEnabled'), ('expandedEnabled', 'enabled')):
            with self.subTest(switch=switch):
                store = StoreModel()
                self.assertTrue(store.write({switch: True}))
                self.assertTrue(store.settings[switch])
                self.assertFalse(store.settings[other])
                self.assertEqual(store.settings['selectedID'], '')
                self.assertEqual(store.settings['expandedSelectedID'], '')

    def test_each_single_key_increment_preserves_every_other_key(self):
        compact = {'enabled': True, 'mode': 2, 'selectedID': A, 'speed': 3, 'size': 61,
                   'offsetX': -100, 'offsetY': 150, 'opacity': .2, 'fitMode': 1,
                   'showWhenPaused': True, 'rotateArtwork': True, 'rotationDuration': 27}
        expanded = {expanded: compact[canonical] for canonical, expanded in MAPPING.items()}
        expanded['expandedSelectedID'] = B
        initial = dict(compact, **expanded)
        targets = model_normalize({})
        targets['selectedID'], targets['expandedSelectedID'] = B, A
        for key in initial:
            with self.subTest(key=key):
                store = StoreModel(initial)
                self.assertTrue(store.write({key: targets[key]}))
                expected = dict(initial, **{key: targets[key]})
                self.assertEqual(store.settings, expected)
                self.assertEqual((store.saves, store.notifications), (1, 1))

    def test_interleaved_incremental_updates_remain_independent(self):
        store = StoreModel()
        for update in ({'selectedID': A, 'speed': 2, 'enabled': True},
                       {'expandedSelectedID': B, 'expandedSpeed': 3},
                       {'expandedEnabled': True}, {'size': 44},
                       {'enabled': False}, {'expandedOpacity': .4}):
            self.assertTrue(store.write(update))
        self.assertEqual((store.settings['selectedID'], store.settings['expandedSelectedID']), (A, B))
        self.assertEqual((store.settings['speed'], store.settings['expandedSpeed']), (2, 3))
        self.assertEqual((store.settings['size'], store.settings['expandedSize']), (44, 28))
        self.assertEqual((store.settings['enabled'], store.settings['expandedEnabled']), (False, True))
        self.assertEqual((store.settings['opacity'], store.settings['expandedOpacity']), (1, .4))
        self.assertEqual((store.saves, store.notifications), (6, 6))

    def test_empty_selection_only_clears_its_own_key_without_switch_changes(self):
        for key, other in (('selectedID', 'expandedSelectedID'), ('expandedSelectedID', 'selectedID')):
            with self.subTest(key=key):
                store = StoreModel({'selectedID': A, 'expandedSelectedID': B,
                                    'enabled': True, 'expandedEnabled': True})
                before = dict(store.settings)
                self.assertTrue(store.write({key: ''}))
                self.assertEqual(store.settings, dict(before, **{key: ''}))
                self.assertEqual(store.settings[other], before[other])

    def test_invalid_selection_clears_only_corresponding_presentation(self):
        bad_values = (MISSING, INVALID, A.lower(), '../' + A, A + '\n', 123, None, [], {}, '', 'broken')
        for key, other in (('selectedID', 'expandedSelectedID'), ('expandedSelectedID', 'selectedID')):
            for value in bad_values:
                with self.subTest(key=key, value=value):
                    store = StoreModel({'selectedID': A, 'expandedSelectedID': B,
                                        'enabled': True, 'expandedEnabled': True})
                    before = dict(store.settings)
                    self.assertTrue(store.write({key: value}))
                    self.assertEqual(store.settings, dict(before, **{key: ''}))
                    self.assertEqual(store.settings[other], before[other])
                    self.assertEqual((store.saves, store.notifications), (1, 1))

    def test_two_invalid_choices_are_cleared_in_one_save(self):
        store = StoreModel({'selectedID': A, 'expandedSelectedID': B})
        self.assertTrue(store.write({'selectedID': MISSING, 'expandedSelectedID': INVALID}))
        self.assertEqual((store.settings['selectedID'], store.settings['expandedSelectedID']), ('', ''))
        self.assertEqual((store.saves, store.notifications), (1, 1))

    def test_stale_selection_validation_remains_independent_on_unrelated_write(self):
        for key, other in (('selectedID', 'expandedSelectedID'), ('expandedSelectedID', 'selectedID')):
            with self.subTest(key=key):
                store = StoreModel({key: MISSING, other: A})
                self.assertTrue(store.write({'expandedSize': 40}))
                self.assertEqual(store.settings[key], '')
                self.assertEqual(store.settings[other], A)

    def test_uuid_requires_exact_canonical_uppercase_or_empty(self):
        for value in (A, B, MISSING, '00000000-0000-0000-0000-000000000000'):
            with self.subTest(value=value):
                self.assertEqual(canonical_uuid(value), value)
        for value in ('', A.lower(), '{' + A + '}', A.replace('-', ''), A + '\n', ' ' + A,
                      A + '/x', '../' + A, 'G' + A[1:], A[:-1], None, 5, [], {}, uuid.UUID(A)):
            with self.subTest(value=value):
                self.assertEqual(canonical_uuid(value), '')
                self.assertEqual(model_normalize({'selectedID': value})['selectedID'], '')
                self.assertEqual(model_normalize({'expandedSelectedID': value})['expandedSelectedID'], '')

    def test_all_legacy_and_expanded_numeric_boundaries(self):
        for canonical, (fallback, low, high, integral) in RANGES.items():
            keys = (canonical,) if canonical == 'mode' else (canonical, MAPPING[canonical])
            cases = ((low - 1000, low), (low, low), (high, high), (high + 1000, high),
                     ((low + high) / 2, (low + high) / 2))
            for key in keys:
                for value, expected in cases:
                    with self.subTest(key=key, value=value):
                        actual = model_normalize({key: value})[key]
                        self.assertEqual(actual, int(expected) if integral else expected)
                        if integral:
                            self.assertIs(type(actual), int)

    def test_wrong_types_and_nonfinite_numbers_use_per_key_fallback(self):
        for canonical, (fallback, _low, _high, _integral) in RANGES.items():
            keys = (canonical,) if canonical == 'mode' else (canonical, MAPPING[canonical])
            for key in keys:
                for value in (None, '3', '', [], {}, float('nan'), float('inf'), -float('inf')):
                    with self.subTest(key=key, value=value):
                        self.assertEqual(model_normalize({key: value})[key], fallback)

    def test_numeric_boolean_inputs_follow_number_and_bool_type_rules(self):
        for canonical in BOOLEAN_KEYS:
            for key in (canonical, MAPPING[canonical]):
                for value, expected in ((True, True), (False, False), (0, False), (-2, True),
                                        (.3, True), ('YES', False), ('1', False), ([], False), (None, False)):
                    with self.subTest(key=key, value=value):
                        self.assertIs(model_normalize({key: value})[key], expected)
        self.assertEqual(model_normalize({'expandedSpeed': False})['expandedSpeed'], .25)
        self.assertEqual(model_normalize({'size': True})['size'], 16)

    def test_fit_modes_are_truncated_integers_and_no_expanded_mode_exists(self):
        for key in ('fitMode', 'expandedFitMode'):
            for value, expected in ((-.5, 0), (.99, 0), (1, 1), (1.9, 1), (100, 1)):
                with self.subTest(key=key, value=value):
                    self.assertEqual(model_normalize({key: value})[key], expected)
                    self.assertIs(type(model_normalize({key: value})[key]), int)
        normalized = model_normalize({'mode': 1.9, 'expandedMode': 2})
        self.assertEqual(normalized['mode'], 1)
        self.assertNotIn('expandedMode', normalized)

    def test_projection_does_not_mutate_input_or_resolve_assets(self):
        settings = {'enabled': True, 'selectedID': A, 'speed': 4,
                    'expandedEnabled': False, 'expandedSelectedID': MISSING,
                    'expandedSpeed': 100, 'expandedOffsetX': -999,
                    'expandedFitMode': .9, 'expandedRotateArtwork': True,
                    'unknown': {'not': 'forwarded'}}
        before = copy.deepcopy(settings)
        display = model_display(settings)
        self.assertEqual(settings, before)
        self.assertEqual(set(display), set(MAPPING))
        self.assertEqual(display['selectedID'], MISSING)  # Normalization is not asset I/O.
        self.assertFalse(display['enabled'])
        self.assertEqual(display['speed'], 4)
        self.assertEqual(display['offsetX'], -120)
        self.assertEqual(display['fitMode'], 0)
        self.assertTrue(display['rotateArtwork'])
        for invalid in (None, [], 'not a dictionary', 17):
            self.assertEqual(model_display(invalid), model_display({}))

    def test_unknown_keys_are_not_persisted_or_projected(self):
        store = StoreModel()
        self.assertTrue(store.write({'arbitrary': A, 'expandedMode': 1,
                                     'expandedSelectedId': B, 'expandedEnabled': True}))
        self.assertEqual(set(store.settings), set(LEGACY_DEFAULTS) | set(EXPANDED_DEFAULTS))
        self.assertEqual(set(model_display(store.settings)), set(MAPPING))
        self.assertEqual(store.settings['expandedSelectedID'], '')

    def test_readers_use_shared_library_but_independent_selection_and_switches(self):
        for enabled in (False, True):
            for expanded_enabled in (False, True):
                with self.subTest(enabled=enabled, expanded_enabled=expanded_enabled):
                    store = StoreModel({'selectedID': A, 'expandedSelectedID': B,
                                        'enabled': enabled, 'expandedEnabled': expanded_enabled})
                    before = copy.deepcopy(store.settings)
                    self.assertEqual(store.selected_asset()['id'], A)
                    self.assertEqual(store.selected_asset(expanded=True)['id'], B)
                    self.assertEqual(store.settings, before)
                    self.assertEqual((store.saves, store.notifications), (0, 0))
        shared = StoreModel({'selectedID': A, 'expandedSelectedID': A})
        self.assertEqual(shared.selected_asset(), shared.selected_asset(expanded=True))

    def test_empty_stale_or_invalid_reads_never_fall_back_or_mutate(self):
        for key, expanded, other in (('selectedID', False, 'expandedSelectedID'),
                                     ('expandedSelectedID', True, 'selectedID')):
            for invalid in ('', MISSING, INVALID, A.lower(), '../' + A):
                with self.subTest(key=key, value=invalid):
                    store = StoreModel({key: invalid, other: B})
                    before = copy.deepcopy(store.settings)
                    self.assertIsNone(store.selected_asset(expanded=expanded))
                    self.assertEqual(store.selected_asset(expanded=not expanded)['id'], B)
                    self.assertEqual(store.settings, before)
                    self.assertEqual(store.saves, 0)

    def test_delete_shared_selection_clears_both_once_and_keeps_switches(self):
        for enabled in (False, True):
            for expanded_enabled in (False, True):
                with self.subTest(enabled=enabled, expanded_enabled=expanded_enabled):
                    store = StoreModel({'selectedID': A, 'expandedSelectedID': A,
                                        'enabled': enabled, 'expandedEnabled': expanded_enabled,
                                        'speed': 2, 'expandedSpeed': 3})
                    before = dict(store.settings)
                    self.assertTrue(store.delete(A))
                    self.assertEqual(store.settings, dict(before, selectedID='', expandedSelectedID=''))
                    self.assertNotIn(A, store.library)
                    self.assertEqual((store.saves, store.notifications), (1, 1))

    def test_delete_one_selection_only_clears_its_own_key_once(self):
        for key, other in (('selectedID', 'expandedSelectedID'), ('expandedSelectedID', 'selectedID')):
            for other_choice in ('', B):
                with self.subTest(key=key, other_choice=other_choice):
                    store = StoreModel({key: A, other: other_choice, 'enabled': True,
                                        'expandedEnabled': True, 'size': 48, 'expandedSize': 60})
                    before = dict(store.settings)
                    self.assertTrue(store.delete(A))
                    self.assertEqual(store.settings, dict(before, **{key: ''}))
                    self.assertEqual(store.settings[other], other_choice)
                    self.assertEqual((store.saves, store.notifications), (1, 1))

    def test_delete_unselected_item_does_not_save_or_change_settings(self):
        store = StoreModel({'selectedID': B, 'expandedSelectedID': B})
        before = dict(store.settings)
        self.assertTrue(store.delete(A))
        self.assertEqual(store.settings, before)
        self.assertNotIn(A, store.library)
        self.assertEqual((store.saves, store.notifications), (0, 1))

    def test_delete_invalid_or_missing_identifier_has_no_side_effect(self):
        for value in (MISSING, INVALID, A.lower(), '../' + A, None, '', 'bad'):
            with self.subTest(value=value):
                store = StoreModel({'selectedID': A, 'expandedSelectedID': B})
                before = copy.deepcopy((store.settings, store.library))
                self.assertFalse(store.delete(value))
                self.assertEqual((store.settings, store.library), before)
                self.assertEqual((store.saves, store.notifications), (0, 0))

    def test_delete_atomic_save_failure_preserves_library_and_both_choices(self):
        for choices in ({'selectedID': A, 'expandedSelectedID': B},
                        {'selectedID': B, 'expandedSelectedID': A},
                        {'selectedID': A, 'expandedSelectedID': A}):
            with self.subTest(choices=choices):
                store = StoreModel(choices)
                before = copy.deepcopy((store.settings, store.library))
                self.assertFalse(store.delete(A, fail_save=True))
                self.assertEqual((store.settings, store.library), before)
                self.assertEqual((store.saves, store.notifications), (1, 0))

    def test_write_invalid_input_and_atomic_failure_leave_settings_unchanged(self):
        store = StoreModel({'selectedID': A, 'expandedSelectedID': B})
        before = copy.deepcopy((store.settings, store.library))
        for invalid in (None, [], 'not a dictionary', 17):
            self.assertFalse(store.write(invalid))
            self.assertEqual((store.settings, store.library), before)
        self.assertEqual((store.saves, store.notifications), (0, 0))
        self.assertFalse(store.write({'selectedID': MISSING, 'expandedSelectedID': A,
                                      'enabled': True, 'expandedEnabled': True}, fail_save=True))
        self.assertEqual((store.settings, store.library), before)
        self.assertEqual((store.saves, store.notifications), (1, 0))


if __name__ == '__main__':
    print('STATIC SOURCE CONTRACTS + INDEPENDENT PYTHON MODEL ONLY; '
          'NOT Objective-C execution or device tests. Baseline ' + BASELINE, flush=True)
    unittest.main(verbosity=2)
