#!/usr/bin/env python3
"""Static contracts + an INDEPENDENT Python model, NOT Objective-C execution.

No device, SDK, filesystem-store simulation or third-party modules are used.
The model specifies settings/selection transactions with an asset-validity oracle;
actual ObjC locking, plist I/O, media decoding and on-device behavior are untested.
Unchanged Shared regions retain exact hashes from 62efd8e (including the older
beta6 helper/transaction hashes below). Beta12's own-cache diagnostics/retry and
30 MiB image/GIF-only changes use focused safety contracts, NOT refreshed hashes
of changed code or an ignored media tail. Beta15's conditional shared-asset
cleanup is an exact reversible delta over the frozen delete body, with separate
store-lock/rollback, matching-only writer-mutex and controller-call contracts.
Also run test-own-cache-bootstrap.py
and test-media-image-only.py for their production-C -O0/-O2 and source contracts;
this standalone test does not execute those companion suites implicitly.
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
DECORATIONS_SOURCE = (ROOT / 'Shared/ICDecorations.m').read_text(encoding='utf-8')
MATERIAL_CONTROLLER = (ROOT / 'prefs/ICDecorationMaterialController.m').read_text(encoding='utf-8')
# Frozen pre-beta12 commit; runtime tests never read Git or bless working-tree hashes.
BASELINE = '62efd8efccae30f8b9cb81a444bd80b7598acc79'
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
EXPANDED_RIGHT_DEFAULTS = {
    'expandedRightEnabled': '@NO', 'expandedRightSelectedID': '@""',
    'expandedRightSpeed': '@1.0', 'expandedRightSize': '@28.0',
    'expandedRightOffsetX': '@0.0', 'expandedRightOffsetY': '@0.0',
    'expandedRightOpacity': '@1.0', 'expandedRightFitMode': '@0',
    'expandedRightShowWhenPaused': '@NO', 'expandedRightRotateArtwork': '@NO',
    'expandedRightRotationDuration': '@8.0',
}
MAPPING = {
    'enabled': 'expandedEnabled', 'selectedID': 'expandedSelectedID',
    'speed': 'expandedSpeed', 'size': 'expandedSize', 'offsetX': 'expandedOffsetX',
    'offsetY': 'expandedOffsetY', 'opacity': 'expandedOpacity',
    'fitMode': 'expandedFitMode', 'showWhenPaused': 'expandedShowWhenPaused',
    'rotateArtwork': 'expandedRotateArtwork',
    'rotationDuration': 'expandedRotationDuration',
}
RIGHT_MAPPING = {canonical: 'expandedRight' + expanded[len('expanded'):]
                 for canonical, expanded in MAPPING.items()}
SELECTION_KEYS = ('selectedID', 'expandedSelectedID', 'expandedRightSelectedID')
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


def uncomment(text):
    # Preserve literals; public documentation is not part of its signature.
    return re.sub(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'',
                  lambda m: ' ' if m.group().startswith(('/*', '//')) else m.group(), text, flags=re.S)


def definition(source, start):
    """Balanced definition, including one-line methods, strings and blocks."""
    opening = source.index('{', start)
    tokens = re.compile(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[{}]', re.S)
    depth = 0
    for match in tokens.finditer(source, opening):
        if match.group() == '{':
            depth += 1
        elif match.group() == '}':
            depth -= 1
            if not depth:
                return source[start:match.end()]
    raise ValueError('Unclosed production definition')


def source_units(source):
    """Inventory functions/classes/methods; extra or duplicate code cannot hide."""
    found = {}

    def add(name, body):
        if name in found:
            raise ValueError('Duplicate production definition: ' + name)
        found[name] = body

    for match in re.finditer(r'(?m)^(?:static )?[A-Za-z_][\w<>, *]*\b(IC\w+)\s*\(', source):
        opening = source.find('{', match.end())
        semicolon = source.find(';', match.end())
        if semicolon >= 0 and (opening < 0 or semicolon < opening):
            continue  # A forward declaration is not a production definition.
        add(match.group(1), definition(source, match.start()))
    for match in re.finditer(r'(?ms)^@(interface|implementation) (IC\w+)[^\n]*\n.*?^@end', source):
        kind, name = match.group(1, 2)
        if kind == 'interface' or name != 'ICMediaView':
            add('@' + kind + ' ' + name, match.group())
        else:
            for method in re.finditer(r'(?m)^[-+] \([^)]+\)([A-Za-z_]\w*)', match.group()):
                body = definition(match.group(), method.start())
                signature = body.split('{', 1)[0]
                selector = ''.join(n + ':' for n in re.findall(r'([A-Za-z_]\w*)\s*:', signature)) or method.group(1)
                add('ICMediaView.' + selector, body)
    return found


# Frozen hashes from `git show 62efd8e:Shared/ICShared.m`, never refreshed.
# Only the exact flag/delete edits audited below may be reversed before hashing;
# all other changed/added units are enumerated separately, never re-hashed.
UNCHANGED_HASHES = {
    'ICFail': 'bbea5c902c07ab1df686cb3202ccf2641fba8139a398e5af0b5be3be0aa9f5e2',
    'ICPosixFail': '502934aa768c4eba7e61f779f8ec636bbd47499bc18779c9d48edc0c5f98e472',
    'ICUUID': '53fbf910f0af9bedaef04c73a2de0b86f4ed09450975caa19e86e9b37fbf25a0',
    'ICName': 'cc327278a3f81a1481515cd45de6cabf916cd46d193cebd5e8f25836435b8eb2',
    'ICNumber': '515322f802485a26757a57b935780952ce167b627a6a3f351c2d889b69b74ebe',
    'ICBoolean': '71586a2316cd177efcf95dc1b7fce3aeb41dd3abd1053e71ea5fb5644e395954',
    'ICDefaults': '199d2cbe21ac780f5310be0a8ebbde5db75d309e38c47deac71c29707a8b0eb4',
    'ICNormalizeSettings': '71acf2dfdee7a5610e088bbe24475479f9897dd7b7dae890f070b996676325c1',
    'ICExpandedDisplaySettings': 'db41a88e4ad850e0e2115f6368fc37fc4c551890f7bb630b1ce2611518102960',
    'ICOpenRemoteRootPath': '3a60ac8beb71f15a705fdae188acdeadfe41e1b74c8bb18f444e102c21cf383f',
    'ICOpenPinnedOwnCache': '69f31f15a3a1db70f7e07f333b5477907d8542dfb42d768b6816210c8a0d0d50',
    'ICExpandedOwnCachePath': '12ed62ddc8d62d9dd7ee59d3fbeaa5e6ba126aa1d0a088befed8318c0d65a39c',
    'ICOpenExpandedOwnCache': 'c1d6569af01686cdc2cee02caa077a0d5fc79ab3762d41ee72b05b37fc9e9862',
    'ICOpenRemoteRoot': 'e45ee4ed4bfb4eaaffe8f59063c1a1dacf1332fb32cddd700fbf188f39182249',
    'ICWithStore': '074dc927d62ac36697196e36a38ae3191422cff67f82a0df03134e7f5467b7b6',
    'ICOpenLibrary': '04e9b004c34b07f973daf93dcb6c99550de8aec38e8b1d7c35a7c4e8056db07a',
    'ICFileStat': '0feb3c37f753e6c13bda6fa2e7600f8e0c2b60033aad72f6144f5dd3783b839f',
    'ICDataAt': 'f5daa807093702b2b2997357018293af1297971f766c4ca7d5e7bd80ba0f3835',
    'ICWriteAll': '03c3fdbb3a01f0f7112febf0b854047bc539cee7e11ebb695d2e44c2da7b4b6d',
    'ICAtomicData': '36454f10f0913970f2adba7c8e2e7acc86d1f9dea39e7d4c5f9d198287fd59fe',
    'ICPlistAt': '6c2d509d6d75a9657c914a4138cf1b7b8e548e17f310a2b13f8db4a82579b68d',
    'ICAtomicPlist': 'c296185079b2eddce97922fb1d9534f00d9ceb7eaaaf76475a0a34048e93a4d5',
    'ICSettingsLocked': 'a9cf2d0104c8b34591c380c1aefe2e5a9b0f4bae38b19072acb92dcb4dc1423f',
    'ICAssetLocked': 'dd823dd1aaba14323ac4ab1c0a65e7c45ae7df29712177614478d2c304143fc4',
    'ICLibraryIDs': 'd064213b81bb20b6a66ad6fd2fdd0e19e916af20cda0339e04ea8f1977c939fc',
    'ICRemoveDirectory': '83741dc25974abfa582517371896c1509598de98ddc8cb79d8f903395d8a5663',
    'ICNotify': '158b2624d01851395112a168a33275cb8125e00bb87fe5546888da73ad9c565b',
    'ICThumbnailCache': '5725c32e111723994f5d7377228bc50b9d49c53075b3f9370d343402c5549561',
    'ICImageCost': '7e3f62d614daa6ea237876cd4deba6b2623fe095a393e89d2321221f80f4b6ab',
    'ICRootDirectoryPath': '03e8b12822ee527c6b407ee917e98783bcea2b16b476a1ea15d433af32543bd9',
    'ICRootDirectory': 'f318945f31660cb47146ee61c392cb7f9122df53a00c7fabf03bca6d1cd2cb94',
    'ICReadSettings': 'b959f31d1d276e681fbcd99cd005ee2f8aea940a0cb27eee0dcf9e115fe883df',
    'ICWriteSettings': 'a2f902bc745f86ae9fe078fe473bfec559e34c93e5bbf84192d36ce6737f9c36',
    'ICReadLibrary': '40248edad78742a8a7d285ef5deeab95cd23511bdccfbd1ab8c41aaaf0437645',
    'ICSelectedAsset': '740e91b032656b9f330d43d501e1b9b13cdfa6bb6f9fb84811c4511909039376',
    'ICSelectedExpandedAsset': '6c3017eafd3e459f0762aa3e408177b3ebd591e812628bb3c6e1f36348153da7',
    'ICAssetPath': 'cf7175ec9ea00fa7954e339e6586947e4febe0f8330211b1a9fd2bf4fe5f3970',
    'ICDecodeThumbnail': 'd06f46665e1fd987a64e8ca4d78df69c595c62c1955cf9f69f98626d46f9db70',
    'ICImageFilename': '7c407d0e5a169f3e7b05ac72100619b1414847c6306e3ed42d4fcb5583e29506',
    'ICDimensions': '1fc94ac83f50689a5a60b33ed07e0ba44ea1980e9ee09a45c63259ed1e455b3f',
    'ICFrameDurations': '332ea9a4a23852739ad9a912494b2735f80e21ce08e8e625de8f020be04c0f2f',
    'ICRenameExclusive': '6bf1b065539b05a97c611bfe007730e7842976d29fe856d81587c80bd1c8739e',
    'ICRenameAsset': '04d2ad0c7a2c66fcfd00704dee9e984f8de7e2166b6ba6cd85fab1d43dd7aa8f',
    'ICDeleteAsset': '4f924efc47ca8ef1ae52f436bffab7d81b0328ddd6729fc84986f4e2f40e0206',
    '@interface ICMediaTicket': '962a8c769927ddc0f9fbd724d1405ea33e9ed8ff2b73f7cfb6decb8189893349',
    '@implementation ICMediaTicket': '8173648e9c38bf14850c0fe497956e7dfdcda694beff1daac7c8908872f75678',
    '@interface ICGIFDecoder': '99aeb686365def0bd9528577b7cd3148e42db98293d18505dccc9b7a0629d01b',
    '@implementation ICGIFDecoder': '200e85d5a522a45578851da8b8beb51f9be73f891ec7ff8fd65d6715b85c6edf',
    '@interface ICDisplayProxy': 'd2749efd8a75462d5f27c4a9567b47c115d86811fc9ee3f6cfd996503f89f0ad',
    '@implementation ICDisplayProxy': '4b7762c172b42407f6be07dcc95f63aa561e8fe4bc4e73f83804ad1316dcd797',
    'ICMediaView.initWithFrame:': '03cf658edfea96dd9900bc00661fd2ffee68dce4a9500ba373b442faf44418e1',
    'ICMediaView.initWithCoder:': 'f75a73e07888088d0f82b289be41ce638018d8a6bb29d0154295f9da8dc65dbf',
    'ICMediaView.configureMediaView': '0488ae5a8e3caf7be88b40f93e30c2ffacd08fd056197f8421e154dba7f5846b',
    'ICMediaView.applicationBecameActive': 'a804f9acbe4660fa3ac5c33f0922892e9981dca2ab1f482887abe8cf26ea7943',
    'ICMediaView.applicationBecameInactive': 'ffede49f8d78c83bef8ad3a4f290e0c1d8cd1545f534894b37240ee4b3e0a7fd',
    'ICMediaView.setSpeed:': 'f3158cbc242f4bdf8303d42a3b13e1243521e9d91b2f90e155b543e1b85634fc',
    'ICMediaView.setRotatesImages:': '66e8beda2776d90b00e07235f5194fcdb6d1bca20255e0375e75aae361424e5c',
    'ICMediaView.setRotationDuration:': 'f41b6d09c64089c47a94ccb10e49b831c2653d88b86f702f2c2f3c0930e9e73c',
    'ICMediaView.setActive:': '273b65f869f9b4f5896e22d0e03d03f4556dca9399794d5eaa10800ce2af0d08',
    'ICMediaView.notifyContentReadyChanged': 'acf805c72ad99d6ba27c2624a4d139b6296256efd13dce046fed22457151a099',
    'ICMediaView.setHidden:': 'dd6b3aae1d2a256696f3f103077009036b0bd28fa6a8f3c174fda657c246e767',
    'ICMediaView.setAlpha:': 'ade2073ba4f7036fb2049361dc3c5c5c3c0bf1bda4bb4626a747e0c45b6ad6ff',
    'ICMediaView.didMoveToWindow': '762b4caa6b37466f0228d715d8cf1d9e745aa059a8767b59ac3af526a998f5e1',
    'ICMediaView.didMoveToSuperview': '0ed0106621d3c411005b0500d4b114e7fc12dc474c2d07c74b046e585a6f65c5',
    'ICMediaView.shouldPlay': '22edd11b9ba4dbffebd986da06cda9d9f8785756553e8cf649abbc68ce525181',
}
# Exact delta, not a free-form exemption for initializer/media regions.
BETA12_CHANGED_UNITS = {
    '@interface ICMediaView', 'ICCanonicalOwnCache', 'ICCopyInput',
    'ICExpandedOwnCacheInitializationStatus', 'ICFileKind', 'ICImageAssetManifest',
    'ICImageDescription', 'ICImageSignatureMatches', 'ICImportAsset',
    'ICMediaBytesAllowed', 'ICMediaEncodedType', 'ICMediaView.dealloc',
    'ICMediaView.layoutSubviews', 'ICMediaView.loadAsset:', 'ICMediaView.readyToPresent',
    'ICMediaView.setContentVisible:', 'ICMediaView.setFitMode:',
    'ICMediaView.setSynchronizedPlayback:', 'ICMediaView.tick:',
    'ICMediaView.updateImageRotation:', 'ICMediaView.updatePlayback',
    'ICAssetThumbnail', 'ICMetadataAt', 'ICOwnHomeApplicationShape', 'ICUseExpandedRemoteStore',
}


# Beta15 adds only this Shared definition. ICDeleteAsset keeps its frozen hash
# after assert_beta15_delete_delta reverses ONLY the three exact audited edits.
BETA15_ADDED_UNITS = {'ICDeleteAssetWithCleanup'}
BETA18_ADDED_THUMBNAIL_UNITS = {
    'ICThumbnailStatAllowed', 'ICThumbnailSameFile', 'ICThumbnailReadFD', 'ICThumbnailDecodeData'
}
EXPANDED_RIGHT_ADDED_UNITS = {
    'ICExpandedRightDisplaySettings', 'ICExpandedEffectiveDisplaySettings',
    'ICSelectedExpandedRightAsset',
}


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
    for prefix in ('', 'expanded', 'expandedRight'):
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


def model_display(settings, mapping=MAPPING):
    normalized = model_normalize(settings)
    return {canonical: normalized[stored] for canonical, stored in mapping.items()}


def model_right_display(settings):
    return model_display(settings, RIGHT_MAPPING)


def model_effective_display(settings):
    normalized = model_normalize(settings)
    return model_right_display(normalized) if normalized['expandedRightEnabled'] else model_display(normalized)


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

    def selected_asset(self, expanded=False, right=False):
        key = ('expandedRightSelectedID' if right else
               'expandedSelectedID' if expanded else 'selectedID')
        return self.asset(model_normalize(self.settings)[key])

    def write(self, update, fail_save=False):
        if not isinstance(update, dict):
            return False
        merged = model_normalize(self.settings)
        merged.update(copy.deepcopy(update))
        normalized = model_normalize(merged)
        for key in SELECTION_KEYS:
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
        matches = [key for key in SELECTION_KEYS if settings[key] == item]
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
        self.assertEqual(defaults_entries(), list(LEGACY_DEFAULTS.items()) +
                         list(EXPANDED_DEFAULTS.items()) + list(EXPANDED_RIGHT_DEFAULTS.items()))
        self.assertEqual([key for key, _ in normalize_entries()],
                         list(LEGACY_DEFAULTS) + list(EXPANDED_DEFAULTS) + list(EXPANDED_RIGHT_DEFAULTS))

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
        for mapping in (MAPPING, RIGHT_MAPPING):
            for canonical, stored in mapping.items():
                with self.subTest(key=stored):
                    self.assertEqual(entries[stored], entries[canonical].replace('@"' + canonical + '"',
                                                                                 '@"' + stored + '"'))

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

    def test_media_is_image_only_but_keeps_cancellation_and_generation_barriers(self):
        tail = SOURCE[SOURCE.index('/* A cancellation ticket'):]
        self.assertIn('@property(atomic) BOOL cancelled;', tail)
        self.assertNotRegex(uncomment(SOURCE),
                            r'AVFoundation|\bAV\w+|ICVideo\w*|ICMaxVideoDuration|'
                            r'\b(?:player|looper|videoLayer|observingVideoReady)\b|source\.mov')
        load = source_units(SOURCE)['ICMediaView.loadAsset:']
        steps = ['self.ticket.cancelled = YES;', '[self.decodeQueue cancelAllOperations]',
                 'self.ticket = [ICMediaTicket new]', 'NSUInteger generation = ++self.generation;',
                 'self.gif = nil;',
                 'ICImageAssetManifest(asset) ? ICUUID(asset[@"id"]) : nil',
                 'if (!uuid) {', '[self.decodeQueue addOperationWithBlock:']
        positions = [load.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertLess(load.index('if (!uuid)'), load.index('self.imageView.image = nil;'))
        invalid = definition(load, load.index('if (!uuid)'))
        self.assertIn('self.imageView.image = nil;', invalid)
        self.assertIn('Keep the last committed pixels visible while a non-nil replacement', SOURCE)
        for token in ('stored = ICAssetLocked(root, uuid)',
                      'ICDataAt(dir, stored[@"filename"], ICMaxFileBytes, YES, NULL)',
                      'ICMediaEncodedType(data.bytes, data.length)',
                      'ICImageDescription(source, ^BOOL{ return ticket.cancelled; }, NULL)',
                      '[description[@"kind"] isEqual:stored[@"kind"]]',
                      '[description[@"filename"] isEqual:stored[@"filename"]]',
                      'ICImageSignatureMatches(data, description[@"filename"])'):
            self.assertIn(token, load)
        guard = 'if (!view || ticket.cancelled || generation != view.generation) return;'
        for body, assignment in ((load, 'view.imageView.image = image;'),
                                 (source_units(SOURCE)['ICMediaView.tick:'], 'view.framePending = NO;')):
            self.assertLess(body.index('dispatch_async(dispatch_get_main_queue()'), body.index(guard))
            self.assertLess(body.index(guard), body.index(assignment))
            self.assertIn('if (ticket.cancelled) return;', body)
        dealloc = source_units(SOURCE)['ICMediaView.dealloc']
        for token in ('_ticket.cancelled = YES;', '[_decodeQueue cancelAllOperations]',
                      '[_displayLink invalidate]', 'removeAnimationForKey:ICImageRotationAnimationKey'):
            self.assertIn(token, dealloc)

    def test_header_public_signatures_add_exact_diagnostic_and_beta15_cleanup_apis(self):
        # Frozen pre-beta12 declarations, not comments/imports/full-file bytes.
        baseline = '''
FOUNDATION_EXPORT NSString * const ICSettingsNotification;
FOUNDATION_EXPORT NSString * const ICSettingsPath;
FOUNDATION_EXPORT BOOL ICUseExpandedRemoteStore(void);
FOUNDATION_EXPORT NSString * _Nullable ICExpandedOwnCachePath(void);
FOUNDATION_EXPORT int ICOpenExpandedOwnCache(void);
FOUNDATION_EXPORT NSString *ICRootDirectoryPath(void);
FOUNDATION_EXPORT NSString *ICRootDirectory(void);
FOUNDATION_EXPORT NSDictionary *ICReadSettings(void);
FOUNDATION_EXPORT NSDictionary *ICExpandedDisplaySettings(NSDictionary *settings);
FOUNDATION_EXPORT BOOL ICWriteSettings(NSDictionary *settings, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSArray<NSDictionary *> *ICReadLibrary(void);
FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedAsset(void);
FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedExpandedAsset(void);
FOUNDATION_EXPORT NSString * _Nullable ICAssetPath(NSDictionary *asset);
FOUNDATION_EXPORT UIImage * _Nullable ICAssetThumbnail(NSDictionary *asset);
FOUNDATION_EXPORT NSDictionary * _Nullable ICImportAsset(NSURL *fileURL,
    NSString * _Nullable displayName, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL ICRenameAsset(NSString *assetID, NSString *name,
    NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL ICDeleteAsset(NSString *assetID,
    NSError * _Nullable * _Nullable error);
'''
        def declarations(header):
            return [re.sub(r'\s+', ' ', match).strip() for match in re.findall(
                r'\bFOUNDATION_EXPORT\b[^;]+;', uncomment(header))]
        old, current = declarations(baseline), declarations(HEADER)
        diagnostic = 'FOUNDATION_EXPORT ICOwnCacheInitStatus ICExpandedOwnCacheInitializationStatus(void);'
        cleanup_apis = [
            'FOUNDATION_EXPORT BOOL ICDeleteAssetWithCleanup(NSString *assetID, '
            'BOOL (^ _Nullable cleanup)(NSError * _Nullable * _Nullable error), '
            'NSError * _Nullable * _Nullable error);',
            'FOUNDATION_EXPORT BOOL ICClearDecorationSelectionsMatchingAsset(NSString *assetID, '
            'NSError * _Nullable * _Nullable error) __attribute__((weak_import));',
        ]
        expected = old.copy()
        expected.insert(3, diagnostic)
        expected.extend(cleanup_apis)
        right_apis = [
            'FOUNDATION_EXPORT NSDictionary *ICExpandedRightDisplaySettings(NSDictionary *settings);',
            'FOUNDATION_EXPORT NSDictionary *ICExpandedEffectiveDisplaySettings(NSDictionary *settings);',
            'FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedExpandedRightAsset(void);',
        ]
        projection_index = expected.index('FOUNDATION_EXPORT NSDictionary *ICExpandedDisplaySettings(NSDictionary *settings);') + 1
        expected[projection_index:projection_index] = right_apis[:2]
        reader_index = expected.index('FOUNDATION_EXPORT NSDictionary * _Nullable ICSelectedExpandedAsset(void);') + 1
        expected.insert(reader_index, right_apis[2])
        self.assertEqual(current, expected)
        self.assertEqual(len(current), len(old) + 6)
        self.assertEqual(set(current) - set(old), {diagnostic, *cleanup_apis, *right_apis})
        self.assertEqual(set(old) - set(current), set())
        code = uncomment(HEADER)
        self.assertEqual(re.findall(r'(?m)^#import\s+(.+)$', code),
                         ['<UIKit/UIKit.h>', '"ICOwnCacheBootstrap.h"'])
        media = code[code.index('@interface ICMediaView'):code.index('@end') + len('@end')]
        expected_media = '''@interface ICMediaView : UIView
@property(nonatomic) double speed;
@property(nonatomic) BOOL synchronizedPlayback;
@property(nonatomic) BOOL rotatesImages;
@property(nonatomic) double rotationDuration;
@property(nonatomic, getter=isActive) BOOL active;
@property(nonatomic) NSInteger fitMode;
@property(nonatomic) BOOL contentVisible;
@property(nonatomic, readonly) BOOL readyToPresent;
@property(nonatomic, copy, nullable) void (^contentReadyChanged)(void);
- (void)loadAsset:(nullable NSDictionary *)asset;
@end'''
        self.assertEqual(re.sub(r'\s+', ' ', media), re.sub(r'\s+', ' ', expected_media))

    def test_display_projections_are_normalized_pure_and_profile_specific(self):
        generic = block(SOURCE, 'NSDictionary *ICExpandedDisplaySettings(')
        right = block(SOURCE, 'NSDictionary *ICExpandedRightDisplaySettings(')
        self.assertIn('ICNormalizeSettings([settings isKindOfClass:NSDictionary.class] ? settings : @{})', generic)
        self.assertEqual(re.findall(r'@"(\w+)"\s*:\s*normalized\[@"(\w+)"\]', generic), list(MAPPING.items()))
        self.assertEqual(right, generic.replace('ICExpandedDisplaySettings(', 'ICExpandedRightDisplaySettings(')
                         .replace('@"expanded', '@"expandedRight'))
        for body, mapping in ((generic, MAPPING), (right, RIGHT_MAPPING)):
            with self.subTest(profile='right' if mapping is RIGHT_MAPPING else 'expanded'):
                self.assertNotRegex(body, r'ICWithStore|ICReadSettings|ICWriteSettings|ICDefaults|ICAssetLocked')
                self.assertNotRegex(body, r'normalized\[@"(?!(?:expanded|expandedRight))')
                self.assertEqual(len(mapping), 11)
                self.assertNotIn('mode', mapping)
                self.assertEqual(re.findall(r'@"(\w+)"\s*:\s*normalized\[@"(\w+)"\]', body),
                                 list(mapping.items()))
        effective = block(SOURCE, 'NSDictionary *ICExpandedEffectiveDisplaySettings(')
        self.assertIn('ICNormalizeSettings([settings isKindOfClass:NSDictionary.class] ? settings : @{})', effective)
        self.assertIn('return [normalized[@"expandedRightEnabled"] boolValue] ?', effective)
        self.assertIn('ICExpandedRightDisplaySettings(normalized) : ICExpandedDisplaySettings(normalized);', effective)
        self.assertNotRegex(effective, r'ICAssetLocked|ICSelectedExpandedRightAsset|ICSelectedExpandedAsset|ICWithStore')

    def test_expanded_asset_readers_only_change_selection_key(self):
        compact = block(SOURCE, 'NSDictionary *ICSelectedAsset(')
        for name, key in (('ICSelectedExpandedAsset', 'expandedSelectedID'),
                          ('ICSelectedExpandedRightAsset', 'expandedRightSelectedID')):
            with self.subTest(reader=name):
                reader = block(SOURCE, 'NSDictionary *' + name + '(')
                self.assertEqual(reader, compact.replace('ICSelectedAsset(', name + '(')
                                 .replace('@"selectedID"', '@"' + key + '"'))
                self.assertEqual(reader.count('ICWithStore('), 1)
                self.assertEqual(reader.count('ICAssetLocked(root, ICSettingsLocked(root)[@"' + key + '"])'), 1)
                self.assertNotIn('ICWriteSettings', reader)

    def test_write_only_adds_independent_selection_validation_before_one_atomic_save(self):
        body = block(SOURCE, 'BOOL ICWriteSettings(')
        additions = (
            '''        NSString *expandedSelected = normalized[@"expandedSelectedID"];
        if (expandedSelected.length && !ICAssetLocked(root, expandedSelected)) normalized[@"expandedSelectedID"] = @"";
''',
            '''        NSString *expandedRightSelected = normalized[@"expandedRightSelectedID"];
        if (expandedRightSelected.length && !ICAssetLocked(root, expandedRightSelected)) normalized[@"expandedRightSelectedID"] = @"";
''',
        )
        for addition in additions:
            self.assertEqual(body.count(addition), 1)
        historical = body
        for addition in additions:
            historical = historical.replace(addition, '')
        self.assertEqual(sha(historical),
                         'd065edea8b229e5f9dd63ed123e8755ca62536fbf93d37f31464aa96ddb1c7a3')
        steps = ['ICWithStore(', '[ICSettingsLocked(root) mutableCopy]',
                 '[merged addEntriesFromDictionary:input]', 'ICNormalizeSettings(merged)',
                 'if (selected.length && !ICAssetLocked(root, selected))',
                 'if (expandedSelected.length && !ICAssetLocked(root, expandedSelected))',
                 'if (expandedRightSelected.length && !ICAssetLocked(root, expandedRightSelected))',
                 'ICAtomicPlist(root, @"settings.plist", normalized, inner)', 'if (ok) ICNotify()']
        positions = [body.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(body.count('ICAtomicPlist('), 1)

    def assert_right_delta(self, name, body):
        """Reverse exact audited additions only; frozen hashes never change."""
        edits = {
            'ICDefaults': [(
                '''        @"expandedRotateArtwork":@NO, @"expandedRotationDuration":@8.0,
        @"expandedRightEnabled":@NO, @"expandedRightSelectedID":@"", @"expandedRightSpeed":@1.0,
        @"expandedRightSize":@28.0, @"expandedRightOffsetX":@0.0, @"expandedRightOffsetY":@0.0,
        @"expandedRightOpacity":@1.0, @"expandedRightFitMode":@0,
        @"expandedRightShowWhenPaused":@NO, @"expandedRightRotateArtwork":@NO,
        @"expandedRightRotationDuration":@8.0 };''',
                '        @"expandedRotateArtwork":@NO, @"expandedRotationDuration":@8.0 };')],
            'ICNormalizeSettings': [(
                '''        @"expandedRotationDuration":@(ICNumber(s[@"expandedRotationDuration"], 8, 2, 30)),
        @"expandedRightEnabled":@(ICBoolean(s[@"expandedRightEnabled"], NO)),
        @"expandedRightSelectedID":ICUUID(s[@"expandedRightSelectedID"]) ?: @"",
        @"expandedRightSpeed":@(ICNumber(s[@"expandedRightSpeed"], 1, .25, 4)),
        @"expandedRightSize":@(ICNumber(s[@"expandedRightSize"], 28, 16, 64)),
        @"expandedRightOffsetX":@(ICNumber(s[@"expandedRightOffsetX"], 0, -120, 120)),
        @"expandedRightOffsetY":@(ICNumber(s[@"expandedRightOffsetY"], 0, -60, 160)),
        @"expandedRightOpacity":@(ICNumber(s[@"expandedRightOpacity"], 1, 0, 1)),
        @"expandedRightFitMode":@((NSInteger)ICNumber(s[@"expandedRightFitMode"], 0, 0, 1)),
        @"expandedRightShowWhenPaused":@(ICBoolean(s[@"expandedRightShowWhenPaused"], NO)),
        @"expandedRightRotateArtwork":@(ICBoolean(s[@"expandedRightRotateArtwork"], NO)),
        @"expandedRightRotationDuration":@(ICNumber(s[@"expandedRightRotationDuration"], 8, 2, 30)) };''',
                '        @"expandedRotationDuration":@(ICNumber(s[@"expandedRotationDuration"], 8, 2, 30)) };')],
            'ICWriteSettings': [(
                '''        NSString *expandedRightSelected = normalized[@"expandedRightSelectedID"];
        if (expandedRightSelected.length && !ICAssetLocked(root, expandedRightSelected)) normalized[@"expandedRightSelectedID"] = @"";
''', '')],
            'ICDeleteAssetWithCleanup': [
                ('        BOOL expandedRightSelected = [settings[@"expandedRightSelectedID"] isEqualToString:uuid];' + chr(10), ''),
                ('        if (selected || expandedSelected || expandedRightSelected) {',
                 '        if (selected || expandedSelected) {'),
                ('            if (expandedRightSelected) settings[@"expandedRightSelectedID"] = @"";' + chr(10), ''),
                ('            BOOL settingsRestored = !(selected || expandedSelected || expandedRightSelected) ||',
                 '            BOOL settingsRestored = !(selected || expandedSelected) ||'),
            ],
        }
        edits['ICDeleteAsset'] = edits['ICDeleteAssetWithCleanup'][:3]
        for current, historical in edits[name]:
            self.assertEqual(body.count(current), 1, name + ': exact audited addition required')
            body = body.replace(current, historical)
        return body

    def assert_beta15_delete_delta(self, units=None):
        """Undo only the audited beta15 edits; never refresh a historical hash."""
        units = source_units(SOURCE) if units is None else units
        self.assertEqual(units['ICDeleteAsset'],
                         'BOOL ICDeleteAsset(NSString *assetID, NSError **error) {\n'
                         '    return ICDeleteAssetWithCleanup(assetID, nil, error);\n}')
        body = units['ICDeleteAssetWithCleanup']
        signature = ('BOOL ICDeleteAssetWithCleanup(NSString *assetID, '
                     'BOOL (^cleanup)(NSError **error), NSError **error) {')
        snapshot = '        NSDictionary *originalSettings = [settings copy];\n'
        rollback = '''        if (cleanup && !cleanup(inner)) {
            // No library API may be called by cleanup: the store lock is held.
            BOOL settingsRestored = !(selected || expandedSelected || expandedRightSelected) ||
                ICAtomicPlist(root, @"settings.plist", originalSettings, NULL);
            BOOL assetRestored = renameat(library, trash.fileSystemRepresentation,
                library, uuid.fileSystemRepresentation) == 0;
            if (!settingsRestored || !assetRestored)
                ICFail(inner, 29, @"删除未完成且回滚失败，请重新读取素材库与所有选择后重试。");
            else if (inner && !*inner) ICFail(inner, 29, @"关联独立选择无法保存，已取消删除。");
            close(library); return NO;
        }
'''
        for edit in (signature, snapshot, rollback):
            self.assertEqual(body.count(edit), 1)
        return body.replace(signature, 'BOOL ICDeleteAsset(NSString *assetID, NSError **error) {') \
            .replace(snapshot, '').replace(rollback, '')

    def test_delete_only_adds_independent_clears_before_one_atomic_save(self):
        # Apply the original beta6/beta11 audit to the exactly restored beta14
        # operation, not the new wrapper or a broadly ignored changed region.
        body = self.assert_beta15_delete_delta()
        changed = ('        BOOL selected = [settings[@"selectedID"] isEqualToString:uuid];\n'
                   '        BOOL expandedSelected = [settings[@"expandedSelectedID"] isEqualToString:uuid];\n'
                   '        BOOL expandedRightSelected = [settings[@"expandedRightSelectedID"] isEqualToString:uuid];\n'
                   '        if (selected || expandedSelected || expandedRightSelected) {\n'
                   '            if (selected) settings[@"selectedID"] = @"";\n'
                   '            if (expandedSelected) settings[@"expandedSelectedID"] = @"";\n'
                   '            if (expandedRightSelected) settings[@"expandedRightSelectedID"] = @"";\n')
        original = ('        if ([settings[@"selectedID"] isEqualToString:uuid]) {\n'
                    '            settings[@"selectedID"] = @"";\n')
        self.assertEqual(body.count(changed), 1)
        historical = body.replace(changed, original)
        self.assertEqual(sha(historical),
                         'ebcdf582c8a19527222bccd523ae9b5438c16be05949de39a5174e554ea9037f')
        self.assertEqual(body.count('ICAtomicPlist('), 1)
        save = body.index('ICAtomicPlist(')
        for reference in ('if (selected) settings[@"selectedID"] = @"";',
                          'if (expandedSelected) settings[@"expandedSelectedID"] = @"";',
                          'if (expandedRightSelected) settings[@"expandedRightSelectedID"] = @"";'):
            self.assertLess(body.index(reference), save)
        self.assertIn('(void)renameat(library, trash.fileSystemRepresentation, library, uuid.fileSystemRepresentation);', body)
        self.assertLess(save, body.index('ICRemoveDirectory('))

    def test_beta15_delete_runs_cleanup_inside_store_lock_before_commit(self):
        body = source_units(SOURCE)['ICDeleteAssetWithCleanup']
        transaction = definition(body, body.index('BOOL ok = ICWithStore('))
        steps = ['ICUUID(assetID)', 'if (!uuid) return ICFail(', 'ICWithStore(',
                 'ICOpenLibrary(root, NO, inner)', 'ICMetadataAt(library, uuid)',
                 'ICRenameExclusive(library, uuid, trash, inner)',
                 '[ICSettingsLocked(root) mutableCopy]', '[settings copy]',
                 'if (selected || expandedSelected || expandedRightSelected)',
                 'ICAtomicPlist(root, @"settings.plist", settings, inner)',
                 'if (cleanup && !cleanup(inner))', 'ICRemoveDirectory(',
                 'close(library); return YES;', '}, error);',
                 'if (ok) { [ICThumbnailCache() removeObjectForKey:uuid]; ICNotify(); }', 'return ok;']
        positions = [body.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(body.count('ICWithStore('), 1)
        self.assertEqual(body.count('cleanup(inner)'), 1)
        self.assertNotRegex(uncomment(transaction),
                            r'dispatch_async|dispatch_after|LOCK_UN|pthread_mutex_unlock|'
                            r'ICNotify\(|ICReadSettings\(|ICWriteSettings\(|ICReadLibrary\(')
        # ICWithStore is still frozen as well; spell out why cleanup owns both
        # the in-process serial queue and the inter-process library flock.
        store = source_units(SOURCE)['ICWithStore']
        steps = ['DISPATCH_QUEUE_SERIAL', 'dispatch_sync(queue,',
                 'flock(lock, LOCK_EX)', 'success = body(root, &failure);', 'flock(lock, LOCK_UN)']
        positions = [store.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))

    def test_beta15_delete_failure_rolls_back_settings_and_asset_without_notification(self):
        body = source_units(SOURCE)['ICDeleteAssetWithCleanup']
        save_failure = definition(body, body.index('if (!ICAtomicPlist('))
        self.assertIn('(void)renameat(library, trash.fileSystemRepresentation, '
                      'library, uuid.fileSystemRepresentation);', save_failure)
        self.assertIn('close(library); return NO;', save_failure)
        rollback = definition(body, body.index('if (cleanup && !cleanup(inner))'))
        self.assertIn('BOOL settingsRestored = !(selected || expandedSelected || expandedRightSelected) ||\n'
                      '                ICAtomicPlist(root, @"settings.plist", originalSettings, NULL);', rollback)
        self.assertIn('BOOL assetRestored = renameat(library, trash.fileSystemRepresentation,\n'
                      '                library, uuid.fileSystemRepresentation) == 0;', rollback)
        self.assertIn('if (!settingsRestored || !assetRestored)', rollback)
        self.assertIn('else if (inner && !*inner) ICFail(inner, 29,', rollback)
        self.assertTrue(rollback.endswith('close(library); return NO;\n        }'))
        self.assertEqual(body.count('ICAtomicPlist('), 2)  # One commit + conditional rollback.
        self.assertNotRegex(uncomment(save_failure + rollback), r'ICRemoveDirectory\(|ICNotify\(|return YES;')
        self.assertNotIn('ICWriteSettings(', body)  # Would re-enter the held store lock.
        self.assertEqual(body.count('ICNotify()'), 1)

    def test_beta15_decoration_clear_reloads_under_the_same_writer_mutex(self):
        body = block(DECORATIONS_SOURCE, 'BOOL ICClearDecorationSelectionsMatchingAsset(')
        writer = block(DECORATIONS_SOURCE, 'BOOL ICWriteDecorations(')
        lock = 'pthread_mutex_lock(&ICDecorationsMutex);'
        read = 'NSDictionary *current = ICReadDecorationsLocked();'
        unlock = 'pthread_mutex_unlock(&ICDecorationsMutex);'
        self.assertEqual(DECORATIONS_SOURCE.count(
            'static pthread_mutex_t ICDecorationsMutex = PTHREAD_MUTEX_INITIALIZER;'), 1)
        self.assertEqual(body.count(lock), 1)
        self.assertEqual(body.count(read), 1)
        self.assertEqual(writer.count(lock), 1)
        self.assertNotIn(read, writer)
        self.assertIn('ICCopyDecorationValuesLocked(keys)', writer)
        self.assertIn('ICDecorationPlanModules(stored, mask, values, &writeMask, &moduleValues)', writer)
        self.assertEqual(writer.count('CFPreferencesSetMultiple('), 1)
        failure = definition(writer, writer.index('if (!current ||'))
        self.assertEqual(failure.count(unlock), 1)
        success = writer.replace(failure, '')
        self.assertEqual(success.count(unlock), 1)
        steps = [lock, 'ICCopyDecorationValuesLocked(keys)', 'CFPreferencesSetMultiple(',
                 'BOOL saved = ICDecorationSynchronize();', unlock]
        positions = [success.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        steps = ['if (error) *error = nil;', 'if (!ICDecorationsCanAccessSource())',
                 '[assetID isKindOfClass:NSString.class]', 'initWithUUIDString:assetID',
                 'NSString *canonical = parsed.UUIDString;', 'if (!canonical)', lock, read,
                 'if (!current)', 'for (NSString *key in', 'CFPreferencesSetMultiple(']
        positions = [body.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertNotRegex(uncomment(body),
                            r'ICReadDecorations\(|ICWriteDecorations\(|ICWithStore\(|'
                            r'ICDeleteAsset\w*\(|ICReadLibrary\(|ICReadSettings\(|'
                            r'ICWriteSettings\(|dispatch_async|dispatch_after|NSUserDefaults')
        locked_reader = block(DECORATIONS_SOURCE, 'static NSDictionary *ICReadDecorationsLocked(')
        self.assertIn('if (!ICDecorationSynchronize()) return nil;', locked_reader)
        self.assertIn('CFPreferencesCopyMultiple(NULL, ICDecorationApplicationID(),', locked_reader)
        self.assertIn('NSMutableDictionary *known = [NSMutableDictionary dictionary];', locked_reader)
        self.assertIn('for (NSString *key in ICDecorationDefaults()) if (raw[key]) known[key] = raw[key];', locked_reader)
        self.assertIn('NSDictionary *stored = ICNormalizeDecorations(known);', locked_reader)
        self.assertIn('ICCopyDecorationValuesLocked(ICDecorationDefaults().allKeys)', locked_reader)
        self.assertIn('if (!stored) return nil;', locked_reader)
        self.assertIn('NSMutableDictionary *active = [stored mutableCopy];', locked_reader)
        self.assertIn('if (![stored[@"enabled"] boolValue])', locked_reader)
        self.assertIn('active[@"recordingEnabled"] = active[@"albumModuleEnabled"] = active[@"albumExpandedEnabled"] = @NO;', locked_reader)
        self.assertIn('![stored[@"independentSwitches"] boolValue]', locked_reader)
        self.assertIn('active[@"albumModuleEnabled"] = @([stored[@"albumEnabled"] boolValue] || [stored[@"albumReplacementEnabled"] boolValue]);', locked_reader)
        self.assertNotIn('active[@"albumEnabled"] =', locked_reader)
        self.assertIn('return [active copy];', locked_reader)
        self.assertNotRegex(uncomment(locked_reader), r'CFPreferencesSet|ICWriteDecorations|PostNotification|notify_post')
        self.assertNotRegex(uncomment(locked_reader), r'(?:stored|active)\[@"\w*SelectedID"\]\s*=')

    def test_beta15_decoration_clear_mutates_only_current_matching_ids_not_switches(self):
        body = block(DECORATIONS_SOURCE, 'BOOL ICClearDecorationSelectionsMatchingAsset(')
        loop = definition(body, body.index('for (NSString *key in'))
        expected = '''for (NSString *key in @[@"recordingSelectedID", @"albumSelectedID", @"albumExpandedSelectedID"]) {
        NSString *selected = current[key];
        if (selected.length && [selected caseInsensitiveCompare:canonical] == NSOrderedSame) {
            changes[key] = @"";
            restore[key] = selected;
        }
    }'''
        self.assertEqual(re.sub(r'\s+', ' ', uncomment(loop)), re.sub(r'\s+', ' ', expected))
        code = uncomment(body)
        self.assertEqual(re.findall(r'\b(changes|restore)\[([^\]]+)\]\s*=\s*([^;]+);', code),
                         [('changes', 'key', '@""'), ('restore', 'key', 'selected')])
        self.assertEqual(re.findall(r'CFPreferencesSetMultiple\(\(__bridge CFDictionaryRef\)(\w+), NULL,\s*'
                                    r'ICDecorationApplicationID\(\), kCFPreferencesCurrentUser, '
                                    r'kCFPreferencesAnyHost\);', code), ['changes', 'restore'])
        self.assertEqual(code.count('CFPreferencesSetMultiple('), 2)
        self.assertNotRegex(code, r'CFPreferencesSet(?:Value|AppValue)|CFPreferencesAppSynchronize|'
                            r'kCFPreferencesAnyUser|kCFPreferencesCurrentApplication|'
                            r'@"(?:enabled|recordingEnabled|heartbeatEnabled|albumEnabled|'
                            r'albumReplacementEnabled|albumCircle|albumRotation)"|'
                            r'current\[[^\]]+\]\s*=|removeObject|removeAllObjects')
        no_matches = definition(body, body.index('if (!changes.count)'))
        self.assertEqual(no_matches, 'if (!changes.count) {\n'
                         '        pthread_mutex_unlock(&ICDecorationsMutex);\n        return YES;\n    }')
        self.assertLess(body.index(no_matches), body.index('CFPreferencesSetMultiple('))

    def test_beta15_decoration_clear_read_and_sync_failures_fail_closed(self):
        body = block(DECORATIONS_SOURCE, 'BOOL ICClearDecorationSelectionsMatchingAsset(')
        unreadable = definition(body, body.index('if (!current)'))
        self.assertIn('pthread_mutex_unlock(&ICDecorationsMutex);', unreadable)
        self.assertIn('return ICDecorationFailure(error, 3,', unreadable)
        self.assertNotRegex(uncomment(unreadable), r'CFPreferencesSet|return YES|CFNotification')
        restore = definition(body, body.index('if (!saved) {'))
        self.assertIn('CFPreferencesSetMultiple((__bridge CFDictionaryRef)restore, NULL,\n'
                      '            ICDecorationApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);', restore)
        self.assertIn('restored = ICDecorationSynchronize();', restore)
        self.assertEqual(body.count('ICDecorationSynchronize()'), 2)
        unlock = body.rindex('pthread_mutex_unlock(&ICDecorationsMutex);')
        steps = [body.index('BOOL saved = ICDecorationSynchronize();'),
                 body.index('BOOL restored = YES;'), body.index(restore), unlock,
                 body.index('if (!saved)\n        return ICDecorationFailure(error, 4, restored'),
                 body.index('CFNotificationCenterPostNotification(')]
        self.assertEqual(steps, sorted(steps))
        self.assertIn('(__bridge CFStringRef)ICDecorationsChangedNotification, NULL, NULL, true);', body)
        self.assertEqual(body.count('CFNotificationCenterPostNotification('), 1)
        self.assertTrue(body.endswith('return YES;\n}'))

    def test_beta15_controller_uses_conditional_cleanup_not_racy_read_modify_write(self):
        body = definition(MATERIAL_CONTROLLER, MATERIAL_CONTROLLER.index('- (void)changeAsset:'))
        code = uncomment(body)
        self.assertIn('if (!deleting) saved = ICRenameAsset(uuid, name, &error);', code)
        self.assertIn('else saved = ICDeleteAssetWithCleanup(uuid, ^BOOL(NSError **cleanupError) {', code)
        self.assertEqual(code.count('ICDeleteAssetWithCleanup('), 1)
        self.assertLess(code.index('dispatch_async(ICDMMaterialQueue(),'),
                        code.index('ICDeleteAssetWithCleanup('))
        callback = definition(code, code.index('else saved = ICDeleteAssetWithCleanup('))
        gate = definition(callback, callback.index('if (!ICClearDecorationSelectionsMatchingAsset)'))
        self.assertIn('if (cleanupError) *cleanupError = ICDMMaterialError(', gate)
        self.assertTrue(gate.endswith('return NO;\n            }'))
        self.assertIn('BOOL rightCleared = NO;', callback)
        self.assertIn('if (!ICRightClearSelectionMatchingAsset(uuid, &rightCleared, cleanupError)) return NO;', callback)
        self.assertLess(callback.index('ICRightClearSelectionMatchingAsset('),
                        callback.index('ICClearDecorationSelectionsMatchingAsset(uuid, cleanupError)'))
        self.assertIn('if (!ICClearDecorationSelectionsMatchingAsset)', callback)
        self.assertIn('if (!legacyCleared && rightCleared)', callback)
        self.assertIn('ICRightRestoreSelectionIfEmpty(uuid, NULL)', callback)
        self.assertTrue(callback.rstrip().endswith('return legacyCleared;\n        }'))
        self.assertIn('}, &error);', code)
        self.assertNotRegex(code, r'\b(?:ICReadDecorations|ICWriteDecorations|ICReadSettings|'
                            r'ICWriteSettings|ICDeleteAsset|ICWithStore|CFPreferences\w+)\s*\(|'
                            r'NSUserDefaults|(?:self|owner)\.selectedID|'
                            r'@"(?:recordingSelectedID|albumSelectedID|enabled|expandedEnabled|'
                            r'recordingEnabled|albumEnabled|albumReplacementEnabled)"')
        self.assertIn('if (!saved) owner.pendingError = error.localizedDescription', code)
        success = definition(code, code.index('if (deleting && saved)'))
        self.assertIn('[owner.thumbnails removeObjectForKey:uuid];', success)
        self.assertLess(code.index(success), code.index('[owner refreshMaterials];'))
        self.assertIn('[owner showPendingError];', code)

    def test_remote_store_uses_exact_process_bundle_and_main_thread_gate(self):
        body = block(SOURCE, 'BOOL ICUseExpandedRemoteStore(')
        guards = ('if (!NSThread.isMainThread) gate = ICOCThread;',
                  'else if (![NSProcessInfo.processInfo.processName isEqualToString:@"MediaRemoteUI"]) gate = ICOCProcess;',
                  'else if (![NSBundle.mainBundle.bundleIdentifier.lowercaseString '
                  'isEqualToString:@"com.apple.mediaremoteui"]) gate = ICOCBundle;')
        self.assertIn('BOOL ICUseExpandedRemoteStore(void)', body)
        self.assertIn('unsigned gate = ICOCNotAttempted;', body)
        for guard in guards:
            self.assertIn(guard, body)
            self.assertLess(body.index(guard), body.index('pthread_mutex_lock(&ICOwnCacheMutex)'))
        reject = body.index('if (gate != ICOCNotAttempted) goto finished;')
        self.assertLess(reject, body.index('if (ICOwnCacheFD >= 0)'))
        self.assertLess(reject, body.index('NSHomeDirectory()'))
        self.assertNotRegex(body, r'ICReadSettings|ICSettingsLocked|ICWriteSettings|ICWithStore|ICPlistAt|NSUserDefaults|ICDefaults')

    def test_remote_store_has_fixed_cache_destination_and_other_paths_unchanged(self):
        body = block(SOURCE, 'BOOL ICUseExpandedRemoteStore(')
        steps = ['NSHomeDirectory()', 'URLForDirectory:NSCachesDirectory',
                 'inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:&foundationError',
                 'ICCanonicalOwnCache(homePath, cachePath, canonical)',
                 'ICOpenRemoteRootPath(canonical, strlen(canonical))',
                 'fstat(fd, &st)', '!S_ISDIR(st.st_mode)', 'st.st_uid != geteuid()',
                 'NSString *ownPath = [[NSString alloc] initWithUTF8String:canonical];',
                 'NSString *rootPath = [ownPath stringByAppendingPathComponent:@"com.jsxl.islandcanvas.expanded"];',
                 'ICOwnCache = ownPath;', 'ICOwnCachePin = st;', 'ICOwnCacheFD = fd;',
                 'ICRoot = [rootPath copy];', 'ICRemoteStore = YES;', 'return valid;']
        positions = [body.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(SOURCE.count(REMOTE_ROOT_DECLARATION), 1)
        code = uncomment(SOURCE)
        self.assertEqual(re.findall(r'\bICRoot\s*=\s*([^;]+);', code),
                         ['@"/var/mobile/Library/IslandCanvas"', '[rootPath copy]'])
        self.assertEqual(re.findall(r'\bICRemoteStore\s*=\s*(YES|NO);', code), ['NO', 'YES'])
        self.assertEqual(code.count('ICOwnCacheFD = fd;'), 1)
        self.assertIn('NSString * const ICSettingsPath = @"/var/mobile/Library/IslandCanvas/settings.plist";', SOURCE)
        self.assertNotRegex(uncomment(body), r'\b(?:mkdir|mkdirat|open|openat|write|pwrite|getenv|realpath)\s*\(|'
                            r'create\s*:\s*YES|O_CREAT|ICNotify|ICSelectedAsset')
        self.assertEqual(uncomment(body).count('ICOpenRemoteRootPath('), 1)
        remote_store = block(SOURCE, 'static BOOL ICWithStore(').split('if (ICRemoteStore) {', 1)[1].split('} else {', 1)[0]
        self.assertLess(remote_store.index('root = ICOpenRemoteRoot(&failure);'),
                        remote_store.index('if (root < 0) return;'))
        self.assertNotRegex(uncomment(remote_store), r'\bmkdir|ICRoot\.fileSystemRepresentation|O_CREAT')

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

    def test_unmodified_units_retain_frozen_beta11_hashes_and_exact_delta(self):
        # The former beta6 whole-file restoration cannot represent an intended
        # video removal + initializer rewrite. Inventory every definition, keep
        # original hashes for every unchanged unit, enumerate changed units.
        units = source_units(SOURCE)
        self.assertEqual(set(units), set(UNCHANGED_HASHES) | BETA12_CHANGED_UNITS |
                         BETA15_ADDED_UNITS | BETA18_ADDED_THUMBNAIL_UNITS | EXPANDED_RIGHT_ADDED_UNITS)
        self.assertFalse((set(UNCHANGED_HASHES) | BETA12_CHANGED_UNITS | BETA15_ADDED_UNITS |
                          BETA18_ADDED_THUMBNAIL_UNITS) & EXPANDED_RIGHT_ADDED_UNITS)
        self.assertFalse((set(UNCHANGED_HASHES) | BETA12_CHANGED_UNITS | BETA15_ADDED_UNITS) & BETA18_ADDED_THUMBNAIL_UNITS)
        self.assertFalse(set(UNCHANGED_HASHES) & BETA12_CHANGED_UNITS)
        self.assertFalse((set(UNCHANGED_HASHES) | BETA12_CHANGED_UNITS) & BETA15_ADDED_UNITS)
        historical_delete = self.assert_beta15_delete_delta(units)
        for name, expected in UNCHANGED_HASHES.items():
            with self.subTest(unit=name):
                body = historical_delete if name == 'ICDeleteAsset' else units[name]
                if name in ('ICDefaults', 'ICNormalizeSettings', 'ICWriteSettings', 'ICDeleteAsset'):
                    body = self.assert_right_delta(name, body)
                if name == 'ICOpenRemoteRootPath':
                    # One audited Darwin flag cleanup, not a refreshed function
                    # hash: ANY still rejects symlinks in every path component.
                    current = '    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);'
                    baseline = '    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NOFOLLOW_ANY | O_CLOEXEC);'
                    self.assertEqual(body.count(current), 1)
                    self.assertNotIn(baseline, body)
                    self.assertIn('#if defined(O_NOFOLLOW_ANY)', body)
                    self.assertIn('errno = ENOTSUP; return -1;', body)
                    body = body.replace(current, baseline)
                self.assertEqual(sha(body), expected)
        self.assertEqual(SOURCE.count(REMOTE_ROOT_DECLARATION), 1)
        self.assertIn('static const NSUInteger ICMaxFileBytes = 30u * 1024u * 1024u;', SOURCE)
        self.assertNotRegex(SOURCE, r'AVPlayer|AVQueuePlayer|AVURLAsset|ICVideoAsset|ICMaxVideoDuration')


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

    def test_defaults_are_off_empty_and_exact_for_all_presentations(self):
        compact = {'enabled': False, 'mode': 0, 'selectedID': '', 'speed': 1, 'size': 28,
                   'offsetX': 0, 'offsetY': 0, 'opacity': 1, 'fitMode': 0,
                   'showWhenPaused': False, 'rotateArtwork': False, 'rotationDuration': 8}
        expanded = {stored: compact[canonical] for canonical, stored in MAPPING.items()}
        right = {stored: compact[canonical] for canonical, stored in RIGHT_MAPPING.items()}
        self.assertEqual(model_normalize({}), dict(compact, **expanded, **right))
        projection = {key: compact[key] for key in MAPPING}
        self.assertEqual(model_display({}), projection)
        self.assertEqual(model_right_display({}), projection)
        self.assertEqual(model_effective_display({}), projection)

    def test_legacy_full_dictionary_does_not_seed_expanded_settings(self):
        legacy = {'enabled': True, 'mode': 2, 'selectedID': A, 'speed': 3, 'size': 61,
                  'offsetX': -100, 'offsetY': 150, 'opacity': .2, 'fitMode': 1,
                  'showWhenPaused': True, 'rotateArtwork': True, 'rotationDuration': 27}
        normalized = model_normalize(legacy)
        self.assert_keys_equal(normalized, legacy, LEGACY_DEFAULTS)
        self.assertEqual(model_display(legacy), model_display({}))
        self.assertEqual(model_right_display(legacy), model_right_display({}))

    def test_selection_does_not_auto_enable_any_presentation(self):
        for update in ({'selectedID': A}, {'expandedSelectedID': B},
                       {'expandedRightSelectedID': A},
                       {'selectedID': A, 'expandedSelectedID': B, 'expandedRightSelectedID': A}):
            with self.subTest(update=update):
                store = StoreModel()
                self.assertTrue(store.write(update))
                for key in ('enabled', 'expandedEnabled', 'expandedRightEnabled'):
                    self.assertFalse(store.settings[key])

    def test_enable_does_not_auto_select_or_enable_another_presentation(self):
        switches = ('enabled', 'expandedEnabled', 'expandedRightEnabled')
        for switch in switches:
            with self.subTest(switch=switch):
                store = StoreModel()
                self.assertTrue(store.write({switch: True}))
                for other in switches:
                    self.assertEqual(store.settings[other], other == switch)
                self.assertEqual(tuple(store.settings[key] for key in SELECTION_KEYS), ('', '', ''))

    def test_each_single_key_increment_preserves_every_other_key(self):
        compact = {'enabled': True, 'mode': 2, 'selectedID': A, 'speed': 3, 'size': 61,
                   'offsetX': -100, 'offsetY': 150, 'opacity': .2, 'fitMode': 1,
                   'showWhenPaused': True, 'rotateArtwork': True, 'rotationDuration': 27}
        expanded = {stored: compact[canonical] for canonical, stored in MAPPING.items()}
        right = {stored: compact[canonical] for canonical, stored in RIGHT_MAPPING.items()}
        expanded['expandedSelectedID'] = B
        right['expandedRightSelectedID'] = A
        initial = dict(compact, **expanded, **right)
        targets = model_normalize({})
        targets['selectedID'], targets['expandedSelectedID'], targets['expandedRightSelectedID'] = B, A, B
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
        self.assertEqual(set(store.settings), set(LEGACY_DEFAULTS) | set(EXPANDED_DEFAULTS) |
                         set(EXPANDED_RIGHT_DEFAULTS))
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
