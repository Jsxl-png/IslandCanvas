#!/usr/bin/env python3
"""Static source contracts + exact portable C FD gate + abstract models.

Does NOT execute Objective-C, inspect a device/container, contact a network,
exercise sandbox/entitlement/LS APIs, or prove cross-process scheduling. The
bounded-regular production helper runs on Linux FDs at C -O0 and -O2. Run
both `python3 scripts/test-expanded-bridge.py` and `python3 -O ...`; unittest
assertions (not Python assert statements) remain active with optimization.
"""
from pathlib import Path
import copy
import ctypes
import hashlib
import math
import os
import re
import shutil
import subprocess
import tempfile
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'src/ICExpandedBridge.m').read_text()
HEADER = (ROOT / 'src/ICExpandedBridge.h').read_text()
SHARED = (ROOT / 'Shared/ICShared.m').read_text()
DEFAULTS = {
    'expandedEnabled': False, 'expandedSelectedID': '', 'expandedSpeed': 1,
    'expandedSize': 28, 'expandedOffsetX': 0, 'expandedOffsetY': 0,
    'expandedOpacity': 1, 'expandedFitMode': 0, 'expandedShowWhenPaused': False,
    'expandedRotateArtwork': False, 'expandedRotationDuration': 8,
}
RANGES = {
    'expandedSpeed': (.25, 4), 'expandedSize': (16, 64),
    'expandedOffsetX': (-120, 120), 'expandedOffsetY': (-60, 160),
    'expandedOpacity': (0, 1), 'expandedFitMode': (0, 1),
    'expandedRotationDuration': (2, 30),
}
A = 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA'
B = 'BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB'
MAX_MEDIA = 30 * 1024 * 1024
ROOT_STAGES = frozenset('''not-attempted path container-shape container-open container-identity
    library-open caches-open mirror-open mirror-create mirror-stat mirror-mode mirror-owner ready'''.split())
ROOT_ERRORS = frozenset('''none denied missing symlink not-directory invalid changed io resource
    unsupported other'''.split())
READ_STAGES = frozenset('''not-read thread process open-root endpoint-before shared-read endpoint-after
    root-reopen root-identity asset-identity final-lock final-snapshot ack-format success'''.split())
SCHEMA3_CATEGORIES = {
    'requestRootStage': ROOT_STAGES, 'readRootStage': ROOT_STAGES,
    'requestRootError': ROOT_ERRORS, 'readRootError': ROOT_ERRORS, 'readStage': READ_STAGES,
}


def body(signature):
    """Extract a balanced function body, ignoring braces in literals/comments."""
    start = SOURCE.index(signature) + len(signature)
    brace = SOURCE.index('{', start)
    depth = 0
    for match in re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|'
                             r'/\*[\s\S]*?\*/|//[^\n]*|[{}]', SOURCE[brace:]):
        if match[0] == '{':
            depth += 1
        elif match[0] == '}':
            depth -= 1
            if not depth:
                return SOURCE[brace + 1:brace + match.start()]
    raise ValueError('Unbalanced function: ' + signature)


def category_entries(source):
    """Read the production literal table; tests compare it with independent sets."""
    found = re.search(r'NSDictionary\s*\*categories\s*=\s*@\{([\s\S]*?)\};', source)
    if not found:
        raise ValueError('Missing schema3 category allowlist')
    return [(key, re.findall(r'@"([^\"]+)"', values))
            for key, values in re.findall(r'@"(\w+)"\s*:\s*@\[([^\]]*)\]', found[1])]


class RelayStatusModel:
    """Source-derived scalar/enum projection, NOT Objective-C or relay execution."""
    def __init__(self):
        relay = body('static void ICBRelayStatus(')
        arrays = re.findall(r'for \(NSString \*key in @\[([\s\S]*?)\]\)', relay)
        self.strings, self.numbers = [set(re.findall(r'@"([^\"]+)"', a)) for a in arrays]
        self.enums = {key: set(re.findall(r'@"([^\"]+)"', values)) for key, values in re.findall(
            r'\[key isEqualToString:@"([^\"]+)"\] && !\[@\[([\s\S]*?)\] containsObject:value\]', relay)}
        self.categories = {key: set(values) for key, values in category_entries(relay)}
        self.subtree_results = set('not-sampled pass view-control view-budget layer-nonfinite '
                                   'layer-nonpositive layer-outside layer-depth layer-budget'.split())
        self.subtree_limits = {'subtreeViews': 64, 'subtreeLayers': 96,
                               'subtreeDepth': 8, 'subtreeFlags': 2047}

    def filter(self, raw):
        if not isinstance(raw, dict):
            return {}
        safe = {}
        for key in self.strings:
            value = raw.get(key)
            if (not isinstance(value, str) or len(value) > 256 or
                    any(ord(c) < 32 or 0x7f <= ord(c) <= 0x9f for c in value)):
                continue
            if key in self.enums and value not in self.enums[key]:
                continue
            safe[key] = value
        subtree_result = raw.get('subtreeResult')
        if isinstance(subtree_result, str) and subtree_result in self.subtree_results:
            safe['subtreeResult'] = subtree_result
        for key, allowed in self.categories.items():
            value = raw.get(key)
            if isinstance(value, str) and value in allowed:
                safe[key] = value
        for key in self.numbers:
            value = raw.get(key)
            if not isinstance(value, (int, float)) or not math.isfinite(value):
                continue
            if key == 'subtreeSampleTimestamp':
                if not (0 < value <= (1 << 32) - 1): continue
            elif key in self.subtree_limits:
                if value < 0 or int(value) != value or value > self.subtree_limits[key]: continue
            safe[key] = value
        return safe


def canonical(value):
    try:
        return isinstance(value, str) and str(uuid.UUID(value)).upper() == value
    except (ValueError, TypeError, AttributeError):
        return False


def project(raw):
    raw = raw if isinstance(raw, dict) else {}
    result = dict(DEFAULTS)
    for key in ('expandedEnabled', 'expandedShowWhenPaused', 'expandedRotateArtwork'):
        value = raw.get(key, False)
        result[key] = bool(value) if isinstance(value, (int, float)) else False
    selected = raw.get('expandedSelectedID')
    result['expandedSelectedID'] = selected if canonical(selected) else ''
    for key, (low, high) in RANGES.items():
        value = raw.get(key, DEFAULTS[key])
        if not isinstance(value, (int, float)) or not math.isfinite(value):
            value = DEFAULTS[key]
        result[key] = min(high, max(low, value))
    result['expandedFitMode'] = int(result['expandedFitMode'])
    return result


def fresh(stamp, now=100):
    return isinstance(stamp, (int, float)) and math.isfinite(stamp) and 0 < stamp <= now and now - stamp <= 6


def regular(size, links=1, kind='regular'):
    return kind == 'regular' and links == 1 and 0 < size <= MAX_MEDIA


def identity(asset, content=None):
    if not asset:
        return {}
    result = {k: asset[k] for k in ('id', 'filename', 'size')}
    if content is not None:
        result['contentSHA256'] = hashlib.sha256(bytes(content)).hexdigest()
    return result


def request_ack(request, previous=None, now=100):
    """A new ack is <=60 s old; an already acked current request may persist."""
    if not isinstance(request, dict) or request.get('schema') != 1:
        return None
    token, stamp = request.get('requestID'), request.get('requestedAt')
    if not canonical(token) or not isinstance(stamp, (int, float)) or not math.isfinite(stamp):
        return None
    if not math.isfinite(now) or stamp <= 0 or stamp > now:
        return None
    retained = (previous is not None and previous.get('schema') == 1 and
                canonical(previous.get('revision')) and previous.get('requestID') == token)
    return token if now - stamp <= 60 or retained else None


class PublicationModel:
    """Abstract linearization at source flock, not a filesystem simulation."""
    def __init__(self):
        self.manifest = None
        self.request_file = None
        self.serial = 0
        self.notifications = 0
        self.mirrors = {}
        self.copy_count = 0

    def write_request(self, token, now=100, lock_ok=True):
        if not canonical(token) or not math.isfinite(now) or now <= 0 or not lock_ok:
            return False
        self.request_file = {'schema': 1, 'requestID': token, 'requestedAt': now}
        return True

    def publish(self, captured, current=None, asset=None, request=False, fail_at=None,
                now=100, source_available=True, content=None):
        current = captured if current is None else current
        if not source_available:
            return 'failed'
        if project(captured) != project(current):
            return 'stale'
        config = project(captured)
        asset = asset if config['expandedEnabled'] and config['expandedSelectedID'] else None
        content = bytes(content) if asset and content is not None else None
        versioned_identity = identity(asset, content)
        mirror_key = (asset['id'], asset['filename']) if asset and content is not None else None
        needs_copy = mirror_key is not None and self.mirrors.get(mirror_key) != content
        old = self.manifest
        same = old is not None and old['configuration'] == config and old['assetIdentity'] == versioned_identity
        revision = old['revision'] if same else f'{self.serial + 1:08X}-0000-4000-8000-000000000000'
        # Binding occurs only AFTER final source verification, under target lock.
        acknowledged = request_ack(self.request_file, old, now)
        self.manifest = None  # First mutation invalidates old snapshot.
        if fail_at in ('media', 'metadata', 'settings', 'manifest'):
            return 'failed'
        if needs_copy:
            self.mirrors[mirror_key] = content
            self.copy_count += 1
        if not same:
            self.serial += 1
        self.manifest = {'schema': 1, 'revision': revision, 'publishedAt': now,
                         'configuration': config, 'assetIdentity': versioned_identity}
        if acknowledged:
            self.manifest['requestID'] = acknowledged
        old_ack = old.get('requestID') if old else None
        self.notifications += int(not same or request or old_ack != acknowledged)
        return 'ok'


class RequestWriteModel:
    """Independent staged request/notification model, NOT filesystem execution."""
    def __init__(self):
        self.publisher = PublicationModel()
        self.status = None
        self.root_opens = self.lock_attempts = self.write_attempts = self.notify_attempts = 0

    def request(self, token=A, *, main_thread=False, process_ok=True, gate_ok=True,
                root_ok=True, root_status=('container-open', 'denied'), lock_ok=True,
                now=100, write_ok=True, notify_ok=True, status_out=True):
        root_stage, root_error = 'not-attempted', 'none'

        def finish(stage, written=False, notified=False):
            self.status = ({'requestStage': stage, 'requestPersisted': written,
                            'requestNotified': notified, 'requestRootStage': root_stage,
                            'requestRootError': root_error} if status_out else None)
            return written and notified

        if main_thread:
            return finish('thread')
        if not process_ok:
            return finish('process')
        if not canonical(token):
            return finish('invalid-id')
        if not gate_ok:
            root_stage, root_error = 'path', 'invalid'
            return finish('gate')
        self.root_opens += 1
        if not root_ok:
            root_stage, root_error = root_status
            return finish('open-root')
        root_stage, root_error = 'ready', 'none'
        self.lock_attempts += 1
        if not lock_ok:
            return finish('lock')
        if not math.isfinite(now) or now <= 0:
            return finish('clock')
        self.write_attempts += 1
        if not write_ok or not self.publisher.write_request(token, now):
            return finish('write')
        self.notify_attempts += 1
        return finish('success' if notify_ok else 'notify', True, notify_ok)


class LockedTransportModel:
    """Explicit target/source lock phases; blocked writers can succeed or time out.

    This is a scheduling model, NOT actual flock/IPC or Objective-C execution.
    The request file cannot move between final source verification and commit.
    """
    def __init__(self, source):
        self.publisher = PublicationModel()
        self.source = copy.deepcopy(source)
        self.captured = None
        self.target_locked = self.source_locked = False
        self.waiters = []
        self.bound = None

    def capture(self):
        self.captured = copy.deepcopy(self.source)

    def lock_target(self):
        self.target_locked = True

    def request(self, token, now=100):
        if self.target_locked:
            self.waiters.append((token, now))
            return 'waiting'
        return self.publisher.write_request(token, now)

    def timeout(self, token):
        self.waiters = [entry for entry in self.waiters if entry[0] != token]
        return False

    def verify(self, now=100):
        self.source_locked = True
        if project(self.captured) != project(self.source):
            self.bound = None
            return False
        self.bound = request_ack(self.publisher.request_file, self.publisher.manifest, now)
        return True

    def finish(self, asset=None, now=100, fail_at=None):
        if not self.target_locked or not self.source_locked:
            raise RuntimeError('commit requires target lock and final source verification')
        result = self.publisher.publish(self.captured, current=self.source, asset=asset,
                                        now=now, fail_at=fail_at)
        self.target_locked = self.source_locked = False
        for token, stamp in self.waiters:
            self.publisher.write_request(token, stamp)
        self.waiters.clear()
        return result


class ConsumerModel:
    """Generation + permanent settings latch, with startup-only nil bootstrap.

    request_confirmed records request persistence for transport scenarios, not
    read eligibility. Like the runtime, eligibility depends on the verified ack,
    not the request API BOOL (notify failure can be acked by a heartbeat).
    """
    def __init__(self):
        self.generation = 0
        self.required = None
        self.ack_required = False
        self.request_confirmed = False
        self.active = False

    def invalidate(self, token, settings=True):
        # Bootstrap/retry never clears the latch set by ANY settings callback.
        self.ack_required |= settings
        self.generation += 1
        self.required = token
        self.request_confirmed = self.active = False

    def begin_read(self):
        return self.generation, self.required

    def complete(self, capture, manifest, now=100, lock_ok=True):
        if capture != self.begin_read():
            return False  # A stale completion cannot mutate newer gate state.
        raw_ack = manifest.get('requestID') if manifest else None
        malformed_ack = bool(manifest and 'requestID' in manifest and not canonical(raw_ack))
        acknowledged = raw_ack if canonical(raw_ack) else None
        if (malformed_ack or not lock_ok or not manifest or not self.required or not fresh(manifest['publishedAt'], now) or
                (acknowledged != self.required if acknowledged is not None else self.ack_required)):
            self.active = False
            return False
        self.active = manifest['configuration']['expandedEnabled']
        return True


class CoalescerModel:
    def __init__(self):
        self.generation = self.requests = self.acknowledged = 0
        self.pending = False

    def request(self, invalidates=False, acknowledge=False):
        self.generation += int(invalidates)
        self.requests += int(acknowledge)
        self.pending = True

    def capture(self):
        self.pending = False
        return self.generation, self.requests

    def complete(self, capture, success, already_verified=False):
        generation, request = capture
        if not success or (generation != self.generation and not already_verified):
            self.pending = True
            return False
        ack = request != self.acknowledged
        self.acknowledged = request
        return ack


def coherent(before, after, all_settings, asset=None, last=None, now=100):
    last = after if last is None else last
    if not before or not after or not last or not all(fresh(m['publishedAt'], now) for m in (before, after, last)):
        return False
    if 'requestID' in last and not canonical(last['requestID']):
        return False
    for key in ('revision', 'configuration', 'assetIdentity', 'requestID'):
        if before.get(key) != after.get(key) or after.get(key) != last.get(key):
            return False
    config = project(all_settings)
    if config != after['configuration']:
        return False
    if after['assetIdentity']:
        return (config['expandedEnabled'] and canonical(config['expandedSelectedID']) and
                asset is not None and asset['id'] == config['expandedSelectedID'] and
                identity(asset) == after['assetIdentity'])
    return asset is None


class IdlePublisherModel:
    """No target I/O when disabled and no uncompleted event/request exists."""
    def __init__(self):
        self.generation = self.completed = self.requests = self.acknowledged = 0
        self.source_reads = self.target_visits = self.publications = 0
        self.publisher = PublicationModel()

    def event(self, request=False):
        self.generation += 1
        self.requests += int(request)

    def tick(self, source, asset=None, success=True):
        self.source_reads += 1
        generation, request = self.generation, self.requests
        force = generation != self.completed or request != self.acknowledged
        if not project(source)['expandedEnabled'] and not force:
            return 'skipped'
        self.target_visits += 1
        if not success:
            return 'failed'
        result = self.publisher.publish(source, asset=asset, request=request != self.acknowledged)
        if result == 'ok':
            self.publications += 1
            self.completed, self.acknowledged = generation, request
        return result


class LocatorCooldownModel:
    """One bounded probe + >=10 s failure cooldown; one request override."""
    def __init__(self):
        self.cached = self.retry_used = False
        self.next_probe = 0
        self.probes = self.validations = 0

    def locate(self, now, request=False, success=False, cached_valid=True, probe_duration=0):
        if self.cached:
            self.validations += 1
            if cached_valid:
                return True
        self.cached = False
        cooling = now < self.next_probe
        if cooling and (not request or self.retry_used):
            return False
        self.retry_used = cooling
        self.probes += 1
        self.cached = success
        if success:
            self.next_probe, self.retry_used = 0, False
        else:
            self.next_probe = now + probe_duration + 10
        return success


class SourceContracts(unittest.TestCase):
    def test_public_api_and_constants(self):
        for signature in ('void ICExpandedBridgeStart(void)', 'BOOL ICExpandedRequestMirror(NSString *requestID)',
                          'BOOL ICExpandedRequestMirrorWithStatus(NSString *requestID,',
                          'BOOL ICExpandedReadMirror(', 'BOOL ICExpandedReadMirrorWithStatus('):
            self.assertIn(signature, HEADER)
            self.assertIn(signature, SOURCE)
        self.assertIn('FOUNDATION_EXPORT NSString * const ICExpandedBridgeChangedNotification;', HEADER)
        self.assertIn('@"com.jsxl.islandcanvas.expanded.bridge.changed"', SOURCE)
        self.assertIn('@"com.jsxl.islandcanvas.expanded.bridge.request"', SOURCE)

    def test_exact_eleven_expanded_keys_no_compact_fallback(self):
        projection = body('static NSDictionary *ICBSettings(')
        keys = set(re.findall(r'@"(expanded\w+)"', projection))
        self.assertEqual(keys, set(DEFAULTS) | {k.replace('expanded', 'expandedRight', 1) for k in DEFAULTS})
        self.assertEqual(len(keys), 22)
        self.assertNotIn('expandedMode', SOURCE)
        self.assertIn('ICBEffectiveSettings(settings)', SOURCE)
        self.assertIn('ICBSelectedAssetForSettings(settings)', SOURCE)
        self.assertIn('ICSelectedExpandedAsset()', SOURCE)
        self.assertIn('ICSelectedExpandedRightAsset()', SOURCE)

    def test_descriptor_only_nofollow_paths_and_modes(self):
        self.assertNotIn('realpath(', SOURCE)
        self.assertNotIn('stringByResolvingSymlinksInPath', body('static NSString *ICBAbsolute('))
        for line in SOURCE.splitlines():
            if re.search(r'\bopen(?:at)?\(', line):
                # Two media opens wrap their flags to the next line.
                following = SOURCE[SOURCE.index(line):].splitlines()[:2]
                if re.search(r'openat\(root, "\.lock", flags\b', line):
                    self.assertIn('const int flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK;',
                                  body('static int ICBLock('))
                else:
                    self.assertIn('O_NOFOLLOW', '\n'.join(following))
        self.assertIn('O_DIRECTORY | O_NOFOLLOW', SOURCE)
        self.assertIn('fchmod(fd, 0700)', SOURCE)
        self.assertIn('fchmod(fd, 0600)', SOURCE)
        self.assertIn('AT_SYMLINK_NOFOLLOW', SOURCE)
        self.assertIn('st.st_nlink == 1', SOURCE)
        self.assertIn('O_EXCL | O_NOFOLLOW', SOURCE)

    def test_bounded_container_metadata_and_abi(self):
        lookup = body('static NSString *ICBFindContainer(')
        self.assertLess(lookup.index('ICBProxyContainer()'), lookup.index('ICBOpenAbsolute(ICBApplicationRoot)'))
        self.assertIn('visited < ICBMaxContainers', lookup)
        self.assertIn('ICBMaxContainers = 2048', SOURCE)
        self.assertIn('ICBMaxPlistBytes = 64u * 1024u', SOURCE)
        self.assertIn('caseInsensitiveCompare:@"com.apple.mediaremoteui"', SOURCE)
        self.assertIn('method_copyReturnType', SOURCE)
        self.assertIn('method_getNumberOfArguments', SOURCE)
        self.assertIn('method_copyArgumentType', SOURCE)
        proxy = body('static NSString *ICBProxyContainer(')
        self.assertLess(proxy.index('ICBObjectABI'), proxy.index('objc_msgSend'))
        self.assertIn('dataContainerURL', proxy)
        self.assertIn('isFileURL', proxy)
        self.assertNotRegex(SOURCE, r'enumeratorAtPath|subpathsAtPath|contentsOfDirectoryAtPath|dlopen|NSURLSession')

    def test_streaming_image_copy_bounded_and_no_whole_file_allocation(self):
        copying = body('static NSString *ICBCopyMedia(')
        for token in ('buffer[64u * 1024u]', 'remaining = initial.st_size', 'ICBStableMedia', 'fsync(fd)', 'ICBWriteAll'):
            self.assertIn(token, copying)
        self.assertNotRegex(copying, r'NSData|mmap|dataWithContents|readToEnd')
        self.assertIn('ICBMaxMediaBytes = 30u * 1024u * 1024u', SOURCE)
        self.assertIn('existingStat.st_size == sourceStat.st_size', SOURCE)
        self.assertIn('renameat(', SOURCE)

    def test_content_digest_flows_source_cache_manifest_and_reader(self):
        self.assertIn('#import <CommonCrypto/CommonDigest.h>', SOURCE)
        digest = body('static NSString *ICBMediaDigest(')
        self.assertIn('CC_SHA256_Update', digest)
        self.assertIn('ICBStableMedia(initial, after)', digest)
        identity_source = body('static NSDictionary *ICBIdentity(')
        self.assertIn('@"contentSHA256":digest', identity_source)
        publisher = body('static ICBResult ICBPublish(')
        for token in ('ICBMediaDigest(source, sourceStat)',
                      'ICBMediaDigest(existing, existingStat)',
                      '[existingDigest isEqualToString:sourceDigest]',
                      'ICBCopyMedia(source, destination, sourceStat, sourceDigest)',
                      'ICBStableMedia(sourceStat, checkStat)'):
            self.assertIn(token, publisher)
        reader = body('BOOL ICExpandedReadMirrorWithStatus(')
        self.assertIn('ICBMediaDigest(media, st)', reader)
        self.assertIn('ICBIdentity(stored, st, storedDigest)', reader)
        self.assertNotRegex(identity_source, r'st\.(?:st_dev|st_ino)')

    def test_image_gif_manifest_exactly_matches_shared_closed_set(self):
        expected = {'media.jpg': 'image', 'media.png': 'image', 'media.heic': 'image',
                    'media.heif': 'image', 'media.tif': 'image', 'media.bmp': 'image',
                    'media.webp': 'image', 'media.gif': 'gif'}
        kinds = dict(re.findall(r'@"(media\.[a-z]+)"\s*:\s*@"([a-z]+)"',
                                body('static NSDictionary *ICBKinds(')))
        self.assertEqual(kinds, expected)
        shared_kinds = SHARED.split('static NSString *ICFileKind(', 1)[1].split(
            'static BOOL ICImageAssetManifest(', 1)[0]
        self.assertEqual(dict(re.findall(r'@"(media\.[a-z]+)"\s*:\s*@"([a-z]+)"',
                                        shared_kinds)), expected)
        metadata = body('static NSDictionary *ICBMetadata(')
        for token in ('ICBKinds()[filename]', '![kind isEqual:raw[@"kind"]]',
                      '(raw[@"type"] && ![kind isEqual:raw[@"type"]])',
                      '[kind isEqualToString:@"gif"] ? 3600 : 0',
                      '(image ? duration != 0 : duration <= 0)'):
            self.assertIn(token, metadata)
        self.assertNotIn('@"video"', SOURCE)
        self.assertNotIn('@"media.mov"', SOURCE)
        self.assertNotIn('@"media.mp4"', SOURCE)

    def test_cap_is_enforced_on_source_reuse_and_mirror_final_snapshot(self):
        opening = body('static NSDictionary *ICBOpenAsset(')
        self.assertLess(opening.index('ICBMetadata('), opening.index('*media = openat('))
        self.assertIn('ICBBoundedRegular(*media, ICBMaxMediaBytes, st)', opening)
        publish = body('static ICBResult ICBPublish(')
        self.assertIn('ICBMetadata(ICBSelectedAssetForSettings(settings))', publish)
        self.assertEqual(publish.count('ICBOpenAsset('), 2)  # Initial and final source reads.
        self.assertIn('ICBBoundedRegular(existing, ICBMaxMediaBytes, &existingStat)', publish)
        reader = body('BOOL ICExpandedReadMirrorWithStatus(')
        self.assertIn('ICBOpenAsset(root, expandedID, &dir, &media, &st)', reader)
        self.assertIn('ICBSelectedAssetForSettings(projected)', reader)
        self.assertNotIn('ICSelectedAsset()', reader)

    def test_final_source_lock_prevents_stale_commit_manifest_last(self):
        publish = body('static ICBResult ICBPublish(')
        final_lock = publish.index('originalLock = ICBLock(original, NO)')
        invalidate = publish.index('unlinkat(target, "bridge.plist", 0)')
        self.assertLess(publish.index('ICBCopyMedia('), final_lock)
        self.assertLess(final_lock, publish.index('ICBGenerationIs(generation)'))
        self.assertLess(publish.index('ICBGenerationIs(generation)'), invalidate)
        self.assertLess(invalidate, publish.index('ICBAtomicPlist(target, "settings.plist"'))
        self.assertLess(publish.index('ICBAtomicPlist(target, "settings.plist"'), publish.index('ICBAtomicPlist(target, "bridge.plist"'))
        self.assertNotRegex(publish[final_lock:], r'ICReadSettings\(|ICSelectedExpandedAsset\(|ICAssetPath\(')
        manifest = publish.split('NSMutableDictionary *manifest =', 1)[1].split(';', 1)[0]
        self.assertNotRegex(manifest, r'@"name"|sourcePath|originalPath|song|title')

    def test_single_async_queue_bounded_coalescing_and_forced_ack(self):
        self.assertIn('DISPATCH_QUEUE_SERIAL', SOURCE)
        self.assertIn('dispatch_once(&once', SOURCE)
        self.assertIn('ICBIsProcess(@"SpringBoard", @"com.apple.springboard")', SOURCE)
        self.assertIn('timerWithTimeInterval:2.0', SOURCE)
        self.assertIn('ICBRequest(NO, NO)', SOURCE)
        self.assertIn('ICBRequest(YES, YES)', SOURCE)
        self.assertIn('attempt < 2', SOURCE)
        self.assertIn('if (acknowledge) ++ICBRequests', SOURCE)
        self.assertIn('request != ICBAcknowledged', SOURCE)
        self.assertIn('if (changed || acknowledgeNow)', SOURCE)
        self.assertIn('result == ICBPublished', SOURCE)
        self.assertNotIn('NSLog(', SOURCE)

    def test_reader_brackets_shared_without_nested_flock(self):
        reader = body('BOOL ICExpandedReadMirrorWithStatus(')
        self.assertLess(reader.index('ICBReadEndpoint(root)'), reader.index('ICReadSettings()'))
        self.assertGreater(reader.rindex('ICBReadEndpoint(root)'), reader.index('ICBSelectedAssetForSettings(projected)'))
        self.assertIn('ICBLock(root, NO)', body('static NSDictionary *ICBReadEndpoint('))
        self.assertIn('flock(fd, LOCK_EX | LOCK_NB)', body('static int ICBLock('))
        self.assertIn('before[@"revision"] isEqual:after[@"revision"]', reader)
        self.assertIn('chosen[@"id"] isEqualToString:expandedID', reader)
        self.assertIn('if (NSThread.isMainThread', reader)
        self.assertIn('*allSettings = nil', reader)
        self.assertIn('*publishedAt = 0', reader)
        self.assertIn('now >= stamp && now - stamp <= ICBLease', SOURCE)
        self.assertIn('ICBLease = 6.0', SOURCE)

    def test_strict_request_api_fixed_own_path_atomic_limits_and_notify(self):
        self.assertRegex(HEADER, r'NSTimeInterval \* _Nullable publishedAt,\s*'
                         r'NSString \* _Nullable \* _Nullable acknowledgedRequestID\);')
        wrapper = body('BOOL ICExpandedRequestMirror(')
        self.assertEqual(wrapper.strip(), 'return ICExpandedRequestMirrorWithStatus(requestID, NULL);')
        request = body('BOOL ICExpandedRequestMirrorWithStatus(')
        for token in ('NSThread.isMainThread', 'ICBIsProcess(@"MediaRemoteUI", @"com.apple.mediaremoteui")',
                      'requestID = ICBUUID(requestID)', 'ICBOpenOwnMirror(YES, NULL, &gatePassed, &rootStatus)',
                      'ICBLock(root, YES)', 'isfinite(now)', 'now > 0',
                      'ICBAtomicPlist(root, "bridge-request.plist"', '@"schema":@1',
                      '@"requestID":requestID', '@"requestedAt":@(now)', 'ICBMaxRequestBytes',
                      'notified = notify_post(ICBRequestName.UTF8String) == NOTIFY_STATUS_OK',
                      'return ICBRequestStatus(status, stage, written, notified, rootStatus)'):
            self.assertIn(token, request)
        self.assertLess(request.index('ICBLock(root, YES)'), request.index('ICBAtomicPlist('))
        self.assertLess(request.index('ICBAtomicPlist('), request.index('ICBUnlock(lock)'))
        self.assertLess(request.index('ICBUnlock(lock)'), request.index('notify_post('))
        own = body('static int ICBOpenOwnMirror(')
        for token in ('ICRootDirectoryPath()', 'ICExpandedOwnCachePath()',
                      'path isEqualToString:ICRootDirectoryPath()', 'ICOpenExpandedOwnCache()',
                      'error == ESTALE || error == EPERM',
                      'ICBMirrorName.fileSystemRepresentation, create, YES, detail'):
            self.assertIn(token, own)
        self.assertNotIn('ICBContainerMatches', own)
        self.assertIn('ICBContainerMatches(container)', body('static int ICBOpenDestination('))
        self.assertNotRegex(own + request, r'ICBFindContainer\(|ICBProxyContainer\(|ICBOpenDestination\(')
        self.assertIn('ICBMaxRequestBytes = 4u * 1024u', SOURCE)
        self.assertEqual(SOURCE.count('"bridge-request.plist"'), 2)
        self.assertNotIn('bridge-request', body('static void ICBRelayStatus('))

    def test_request_status_closed_stages_and_exact_sanitized_shape(self):
        helper = body('static BOOL ICBRequestStatus(')
        stages = re.search(r'stages\[\] = \{([\s\S]*?)\};', helper).group(1)
        expected = ('gate', 'thread', 'process', 'invalid-id', 'open-root',
                    'lock', 'clock', 'write', 'notify', 'success')
        actual = tuple(re.findall(r'@"([^"]+)"', stages))
        self.assertEqual(actual, expected)
        self.assertTrue(all(len(stage) <= 10 and re.fullmatch('[a-z-]+', stage) for stage in actual))
        self.assertIn('sizeof(stages) / sizeof(stages[0])', helper)
        self.assertIn('if (status) *status = @{', helper)
        self.assertEqual(set(re.findall(r'@"(request\w+)"\s*:', helper)),
                         {'requestStage', 'requestPersisted', 'requestNotified',
                          'requestRootStage', 'requestRootError'})
        self.assertIn('@"requestStage":stages[stage]', helper)
        self.assertIn('@"requestPersisted":@(written)', helper)
        self.assertIn('@"requestNotified":@(notified)', helper)
        self.assertIn('return written && notified;', helper)
        self.assertNotRegex(helper, r'errno|strerror|requestID|ICRootDirectory|NSLog|error:')
        self.assertRegex(HEADER, r'ICExpandedRequestMirrorWithStatus\(NSString \*requestID,\s*'
                         r'NSDictionary \* _Nullable \* _Nullable status\);')
        for phrase in ('EVERY return', 'No path, request UUID, errno', 'BOTH persistence and notification',
                       'ONLY during startup bootstrap', 'NEVER clear that', 'A present ack must always match'):
            self.assertIn(phrase, HEADER)

    def test_request_failure_guards_and_persist_notify_order(self):
        request = body('BOOL ICExpandedRequestMirrorWithStatus(')
        guards = [request.index(token) for token in (
            'NSThread.isMainThread', 'ICBIsProcess(', 'requestID = ICBUUID(requestID)',
            'ICBOpenOwnMirror(', 'ICBLock(root, YES)', 'NSDate.date.timeIntervalSince1970',
            'ICBAtomicPlist(', 'ICBUnlock(lock)', 'close(root)', 'notify_post(')]
        self.assertEqual(guards, sorted(guards))
        for token in ('ICBRequestThread, NO, NO', 'ICBRequestProcess, NO, NO',
                      'ICBRequestInvalidID, NO, NO', 'gatePassed ? ICBRequestOpenRoot : ICBRequestGate',
                      'ICBRequestStage stage = ICBRequestLock', 'if (lock >= 0)',
                      'stage = ICBRequestClock', 'stage = ICBRequestWrite',
                      'BOOL written = NO', 'BOOL notified = NO', 'if (written)',
                      'stage = notified ? ICBRequestSuccess : ICBRequestNotify'):
            self.assertIn(token, request)
        # All exits use the sanitized reporter, even before a root can be opened.
        returns = re.findall(r'\breturn\s+([^;]+);', request)
        self.assertEqual(len(returns), 5)
        self.assertTrue(all(value.startswith('ICBRequestStatus(status,') for value in returns))
        self.assertEqual(request.count('notify_post('), 1)
        self.assertLess(request.index('if (written)'), request.index('notify_post('))
        own = body('static int ICBOpenOwnMirror(')
        self.assertLess(own.index('*gatePassed = NO'), own.index('ICRootDirectoryPath()'))
        self.assertLess(own.index('if (!cachePath'), own.index('*gatePassed = YES'))
        self.assertLess(own.index('*gatePassed = YES'), own.index('ICOpenExpandedOwnCache()'))
        self.assertIn('ICBOpenOwnMirror(NO, &path, NULL, &rootStatus)', body('BOOL ICExpandedReadMirrorWithStatus('))

    def test_status_relay_carries_only_whitelisted_bridge_diagnostics(self):
        relay = body('static void ICBRelayStatus(')
        arrays = re.findall(r'for \(NSString \*key in @\[([\s\S]*?)\]\)', relay)
        self.assertEqual(len(arrays), 2)
        strings, numbers = [set(re.findall(r'@"([^"]+)"', array)) for array in arrays]
        self.assertEqual(strings, {'version', 'reason', 'targetClass', 'containerBounds',
                                   'bridgeReadState', 'requestStage'})
        self.assertEqual(numbers, {'diagnosticSchema', 'timestamp', 'enabled', 'assetSelected',
                                   'playbackAllowed', 'locked', 'hostCount', 'ready', 'hidden',
                                   'outputVisible', 'bridgeFresh', 'rootHook', 'waveHook',
                                   'bridgeAwaitingAck', 'bridgeAckRequired', 'requestPersisted', 'requestNotified',
                                   'subtreeSampleTimestamp', 'subtreeViews', 'subtreeLayers', 'subtreeDepth',
                                   'subtreeFlags'})
        self.assertIn('subtreeResult',relay)
        self.assertIn('ICWName(result)',relay)
        self.assertIn('ICWScalarValid(key.UTF8String,number)',relay)
        for token in ('[value length] > 256', 'NSCharacterSet.controlCharacterSet',
                      'isKindOfClass:NSNumber.class', 'isfinite(number)'):
            self.assertIn(token, relay)
        enums = re.findall(r'\[key isEqualToString:@"([^"]+)"\] && !\[@\[([\s\S]*?)\] containsObject:value\]', relay)
        allowed = {key: set(re.findall(r'@"([^"]+)"', values)) for key, values in enums}
        self.assertEqual(allowed['bridgeReadState'], {'not-read', 'read-invalid', 'ack-mismatch',
                                                      'ack-missing', 'acknowledged', 'bootstrap'})
        self.assertEqual(allowed['requestStage'], {'not-attempted', 'pending', 'no-status', 'gate', 'thread',
                                                  'process', 'invalid-id', 'open-root', 'lock', 'clock',
                                                  'write', 'notify', 'success'})
        # "path" is a legitimate root-stage CATEGORY, never a copied field.
        self.assertNotRegex(relay, r'@"(?:requestID|path|errno)"\s*:|'
                                   r'(?:raw|safe)\[@"(?:requestID|path|errno)"\]|'
                                   r'raw\.allKeys|addEntriesFromDictionary:raw')

    def test_subtree_diagnostic_projection_is_closed_and_bounded(self):
        good = {'subtreeResult': 'layer-outside', 'subtreeSampleTimestamp': 1797083882.5,
                'subtreeViews': 64, 'subtreeLayers': 96, 'subtreeDepth': 8, 'subtreeFlags': 2047}
        model = RelayStatusModel()
        self.assertEqual(model.filter(good), good)
        for result in ('arbitrary-class', '/private/path', 'outside', None, 1):
            self.assertNotIn('subtreeResult', model.filter({'subtreeResult': result}))
        invalid = {
            'subtreeSampleTimestamp': (0, -1, math.nan, math.inf, (1 << 32)),
            'subtreeViews': (-1, 65, 1.5, math.nan),
            'subtreeLayers': (-1, 97, 1.5, math.inf),
            'subtreeDepth': (-1, 9, 2.5, math.nan),
            'subtreeFlags': (-1, 2048, 1.5, math.inf),
        }
        for key, values in invalid.items():
            for value in values:
                with self.subTest(key=key, value=value):
                    self.assertNotIn(key, model.filter({key: value}))

    def test_schema3_relay_exact_closed_tables_and_type_guarded_copy(self):
        relay = body('static void ICBRelayStatus(')
        entries = category_entries(relay)
        self.assertCountEqual([key for key, _ in entries], SCHEMA3_CATEGORIES)
        for key, values in entries:
            with self.subTest(field=key):
                self.assertCountEqual(values, SCHEMA3_CATEGORIES[key])
        category_copy = re.search(r'\[categories enumerateKeysAndObjectsUsingBlock:'
                                  r'\^\(NSString \*key, NSArray \*allowed, BOOL \*stop\)\s*\{'
                                  r'([\s\S]*?)\}\];', relay)
        self.assertIsNotNone(category_copy, 'Each category must be checked before copying')
        self.assertEqual(re.sub(r'\s+', '', category_copy[1]),
                         '(void)stop;idvalue=raw[key];'
                         'if([valueisKindOfClass:NSString.class]&&[allowedcontainsObject:value])safe[key]=value;')
        # The legacy generic loops remain exact; one direct scalar copy is
        # permitted only after membership in the ICW result enum.
        self.assertEqual(len(re.findall(r'safe\[key\]\s*=\s*value;', relay)), 3)
        self.assertEqual(re.findall(r'safe\[@"([^"]+)"\]\s*=\s*subtreeResult;', relay), ['subtreeResult'])
        self.assertNotRegex(relay, r'addEntriesFromDictionary|\[raw (?:mutableCopy|copy)\]|'
                                   r'for\s*\([^)]*\bin\s+raw\b|stringWithFormat|strerror')
        self.assertLess(relay.index('[allowed containsObject:value]'), relay.index('ICBAtomicPlist(original'))

    def test_reader_compatibility_wrapper_and_exact_three_key_status(self):
        wrapper = body('BOOL ICExpandedReadMirror(')
        self.assertEqual(re.sub(r'\s+', '', wrapper),
                         'returnICExpandedReadMirrorWithStatus(allSettings,asset,revision,'
                         'publishedAt,acknowledgedRequestID,NULL);')
        report = body('static BOOL ICBReadStatus(')
        self.assertEqual(set(re.findall(r'@"(\w+)"\s*:', report)),
                         {'readStage', 'readRootStage', 'readRootError'})
        for token in ('ICBRootStageName(root)', 'ICBRootErrorName(root.error)', 'return valid;'):
            self.assertIn(token, report)
        reader = body('BOOL ICExpandedReadMirrorWithStatus(')
        for output in ('allSettings', 'asset', 'revision', 'publishedAt', 'acknowledgedRequestID'):
            self.assertLess(reader.index('*' + output + ' ='), reader.index('NSThread.isMainThread'))
        returns = re.findall(r'\breturn\s+([^;]+);', reader)
        self.assertEqual(len(returns), 4)
        self.assertTrue(all(value.startswith('ICBReadStatus(status,') for value in returns))
        self.assertNotRegex(report, r'@"(?:path|errno|requestID|filename|name)"|strerror|NSLog')
        self.assertRegex(HEADER, r'ICExpandedReadMirrorWithStatus\([\s\S]*?'
                         r'NSDictionary \* _Nullable \* _Nullable status\);')

    def test_read_stage_vocabulary_and_failure_order_remain_closed(self):
        reader = body('BOOL ICExpandedReadMirrorWithStatus(')
        expected = {'thread', 'process', 'open-root', 'endpoint-before', 'shared-read',
                    'endpoint-after', 'root-reopen', 'root-identity', 'asset-identity',
                    'final-lock', 'final-snapshot', 'ack-format', 'success'}
        actual = set(re.findall(r'(?:stage\s*=|ICBReadStatus\(status,)\s*@"([^"]+)"', reader))
        self.assertEqual(actual, expected)
        positions = [reader.index(token) for token in (
            '@"endpoint-before"', 'ICBReadEndpoint(root)', '@"shared-read"', 'ICReadSettings()',
            '@"endpoint-after"', '@"root-reopen"', 'ICBOpenAbsolute(path)', '@"root-identity"',
            'oldRoot.st_dev == newRoot.st_dev', '@"asset-identity"', '@"final-lock"',
            'int lock = ICBLock(root, NO)', '@"final-snapshot"', 'ICBPlistAt(root, "bridge.plist"',
            '@"ack-format"', 'if (rawAck && !ack)', '@"success"')]
        self.assertEqual(positions, sorted(positions))
        self.assertIn('oldRoot.st_ino == newRoot.st_ino', reader)
        self.assertIn('if (!sameRoot) break;', reader)
        self.assertIn('if (!matches) break;', reader)
        self.assertNotRegex(reader, r'\bmkdir(?:at)?\(|\bfchmod\(')

    def test_ack_binding_is_after_both_source_checks_under_target_lock(self):
        publish = body('static ICBResult ICBPublish(')
        target = publish.index('targetLock = ICBLock(target, YES)')
        original = publish.index('originalLock = ICBLock(original, NO)')
        read = publish.index('NSString *requestID = ICBReadRequest(target, previous)')
        self.assertLess(target, publish.index('ICBCopyMedia('))
        self.assertLess(target, original)
        self.assertLess(original, publish.index('NSDictionary *currentSettings = ICBPlistAt(original'))
        self.assertLess(publish.index('!currentSettings || !ICBGenerationIs(generation)'), read)
        self.assertLess(publish.index('ICBStableMedia(sourceStat, checkStat)'), read)
        self.assertLess(publish.index('if (!stable)'), read)
        self.assertLess(read, publish.index('unlinkat(target, "bridge.plist", 0)'))
        self.assertLess(read, publish.index('if (requestID) manifest[@"requestID"] = requestID'))
        self.assertLess(read, publish.index('ICBUnlock(targetLock)'))
        same = publish.split('BOOL same =', 1)[1].split(';', 1)[0]
        self.assertNotIn('requestID', same)
        self.assertIn('*changed = !same || !ICBSame(previous[@"requestID"], requestID)', publish)
        request = body('static NSString *ICBReadRequest(')
        for token in ('ICBPlistAt(mirror, "bridge-request.plist", ICBMaxRequestBytes)',
                      'ICBUUID(request[@"requestID"])', 'request[@"schema"] isEqual:@1',
                      'isKindOfClass:NSNumber.class', '!isfinite(stamp)', 'stamp <= 0',
                      '!isfinite(now)', 'now < stamp', 'now - stamp <= ICBRequestMaxAge || retained',
                      'requestID isEqual:ICBUUID(previous[@"requestID"])'):
            self.assertIn(token, request)
        self.assertIn('ICBRequestMaxAge = 60.0', SOURCE)

    def test_reader_checks_ack_in_all_three_snapshots_and_clears_output(self):
        reader = body('BOOL ICExpandedReadMirrorWithStatus(')
        clear = reader.index('if (acknowledgedRequestID) *acknowledgedRequestID = nil')
        self.assertLess(clear, reader.index('NSThread.isMainThread'))
        self.assertIn('!ICBSame(before[@"requestID"], after[@"requestID"])', reader)
        self.assertIn('ICBSame(last[@"requestID"], after[@"requestID"])', reader)
        self.assertIn('[lastSettings isEqual:projected]', reader)
        output = reader.index('*acknowledgedRequestID = ack;')
        self.assertLess(reader.index('after = last'), output)
        self.assertLess(reader.index('if (!ICBFreshManifest(after))'), output)
        self.assertLess(reader.index('id rawAck = after[@"requestID"]'), output)
        self.assertIn('NSString *ack = rawAck ? ICBUUID(rawAck) : nil;', reader)
        self.assertLess(reader.index('if (rawAck && !ack) break;'), reader.index('if (allSettings) *allSettings = all;'))
        self.assertNotIn('requestID', body('static BOOL ICBFreshManifest('))
        # Final lock is outside the selected-asset branch, also covering disabled snapshots.
        self.assertLess(reader.index('} else if (chosen)'), reader.index('int lock = ICBLock(root, NO)'))

    def test_locks_have_monotonic_deadline_and_do_not_consume_new_busy_request_serial(self):
        lock = body('static int ICBLock(')
        for token in ('flock(fd, LOCK_EX | LOCK_NB)', 'ICBMonotonic()',
                      'now - start >= ICBLockTimeout', 'nanosleep(&interval, NULL)'):
            self.assertIn(token, lock)
        self.assertIn('clock_gettime(CLOCK_MONOTONIC', SOURCE)
        self.assertIn('ICBLockTimeout = 0.25', SOURCE)
        coalescer = body('static void ICBRequest(')
        self.assertIn('request = ICBRequests', coalescer)
        self.assertIn('ICBAcknowledged = request', coalescer)
        self.assertNotIn('ICBAcknowledged = ICBRequests', coalescer)
        self.assertLess(coalescer.index('if (result == ICBPublished)'),
                        coalescer.index('ICBAcknowledged = request'))
        self.assertIn('if (changed || acknowledgeNow)', coalescer)

    def test_disabled_tick_skips_before_source_asset_and_destination_work(self):
        publish = body('static ICBResult ICBPublish(')
        skip = publish.index('if (!ICBAnyExpandedEnabled(settings) && !forcePublication) return ICBSkipped')
        self.assertLess(publish.index('ICReadSettings()'), skip)
        for work in ('ICBSelectedAssetForSettings(settings)', 'ICRootDirectory()', 'ICBOpenDestination(activeRetry)',
                     'ICBCopyMedia(', 'ICBAtomicPlist('):
            self.assertLess(skip, publish.index(work))
        coalescer = body('static void ICBRequest(')
        self.assertIn('forcePublication = generation != ICBCompletedGeneration || acknowledgeNow', coalescer)
        self.assertIn('activeRetry = acknowledgeNow && request != ICBRetriedRequest', coalescer)
        self.assertIn('if (activeRetry) ICBRetriedRequest = request', coalescer)
        self.assertLess(coalescer.index('if (result == ICBPublished)'),
                        coalescer.index('ICBCompletedGeneration = generation'))
        self.assertIn('ICBPublish(generation, forcePublication, activeRetry, &changed)', coalescer)

    def test_container_failure_cooldown_precedes_proxy_and_bounded_fallback(self):
        locate = body('static NSString *ICBFindContainer(')
        self.assertLess(locate.index('ICBValidateContainer(cached)'), locate.index('ICBMonotonic()'))
        guard = locate.index('if (cooling && (!activeRetry || retryUsed)) return nil')
        self.assertLess(guard, locate.index('ICBProxyContainer()'))
        self.assertLess(guard, locate.index('ICBOpenAbsolute(ICBApplicationRoot)'))
        self.assertIn('retryUsed = cooling', locate)
        self.assertIn('nextProbe = fmax(now, ICBMonotonic()) + ICBContainerCooldown', locate)
        self.assertIn('if (found) { nextProbe = 0; retryUsed = NO; }', locate)
        self.assertIn('ICBContainerCooldown = 10.0', SOURCE)

    def test_prune_and_status_relay_cannot_walk_arbitrary_files(self):
        prune = body('static void ICBPruneLibrary(')
        self.assertIn('ICBUUID(', prune)
        self.assertIn('ICBMaxContainers', prune)
        self.assertIn('ICBKinds().allKeys', body('static void ICBPruneFiles('))
        status = body('static void ICBRelayStatus(')
        self.assertIn('"expanded-runtime-status.plist"', status)
        self.assertIn('ICBMaxStatusBytes', status)
        self.assertIn('ICBMaxStatusBytes = 16u * 1024u', SOURCE)
        self.assertIn('ICBAtomicPlist(original, name, safe', status)
        self.assertNotIn('ICBRelayStatus(', status)


class ProductionMediaFDGate(unittest.TestCase):
    """Execute the verbatim bounded-regular helper, not Objective-C/IPC."""
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('native C compiler required')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-expanded-fd-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = Path(cls.temp.name)
        constant = re.search(r'static const size_t ICBMaxMediaBytes = [^;]+;', SOURCE).group()
        function = ('static BOOL ICBBoundedRegular(int fd, size_t limit, struct stat *out) {' +
                    body('static BOOL ICBBoundedRegular(') + '}')
        source = directory / 'production.c'
        source.write_text('#include <sys/stat.h>\n#include <unistd.h>\n#include <stdint.h>\n'
                          '#include <stddef.h>\ntypedef int BOOL;\n' + constant + '\n' + function +
                          '\nint allowed(int fd) { return ICBBoundedRegular(fd, ICBMaxMediaBytes, NULL); }\n')
        cls.libraries = []
        for optimization in ('-O0', '-O2'):
            library = directory / (optimization + '.so')
            subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror', optimization,
                            '-shared', '-fPIC', str(source), '-o', str(library)], check=True)
            lib = ctypes.CDLL(str(library))
            lib.allowed.argtypes = [ctypes.c_int]
            lib.allowed.restype = ctypes.c_int
            cls.libraries.append(lib)

    def test_exact_31457280_boundary_on_real_sparse_fds(self):
        self.assertEqual(MAX_MEDIA, 31457280)
        # TemporaryFile unlinks its inode (nlink=0), which production must reject.
        # Keep a real directory entry so the positive fixture has exactly one link.
        with tempfile.NamedTemporaryFile() as media:
            for size, expected in ((0, 0), (1, 1), (8*1024*1024+1, 1),
                                   (MAX_MEDIA-1, 1), (MAX_MEDIA, 1), (MAX_MEDIA+1, 0),
                                   (100*1024*1024, 0)):
                os.ftruncate(media.fileno(), size)
                for lib in self.libraries:
                    with self.subTest(size=size):
                        self.assertEqual(lib.allowed(media.fileno()), expected)

    def test_real_hardlinks_directory_fifo_and_nofollow_open_fail_closed(self):
        with tempfile.TemporaryDirectory(prefix='ic-expanded-types-') as name:
            root = Path(name)
            media, link, fifo = root/'media.png', root/'hardlink', root/'fifo'
            media.write_bytes(b'one byte is sufficient for the FD size gate')
            os.link(media, link)
            os.mkfifo(fifo)
            (root/'symlink').symlink_to(media)
            descriptors = [os.open(media, os.O_RDONLY), os.open(root, os.O_RDONLY),
                           os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)]
            try:
                for lib in self.libraries:
                    for fd in (-1, *descriptors):
                        self.assertEqual(lib.allowed(fd), 0)
                with self.assertRaises(OSError):
                    os.open(root/'symlink', os.O_RDONLY | os.O_NOFOLLOW)
                link.unlink()
                for lib in self.libraries:
                    self.assertEqual(lib.allowed(descriptors[0]), 1)
            finally:
                for fd in descriptors:
                    os.close(fd)


class AbstractBehavior(unittest.TestCase):
    def setUp(self):
        self.enabled = {'expandedEnabled': True, 'expandedSelectedID': A}
        self.asset = {'id': A, 'filename': 'media.png', 'size': 97, 'name': 'Private display name'}

    def test_default_disabled_never_inherits_compact(self):
        config = project({'enabled': True, 'mode': 2, 'selectedID': B, 'speed': 4})
        self.assertEqual(config, DEFAULTS)
        model = PublicationModel()
        self.assertEqual(model.publish({'enabled': True}, asset=self.asset), 'ok')
        self.assertEqual(model.manifest['assetIdentity'], {})
        self.assertEqual(set(model.manifest['configuration']), set(DEFAULTS))

    def test_projection_normalizes_ranges_ids_and_nonfinite_values(self):
        for key, (low, high) in RANGES.items():
            for value, expected in ((-999, low), (999, high), (math.nan, DEFAULTS[key]),
                                    (math.inf, DEFAULTS[key]), ('2', DEFAULTS[key])):
                with self.subTest(key=key, value=value):
                    self.assertEqual(project({key: value})[key], expected)
        for value in ('../' + A, A.lower(), '', None, 17, 'not-a-uuid'):
            self.assertEqual(project({'expandedSelectedID': value})['expandedSelectedID'], '')
        self.assertEqual(project({'expandedSelectedID': A})['expandedSelectedID'], A)
        self.assertNotIn('expandedUntrusted', project({'expandedUntrusted': 'secret'}))

    def test_source_media_boundaries_and_hardlinks(self):
        self.assertTrue(regular(1))
        self.assertTrue(regular(MAX_MEDIA))
        for size in (-1, 0, MAX_MEDIA + 1):
            self.assertFalse(regular(size))
        for kind in ('symlink', 'directory', 'fifo', 'socket'):
            self.assertFalse(regular(100, kind=kind))
        for links in (0, 2, 3):
            self.assertFalse(regular(100, links=links))

    def test_abstract_stream_buffer_never_exceeds_64k(self):
        for size in (1, 65535, 65536, 65537, MAX_MEDIA):
            remaining, total, maximum = size, 0, 0
            while remaining:
                amount = min(65536, remaining)
                maximum = max(maximum, amount)
                remaining -= amount
                total += amount
            self.assertEqual(total, size)
            self.assertLessEqual(maximum, 65536)

    def test_revision_stable_on_heartbeat_compact_edit_and_name_change(self):
        model = PublicationModel()
        model.publish(self.enabled, asset=self.asset)
        revision = model.manifest['revision']
        model.publish(dict(self.enabled, enabled=True, speed=3), asset=dict(self.asset, name='Renamed'))
        self.assertEqual(model.manifest['revision'], revision)
        self.assertEqual(model.notifications, 1)
        self.assertNotIn('name', model.manifest['assetIdentity'])
        self.assertNotIn('Private display name', repr(model.manifest))

    def test_same_size_content_replacement_copies_and_revises_but_heartbeat_reuses(self):
        first, replacement = b'waveform-A', b'waveform-B'
        self.assertEqual(len(first), len(replacement))
        asset = dict(self.asset, size=len(first))
        model = PublicationModel()
        model.publish(self.enabled, asset=asset, content=first)
        revision = model.manifest['revision']
        self.assertEqual(model.copy_count, 1)
        self.assertEqual(model.notifications, 1)
        model.publish(self.enabled, asset=asset, content=first)
        self.assertEqual(model.manifest['revision'], revision)
        self.assertEqual(model.copy_count, 1)
        self.assertEqual(model.notifications, 1)  # No runtime reload on identical-content heartbeat.
        model.publish(self.enabled, asset=asset, content=replacement)
        self.assertNotEqual(model.manifest['revision'], revision)
        self.assertEqual(model.copy_count, 2)
        self.assertEqual(model.notifications, 2)
        self.assertEqual(model.manifest['assetIdentity']['contentSHA256'],
                         hashlib.sha256(replacement).hexdigest())

    def test_expanded_uuid_change_replaces_material_without_compact_fallback(self):
        content = b'waveform-A'
        initial = dict(self.asset, size=len(content))
        model = PublicationModel()
        model.publish(self.enabled, asset=initial, content=content)
        revision = model.manifest['revision']
        other = dict(initial, id=B)
        settings = dict(self.enabled, expandedSelectedID=B)
        model.publish(settings, asset=other, content=content)
        self.assertNotEqual(model.manifest['revision'], revision)
        self.assertEqual(model.manifest['assetIdentity']['id'], B)
        self.assertEqual(model.copy_count, 2)

    def test_compact_selection_change_does_not_touch_expanded_material_cache(self):
        content = b'waveform-A'
        asset = dict(self.asset, size=len(content))
        model = PublicationModel()
        model.publish(self.enabled, asset=asset, content=content)
        previous = copy.deepcopy(model.manifest)
        model.publish(dict(self.enabled, selectedID=B), asset=asset, content=content)
        self.assertEqual(model.manifest, previous)
        self.assertEqual(model.copy_count, 1)
        self.assertEqual(model.notifications, 1)

        model = PublicationModel()
        model.publish(self.enabled, asset=self.asset)
        previous = copy.deepcopy(model.manifest)
        self.assertTrue(model.write_request(B))
        model.publish(self.enabled, asset=self.asset)
        self.assertEqual(previous['revision'], model.manifest['revision'])
        self.assertEqual(previous['configuration'], model.manifest['configuration'])
        self.assertNotIn('requestID', previous)
        self.assertEqual(model.manifest['requestID'], B)
        self.assertEqual(model.notifications, 2)

    def test_changed_config_asset_id_filename_size_replace_revision(self):
        for config, asset in (
            (dict(self.enabled, expandedOpacity=.5), self.asset),
            (dict(self.enabled, expandedSelectedID=B), dict(self.asset, id=B)),
            (self.enabled, dict(self.asset, filename='media.gif')),
            (self.enabled, dict(self.asset, size=98)),
            (dict(self.enabled, expandedEnabled=False), self.asset),
        ):
            with self.subTest(config=config, asset=asset):
                model = PublicationModel()
                model.publish(self.enabled, asset=self.asset)
                revision = model.manifest['revision']
                model.publish(config, asset=asset)
                self.assertNotEqual(model.manifest['revision'], revision)

    def test_source_changed_during_copy_cannot_commit_old_snapshot(self):
        model = PublicationModel()
        model.publish(self.enabled, asset=self.asset)
        previous = copy.deepcopy(model.manifest)
        newer = dict(self.enabled, expandedEnabled=False)
        self.assertEqual(model.publish(self.enabled, current=newer, asset=self.asset), 'stale')
        self.assertEqual(model.manifest, previous)
        self.assertEqual(model.publish(newer), 'ok')
        self.assertEqual(model.manifest['assetIdentity'], {})

    def test_failed_commit_has_no_valid_old_manifest(self):
        for stage in ('media', 'metadata', 'settings', 'manifest'):
            model = PublicationModel()
            model.publish(self.enabled, asset=self.asset)
            self.assertEqual(model.publish(self.enabled, asset=self.asset, fail_at=stage), 'failed')
            self.assertIsNone(model.manifest)

    def test_lease_rejects_clock_future_expired_nan_and_infinity(self):
        for stamp in (94, 94.0001, 99, 100):
            self.assertTrue(fresh(stamp))
        for stamp in (-1, 0, 93.9999, 100.0001, math.nan, math.inf, -math.inf, '99', None):
            self.assertFalse(fresh(stamp))

    def test_endpoint_revision_change_rejects_half_snapshot(self):
        model = PublicationModel()
        model.publish(self.enabled, asset=self.asset)
        before = copy.deepcopy(model.manifest)
        self.assertTrue(coherent(before, before, self.enabled, self.asset))
        model.publish(dict(self.enabled, expandedSize=50), asset=self.asset)
        self.assertFalse(coherent(before, model.manifest, self.enabled, self.asset))
        self.assertFalse(coherent(before, None, self.enabled, self.asset))

    def test_endpoint_same_revision_wrong_settings_or_identity_rejected(self):
        model = PublicationModel()
        model.publish(self.enabled, asset=self.asset)
        before = model.manifest
        after = copy.deepcopy(before)
        after['configuration']['expandedSpeed'] = 4
        self.assertFalse(coherent(before, after, self.enabled, self.asset))
        after = copy.deepcopy(before)
        after['assetIdentity']['size'] += 1
        self.assertFalse(coherent(before, after, self.enabled, self.asset))
        self.assertTrue(coherent(before, before, dict(self.enabled, enabled=True), self.asset))
        self.assertTrue(coherent(before, before, dict(self.enabled, selectedID=B), self.asset))
        self.assertFalse(coherent(before, before, self.enabled, dict(self.asset, id=B)))
        self.assertFalse(coherent(before, before, self.enabled, None))

    def test_disabled_or_missing_selection_never_falls_back_to_compact(self):
        for settings in ({}, {'expandedEnabled': False, 'expandedSelectedID': A},
                         {'expandedEnabled': True, 'expandedSelectedID': ''}):
            model = PublicationModel()
            model.publish(settings)
            before = model.manifest
            self.assertTrue(coherent(before, before, settings))
            self.assertFalse(coherent(before, before, settings, dict(self.asset, id=B)))

    def test_heartbeat_does_not_invalidate_inflight_copy(self):
        model = CoalescerModel()
        capture = model.capture()
        for _ in range(1000):
            model.request()
        self.assertEqual(model.generation, capture[0])
        self.assertTrue(model.pending)
        self.assertFalse(model.complete(capture, True))

    def test_busy_multiple_requests_are_coalesced_not_lost(self):
        model = CoalescerModel()
        capture = model.capture()
        for _ in range(1000):
            model.request(invalidates=True, acknowledge=True)
        self.assertFalse(model.complete(capture, True))
        self.assertTrue(model.pending)
        follow_up = model.capture()
        self.assertTrue(model.complete(follow_up, True))
        self.assertEqual(model.requests, model.acknowledged)
        self.assertFalse(model.complete(model.capture(), True))

    def test_request_arriving_after_capture_survives_failed_export(self):
        model = CoalescerModel()
        model.request(invalidates=True, acknowledge=True)
        first = model.capture()
        model.request(invalidates=True, acknowledge=True)
        self.assertFalse(model.complete(first, False))
        self.assertEqual(model.acknowledged, 0)
        self.assertTrue(model.complete(model.capture(), True))
        self.assertEqual(model.acknowledged, 2)

    def test_container_probe_budget_counts_entries_not_only_valid_uuids(self):
        entries = ['not-a-uuid'] * 2048 + [A]
        probed = [value for value in entries[:2048] if canonical(value)]
        self.assertEqual(probed, [])
        entries[2047] = A
        self.assertEqual([value for value in entries[:2048] if canonical(value)], [A])
        self.assertEqual('com.apple.MediaRemoteUI'.casefold(), 'com.apple.mediaremoteui'.casefold())


class Schema3RelayBehavior(unittest.TestCase):
    """Independent expected sets against the source-derived relay model."""

    def setUp(self):
        self.model = RelayStatusModel()

    def test_every_schema3_category_is_preserved_exactly(self):
        self.assertEqual(self.model.categories, SCHEMA3_CATEGORIES)
        self.assertEqual(sum(map(len, self.model.categories.values())), 62)
        for key, values in SCHEMA3_CATEGORIES.items():
            for value in values:
                with self.subTest(field=key, value=value):
                    self.assertEqual(self.model.filter({key: value}), {key: value})

    def test_schema3_categories_drop_paths_uuid_errno_text_and_nonstrings(self):
        invalid = ['/private/var/mobile/secret', '/var/mobile/Containers/Data/Application/' + A,
                   '../Library/Caches', 'Library/Caches', A, A.lower(), uuid.UUID(A),
                   '13', 'errno=13', 'EACCES', 'Permission denied', 'Operation not permitted',
                   'container-permission', '', 'ready\n', '\x00ready', 'READY', None,
                   True, False, 0, 13, -1, math.nan, math.inf, b'ready', [], ['ready'], {},
                   {'stage': 'ready'}]
        for key in SCHEMA3_CATEGORIES:
            for value in invalid:
                with self.subTest(field=key, value=value):
                    self.assertEqual(self.model.filter({key: value}), {})
        for raw in (None, [], 'ready', 3):
            self.assertEqual(self.model.filter(raw), {})

    def test_only_field_specific_membership_is_accepted(self):
        vocabulary = ROOT_STAGES | ROOT_ERRORS | READ_STAGES
        for key, allowed in SCHEMA3_CATEGORIES.items():
            for value in vocabulary - allowed:
                with self.subTest(field=key, value=value):
                    self.assertEqual(self.model.filter({key: value}), {})
            for value in allowed:
                for changed in (value.upper(), ' ' + value, value + ' ', value + '/secret'):
                    self.assertEqual(self.model.filter({key: changed}), {})
        # Reject paths, but do not accidentally drop the literal category path.
        self.assertEqual(self.model.filter({'requestRootStage': 'path'}), {'requestRootStage': 'path'})

    def test_one_bad_category_does_not_erase_valid_status_or_copy_unknowns(self):
        good = {'diagnosticSchema': 3, 'version': '0.1.0-beta.10', 'requestRootStage': 'ready',
                'requestRootError': 'none', 'readStage': 'success', 'readRootStage': 'ready',
                'readRootError': 'none', 'bridgeReadState': 'ack-missing', 'requestStage': 'success',
                'requestPersisted': True, 'requestNotified': True, 'bridgeAwaitingAck': True,
                'bridgeAckRequired': True, 'bridgeFresh': False}
        private = {'path': '/private/secret', 'requestID': A, 'revision': B, 'errno': 13,
                   'errorText': 'Permission denied', 'asset': {'filename': 'private.png'},
                   'rootStatus': {'requestRootStage': 'ready'}}
        before = copy.deepcopy(good)
        self.assertEqual(self.model.filter(dict(good, **private)), good)
        self.assertEqual(good, before)
        for key in SCHEMA3_CATEGORIES:
            damaged = dict(good, **private); damaged[key] = '/private/secret'
            self.assertEqual(self.model.filter(damaged), {k: v for k, v in good.items() if k != key})

    def test_legacy_enum_and_finite_number_checks_remain_strict(self):
        for key in ('bridgeReadState', 'requestStage'):
            for value in ('unknown-stage', A, '/private/secret', None, 13, ['success']):
                self.assertNotIn(key, self.model.filter({key: value}))
        for key in self.model.numbers:
            for value in (math.nan, math.inf, -math.inf, '3', [], {}, None):
                self.assertNotIn(key, self.model.filter({key: value}))
        self.assertEqual(self.model.filter({'diagnosticSchema': 2, 'requestPersisted': False}),
                         {'diagnosticSchema': 2, 'requestPersisted': False})


class RequestWriteDiagnosticsBehavior(unittest.TestCase):
    def test_all_failures_have_distinct_sanitized_stages_and_no_notification(self):
        cases = (
            ('thread', {'main_thread': True}, (0, 0, 0, 0)),
            ('process', {'process_ok': False}, (0, 0, 0, 0)),
            ('invalid-id', {'token': '../private/' + A}, (0, 0, 0, 0)),
            ('gate', {'gate_ok': False}, (0, 0, 0, 0)),
            ('open-root', {'root_ok': False}, (1, 0, 0, 0)),
            ('lock', {'lock_ok': False}, (1, 1, 0, 0)),
            ('clock', {'now': math.nan}, (1, 1, 0, 0)),
            ('write', {'write_ok': False}, (1, 1, 1, 0)),
        )
        for stage, kwargs, counts in cases:
            with self.subTest(stage=stage):
                model = RequestWriteModel()
                model.status = {'path': '/private/old-secret', 'requestID': B, 'errno': 13}
                model.publisher.write_request(B)
                previous = copy.deepcopy(model.publisher.request_file)
                self.assertFalse(model.request(**kwargs))
                expected_root = (('not-attempted', 'none') if stage in ('thread', 'process', 'invalid-id')
                                 else ('path', 'invalid') if stage == 'gate'
                                 else ('container-open', 'denied') if stage == 'open-root'
                                 else ('ready', 'none'))
                self.assertEqual(model.status, {'requestStage': stage, 'requestPersisted': False,
                                               'requestNotified': False,
                                               'requestRootStage': expected_root[0],
                                               'requestRootError': expected_root[1]})
                self.assertEqual((model.root_opens, model.lock_attempts, model.write_attempts,
                                  model.notify_attempts), counts)
                self.assertEqual(model.publisher.request_file, previous)
                self.assertNotIn(A, repr(model.status))
                self.assertNotIn(B, repr(model.status))
                self.assertNotIn('/private', repr(model.status))

    def test_notify_failure_reports_persisted_request_without_claiming_success(self):
        model = RequestWriteModel()
        self.assertFalse(model.request(notify_ok=False))
        self.assertEqual(model.status, {'requestStage': 'notify', 'requestPersisted': True,
                                       'requestNotified': False, 'requestRootStage': 'ready',
                                       'requestRootError': 'none'})
        self.assertEqual(model.publisher.request_file['requestID'], A)
        self.assertEqual(model.write_attempts, 1)
        self.assertEqual(model.notify_attempts, 1)
        self.assertIs(type(model.status['requestPersisted']), bool)
        self.assertIs(type(model.status['requestNotified']), bool)

    def test_success_requires_both_persistence_and_notification(self):
        for write_ok in (False, True):
            for notify_ok in (False, True):
                with self.subTest(write_ok=write_ok, notify_ok=notify_ok):
                    model = RequestWriteModel()
                    self.assertEqual(model.request(write_ok=write_ok, notify_ok=notify_ok), write_ok and notify_ok)
                    self.assertEqual(model.status['requestPersisted'], write_ok)
                    self.assertEqual(model.status['requestNotified'], write_ok and notify_ok)
                    self.assertEqual(model.status['requestStage'],
                                     'write' if not write_ok else 'success' if notify_ok else 'notify')
                    self.assertEqual(model.notify_attempts, int(write_ok))

    def test_request_status_optional_does_not_change_legacy_bool_or_write(self):
        for kwargs in ({}, {'notify_ok': False}, {'lock_ok': False}, {'main_thread': True}):
            with self.subTest(kwargs=kwargs):
                with_status, legacy = RequestWriteModel(), RequestWriteModel()
                expected = with_status.request(**kwargs)
                self.assertEqual(legacy.request(status_out=False, **kwargs), expected)
                self.assertIsNone(legacy.status)
                self.assertEqual(legacy.publisher.request_file, with_status.publisher.request_file)
                self.assertEqual(legacy.notify_attempts, with_status.notify_attempts)

    def test_invalid_clocks_and_ids_never_persist_or_notify(self):
        for token in (None, '', A.lower(), '../' + A, 17, {'requestID': A}):
            model = RequestWriteModel()
            self.assertFalse(model.request(token=token))
            self.assertEqual(model.status['requestStage'], 'invalid-id')
            self.assertEqual(model.root_opens, 0)
        for stamp in (-1, 0, math.nan, math.inf, -math.inf):
            model = RequestWriteModel()
            self.assertFalse(model.request(now=stamp))
            self.assertEqual(model.status['requestStage'], 'clock')
            self.assertIsNone(model.publisher.request_file)
            self.assertEqual(model.write_attempts, 0)
            self.assertEqual(model.notify_attempts, 0)

    def test_guard_precedence_does_not_attempt_filesystem_before_gate(self):
        model = RequestWriteModel()
        for kwargs, expected in (({'main_thread': True, 'process_ok': False, 'gate_ok': False}, 'thread'),
                                 ({'process_ok': False, 'gate_ok': False}, 'process'),
                                 ({'gate_ok': False}, 'gate')):
            self.assertFalse(model.request(**kwargs))
            self.assertEqual(model.status['requestStage'], expected)
        self.assertEqual(model.root_opens, 0)
        self.assertEqual(model.lock_attempts, 0)

    def test_persisted_notify_failure_can_be_acknowledged_by_verified_heartbeat(self):
        model = RequestWriteModel()
        caller = ConsumerModel()
        caller.invalidate(A)
        self.assertFalse(model.request(notify_ok=False))
        caller.request_confirmed = model.status['requestPersisted']
        self.assertTrue(caller.ack_required)
        # A failed notification is NOT an ack; only a verified publication is.
        self.assertFalse(caller.active)
        model.publisher.publish({'expandedEnabled': True}, request=False)
        self.assertEqual(model.publisher.manifest['requestID'], A)
        self.assertTrue(caller.complete(caller.begin_read(), model.publisher.manifest))
        self.assertTrue(caller.active)
        self.assertFalse(model.status['requestNotified'])


    def test_every_root_failure_blocks_lock_write_notify_and_uses_closed_status(self):
        stages = ('path', 'container-shape', 'container-open', 'container-identity',
                  'library-open', 'caches-open', 'mirror-open', 'mirror-create',
                  'mirror-stat', 'mirror-mode', 'mirror-owner')
        errors = ('denied', 'missing', 'symlink', 'not-directory', 'invalid',
                  'changed', 'io', 'resource', 'unsupported', 'other')
        # Independent transport model, not Darwin path/sandbox execution.
        for stage in stages:
            for error in errors:
                with self.subTest(stage=stage, error=error):
                    model = RequestWriteModel()
                    model.publisher.write_request(B)
                    before = copy.deepcopy(model.publisher.request_file)
                    self.assertFalse(model.request(root_ok=False, root_status=(stage, error)))
                    self.assertEqual(model.status['requestRootStage'], stage)
                    self.assertEqual(model.status['requestRootError'], error)
                    self.assertEqual(set(model.status), {'requestStage', 'requestPersisted',
                                     'requestNotified', 'requestRootStage', 'requestRootError'})
                    self.assertEqual((model.lock_attempts, model.write_attempts, model.notify_attempts),
                                     (0, 0, 0))
                    self.assertEqual(model.publisher.request_file, before)

    def test_new_request_diagnostics_cannot_retain_previous_root_failure(self):
        model = RequestWriteModel()
        self.assertFalse(model.request(root_ok=False, root_status=('mirror-mode', 'denied')))
        self.assertTrue(model.request())
        self.assertEqual((model.status['requestRootStage'], model.status['requestRootError']),
                         ('ready', 'none'))
        self.assertFalse(model.request(main_thread=True))
        self.assertEqual((model.status['requestRootStage'], model.status['requestRootError']),
                         ('not-attempted', 'none'))


class RequestAckBehavior(unittest.TestCase):
    def setUp(self):
        self.enabled = {'expandedEnabled': True, 'expandedSelectedID': A}
        self.disabled = dict(self.enabled, expandedEnabled=False)
        self.asset = {'id': A, 'filename': 'media.png', 'size': 97}

    def published(self, token=A, settings=None):
        model = PublicationModel()
        model.write_request(token)
        model.publish(self.enabled if settings is None else settings, asset=self.asset)
        return model

    def test_delayed_old_changed_does_not_release_invalidated_enabled_lease(self):
        publisher = self.published()
        old = copy.deepcopy(publisher.manifest)
        caller = ConsumerModel()
        caller.invalidate(A, settings=False)
        caller.request_confirmed = True
        self.assertTrue(caller.complete(caller.begin_read(), old))
        self.assertTrue(caller.active)
        caller.invalidate(B)
        self.assertFalse(caller.active)
        caller.request_confirmed = publisher.write_request(B)
        # Delayed Darwin notification yields old enabled mirror still inside 6 s.
        self.assertTrue(fresh(old['publishedAt']))
        self.assertFalse(caller.complete(caller.begin_read(), old))
        self.assertFalse(caller.active)
        publisher.publish(self.disabled)
        self.assertEqual(publisher.manifest['requestID'], B)
        self.assertTrue(caller.complete(caller.begin_read(), publisher.manifest))
        self.assertFalse(caller.active)

    def test_old_read_completion_cannot_cross_request_generation(self):
        publisher = self.published()
        caller = ConsumerModel()
        old_read = caller.begin_read()
        old_manifest = copy.deepcopy(publisher.manifest)
        caller.invalidate(B)
        caller.request_confirmed = publisher.write_request(B)
        publisher.publish(self.enabled, asset=self.asset)
        self.assertFalse(caller.complete(old_read, publisher.manifest))
        self.assertFalse(caller.active)  # Even a matching new ack cannot rescue an old read generation.
        self.assertTrue(caller.complete(caller.begin_read(), publisher.manifest))
        self.assertTrue(caller.active)
        self.assertFalse(caller.complete(old_read, old_manifest))
        self.assertTrue(caller.active)  # Discard, do not mutate a newer completed generation.
        self.assertFalse(caller.complete(caller.begin_read(), old_manifest))
        self.assertFalse(caller.active)  # Old ack never reopens the gate, even on identical revision.

    def test_request_before_capture_acknowledges_current_source(self):
        transport = LockedTransportModel(self.disabled)
        self.assertTrue(transport.request(B))
        transport.capture()
        transport.lock_target()
        self.assertTrue(transport.verify())
        self.assertEqual(transport.bound, B)
        self.assertEqual(transport.finish(), 'ok')
        self.assertEqual(transport.publisher.manifest['requestID'], B)
        self.assertFalse(transport.publisher.manifest['configuration']['expandedEnabled'])

    def test_request_between_capture_and_target_lock_cannot_ack_stale_source(self):
        transport = LockedTransportModel(self.enabled)
        transport.publisher = self.published()
        old = copy.deepcopy(transport.publisher.manifest)
        transport.capture()
        transport.source = self.disabled
        self.assertTrue(transport.request(B))
        transport.lock_target()
        self.assertFalse(transport.verify())
        self.assertIsNone(transport.bound)
        self.assertEqual(transport.finish(), 'stale')
        self.assertEqual(transport.publisher.manifest, old)
        self.assertNotEqual(transport.publisher.manifest.get('requestID'), B)

    def test_request_during_copy_waits_for_lock_then_fresh_follow_up(self):
        transport = LockedTransportModel(self.enabled)
        transport.publisher = self.published()
        transport.capture()
        transport.lock_target()  # This lock is held throughout streaming copy.
        transport.source = self.disabled
        self.assertEqual(transport.request(B), 'waiting')
        self.assertEqual(transport.publisher.request_file['requestID'], A)
        self.assertFalse(transport.verify())
        self.assertEqual(transport.finish(), 'stale')
        self.assertEqual(transport.publisher.request_file['requestID'], B)
        self.assertEqual(transport.publisher.manifest['requestID'], A)
        transport.capture()
        transport.lock_target()
        self.assertTrue(transport.verify())
        self.assertEqual(transport.bound, B)
        self.assertEqual(transport.finish(), 'ok')
        self.assertEqual(transport.publisher.manifest['requestID'], B)
        self.assertFalse(transport.publisher.manifest['configuration']['expandedEnabled'])

    def test_request_after_source_verification_cannot_slip_into_that_commit(self):
        transport = LockedTransportModel(self.enabled)
        transport.publisher = self.published()
        old_revision = transport.publisher.manifest['revision']
        transport.capture()
        transport.lock_target()
        self.assertTrue(transport.verify())
        self.assertEqual(transport.bound, A)
        self.assertEqual(transport.request(B), 'waiting')
        self.assertEqual(transport.finish(asset=self.asset), 'ok')
        self.assertEqual(transport.publisher.manifest['requestID'], A)
        self.assertEqual(transport.publisher.request_file['requestID'], B)
        transport.capture()
        transport.lock_target()
        self.assertTrue(transport.verify())
        self.assertEqual(transport.finish(asset=self.asset), 'ok')
        self.assertEqual(transport.publisher.manifest['requestID'], B)
        self.assertEqual(transport.publisher.manifest['revision'], old_revision)

    def test_request_after_commit_requires_another_verified_publication(self):
        publisher = self.published()
        revision, notifications = publisher.manifest['revision'], publisher.notifications
        self.assertTrue(publisher.write_request(B))
        self.assertEqual(publisher.manifest['requestID'], A)
        publisher.publish(self.enabled, asset=self.asset)
        self.assertEqual(publisher.manifest['requestID'], B)
        self.assertEqual(publisher.manifest['revision'], revision)
        self.assertEqual(publisher.notifications, notifications + 1)

    def test_compact_only_same_revision_new_ack_posts_without_request_notification(self):
        publisher = self.published()
        revision = publisher.manifest['revision']
        notifications = publisher.notifications
        publisher.write_request(B)
        # Simulate notify coalescing/loss: a plain heartbeat sees the fixed file.
        publisher.publish(dict(self.enabled, enabled=True, selectedID=B, speed=4), asset=self.asset)
        self.assertEqual(publisher.manifest['revision'], revision)
        self.assertEqual(publisher.manifest['requestID'], B)
        self.assertEqual(publisher.notifications, notifications + 1)
        self.assertEqual(set(publisher.manifest['configuration']), set(DEFAULTS))


    def test_heartbeat_retains_ack_only_for_current_valid_fixed_request(self):
        publisher = self.published()
        revision = publisher.manifest['revision']
        publisher.publish(self.enabled, asset=self.asset, now=1000)
        self.assertEqual(publisher.manifest['requestID'], A)  # Existing ack survives request age >60 s.
        self.assertEqual(publisher.manifest['revision'], revision)
        publisher.request_file = {'schema': 1, 'requestID': B, 'requestedAt': 100}
        publisher.publish(self.enabled, asset=self.asset, now=1001)
        self.assertNotIn('requestID', publisher.manifest)  # No fallback to old A for current expired B.
        publisher.write_request(B, now=1001)
        publisher.publish(self.enabled, asset=self.asset, now=1001)
        self.assertEqual(publisher.manifest['requestID'], B)
        publisher.request_file = None
        publisher.publish(self.enabled, asset=self.asset, now=1002)
        self.assertNotIn('requestID', publisher.manifest)

    def test_request_schema_uuid_timestamp_validation_and_new_ack_age_limit(self):
        valid = {'schema': 1, 'requestID': A, 'requestedAt': 100}
        self.assertEqual(request_ack(valid), A)
        self.assertEqual(request_ack(dict(valid, requestedAt=40)), A)
        for bad in (None, [], {}, dict(valid, schema=2), dict(valid, requestID=A.lower()),
                    dict(valid, requestID='../' + A), dict(valid, requestID=1),
                    dict(valid, requestedAt=0), dict(valid, requestedAt=-1),
                    dict(valid, requestedAt=39.9999), dict(valid, requestedAt=100.0001),
                    dict(valid, requestedAt=math.nan), dict(valid, requestedAt=math.inf),
                    dict(valid, requestedAt=-math.inf), dict(valid, requestedAt='100')):
            with self.subTest(request=bad):
                self.assertIsNone(request_ack(bad))
        previous = self.published().manifest
        for stamp in (0, -1, 100.0001, math.nan, math.inf):
            self.assertIsNone(request_ack(dict(valid, requestedAt=stamp), previous))
        self.assertIsNone(request_ack(valid, now=math.nan))
        for token in (A.lower(), '../' + A, '', None, 7):
            self.assertFalse(PublicationModel().write_request(token))

    def test_ack_only_commit_rejected_between_before_after_or_final_snapshot(self):
        for settings, asset in ((self.enabled, self.asset), (self.disabled, None)):
            with self.subTest(enabled=settings['expandedEnabled']):
                publisher = self.published(settings=settings)
                before = copy.deepcopy(publisher.manifest)
                publisher.write_request(B)
                publisher.publish(settings, asset=asset)
                after = publisher.manifest
                self.assertEqual(before['revision'], after['revision'])
                self.assertFalse(coherent(before, after, settings, asset))
                self.assertFalse(coherent(before, before, settings, asset, last=after))
                self.assertTrue(coherent(after, after, settings, asset, last=after))
                absent = copy.deepcopy(before)
                absent.pop('requestID')
                self.assertFalse(coherent(absent, before, settings, asset))

    def test_only_absent_ack_bootstraps_and_malformed_present_ack_never_qualifies(self):
        for token in (None, '', A.lower(), '../' + A, 17, {'requestID': A}, [A]):
            with self.subTest(token=token):
                manifest = self.published().manifest
                if token is None:
                    manifest.pop('requestID')  # Truly absent, not plist null.
                else:
                    manifest['requestID'] = token
                self.assertEqual(coherent(manifest, manifest, self.enabled, self.asset), token is None)
                caller = ConsumerModel()
                caller.invalidate(A, settings=False)
                self.assertEqual(caller.complete(caller.begin_read(), manifest), token is None)
                caller.invalidate(B)
                self.assertFalse(caller.complete(caller.begin_read(), manifest))
                self.assertFalse(caller.active)
        # Explicit null is present and invalid in the abstract boundary model.
        manifest = self.published().manifest
        manifest['requestID'] = None
        caller = ConsumerModel()
        caller.invalidate(A, settings=False)
        self.assertFalse(coherent(manifest, manifest, self.enabled, self.asset))
        self.assertFalse(caller.complete(caller.begin_read(), manifest))

    def test_lock_timeout_keeps_old_live_lease_closed_and_request_serial_unconsumed(self):
        transport = LockedTransportModel(self.enabled)
        transport.publisher = self.published()
        old = copy.deepcopy(transport.publisher.manifest)
        caller = ConsumerModel()
        caller.invalidate(B)
        transport.capture()
        transport.lock_target()
        self.assertEqual(transport.request(B), 'waiting')
        caller.request_confirmed = transport.timeout(B)
        self.assertFalse(caller.request_confirmed)
        self.assertEqual(transport.publisher.request_file['requestID'], A)
        self.assertTrue(fresh(old['publishedAt']))
        self.assertFalse(caller.complete(caller.begin_read(), old))
        self.assertFalse(caller.complete(caller.begin_read(), old, lock_ok=False))
        self.assertFalse(caller.active)
        coalescer = CoalescerModel()
        coalescer.request(invalidates=True, acknowledge=True)
        self.assertFalse(coalescer.complete(coalescer.capture(), False))
        self.assertEqual(coalescer.acknowledged, 0)
        self.assertEqual(coalescer.requests, 1)
        self.assertTrue(coalescer.complete(coalescer.capture(), True))

    def test_verified_matching_ack_independent_of_request_bool_but_lease_mandatory(self):
        publisher = self.published(B)
        caller = ConsumerModel()
        caller.invalidate(B)
        # The runtime never grants from the API BOOL. A verified matching ack
        # can arrive via heartbeat even when notify failed after persistence.
        self.assertFalse(caller.request_confirmed)
        self.assertTrue(caller.complete(caller.begin_read(), publisher.manifest))
        self.assertTrue(caller.ack_required)
        self.assertTrue(caller.active)
        self.assertFalse(caller.complete(caller.begin_read(), publisher.manifest, now=106.0001))
        self.assertFalse(caller.active)
        self.assertFalse(coherent(publisher.manifest, publisher.manifest, self.enabled,
                                 self.asset, now=106.0001))

    def test_unreadable_source_settings_cannot_fabricate_default_off_ack(self):
        publisher = self.published(settings=self.disabled)
        old = copy.deepcopy(publisher.manifest)
        publisher.write_request(B)
        self.assertEqual(publisher.publish({}, source_available=False), 'failed')
        self.assertEqual(publisher.manifest, old)
        self.assertNotEqual(publisher.manifest.get('requestID'), B)

    def test_first_save_absence_is_only_enoent_under_source_lock(self):
        publish = body('static ICBResult ICBPublish(')
        source_lock = publish.index('originalLock = ICBLock(original, NO)')
        read = publish.index('NSDictionary *currentSettings = ICBPlistAt(original')
        check = publish.index('fstatat(original, "settings.plist", &entry, AT_SYMLINK_NOFOLLOW)')
        defaults = publish.index('currentSettings = @{};')
        verify = publish.index('!currentSettings || !ICBGenerationIs(generation)')
        ack = publish.index('NSString *requestID = ICBReadRequest(target, previous)')
        self.assertEqual([source_lock, read, check, defaults, verify, ack],
                         sorted([source_lock, read, check, defaults, verify, ack]))
        self.assertIn('< 0 && errno == ENOENT)', publish[check:defaults])
        self.assertEqual(publish.count('currentSettings = @{};'), 1)

    def test_first_install_without_file_gets_one_off_ack_then_quiet_ticks(self):
        model = IdlePublisherModel()
        model.event(request=True)
        model.publisher.write_request(A)
        # Exact ENOENT maps to Shared's default OFF; no invented enabled sample.
        self.assertEqual(model.tick({}), 'ok')
        self.assertEqual(model.publisher.manifest['requestID'], A)
        self.assertEqual(model.publisher.manifest['configuration'], DEFAULTS)
        for _ in range(30):
            self.assertEqual(model.tick({}), 'skipped')
        self.assertEqual(model.publications, 1)
        self.assertEqual(model.target_visits, 1)

    def test_nonabsence_source_errors_never_become_defaults(self):
        for state in ('corrupt', 'symlink', 'permission', 'directory', 'short-read', 'io-error'):
            with self.subTest(state=state):
                publisher = self.published(settings=self.disabled)
                publisher.write_request(B)
                old = copy.deepcopy(publisher.manifest)
                self.assertEqual(publisher.publish({}, source_available=False), 'failed')
                self.assertEqual(publisher.manifest, old)
                self.assertNotEqual(publisher.manifest.get('requestID'), B)

    def test_busy_late_request_after_final_verification_not_consumed_by_old_success(self):
        coalescer = CoalescerModel()
        coalescer.request(invalidates=True, acknowledge=True)
        old = coalescer.capture()
        for _ in range(1000):
            coalescer.request(invalidates=True, acknowledge=True)
        self.assertTrue(coalescer.complete(old, True, already_verified=True))
        self.assertEqual(coalescer.acknowledged, 1)  # NOT the current 1001.
        self.assertEqual(coalescer.requests, 1001)
        self.assertTrue(coalescer.pending)
        follow_up = coalescer.capture()
        self.assertTrue(coalescer.complete(follow_up, True))
        self.assertEqual(coalescer.acknowledged, 1001)


class IdleAndCooldownBehavior(unittest.TestCase):
    def test_default_disabled_timer_only_reads_source(self):
        model = IdlePublisherModel()
        for _ in range(1000):
            self.assertEqual(model.tick({'enabled': True, 'selectedID': A}), 'skipped')
        self.assertEqual(model.source_reads, 1000)
        self.assertEqual(model.target_visits, 0)
        self.assertEqual(model.publications, 0)

    def test_startup_or_settings_off_publishes_once_then_disabled_ticks_skip(self):
        for request in (False, True):
            with self.subTest(request=request):
                model = IdlePublisherModel()
                model.event(request=request)
                self.assertEqual(model.tick({}), 'ok')
                self.assertEqual(model.publications, 1)
                self.assertEqual(model.tick({}), 'skipped')
                self.assertEqual(model.target_visits, 1)
                model.event()
                self.assertEqual(model.tick({'expandedEnabled': False}), 'ok')
                self.assertEqual(model.publications, 2)
                self.assertEqual(model.tick({}), 'skipped')

    def test_disabled_new_request_acks_same_revision_and_failed_off_retry_remains_pending(self):
        model = IdlePublisherModel()
        model.event(request=True)
        model.publisher.write_request(A)
        self.assertEqual(model.tick({}), 'ok')
        revision = model.publisher.manifest['revision']
        model.event(request=True)
        model.publisher.write_request(B)
        self.assertEqual(model.tick({}, success=False), 'failed')
        self.assertNotEqual(model.completed, model.generation)
        self.assertNotEqual(model.requests, model.acknowledged)
        self.assertEqual(model.tick({}), 'ok')
        self.assertEqual(model.publisher.manifest['revision'], revision)
        self.assertEqual(model.publisher.manifest['requestID'], B)
        self.assertEqual(model.tick({}), 'skipped')

    def test_enabled_heartbeat_continues_until_off_event_is_published(self):
        model = IdlePublisherModel()
        enabled = {'expandedEnabled': True}
        for _ in range(20):
            self.assertEqual(model.tick(enabled), 'ok')
        self.assertEqual(model.publications, 20)
        model.event()
        self.assertEqual(model.tick({}), 'ok')
        self.assertFalse(model.publisher.manifest['configuration']['expandedEnabled'])
        self.assertEqual(model.tick({}), 'skipped')
        self.assertEqual(model.publications, 21)

    def test_failed_locator_cools_at_least_ten_seconds_after_probe_finishes(self):
        locator = LocatorCooldownModel()
        self.assertFalse(locator.locate(0, probe_duration=3))
        self.assertEqual(locator.next_probe, 13)
        for now in (2, 4, 6, 8, 10, 12.9999):
            self.assertFalse(locator.locate(now))
        self.assertEqual(locator.probes, 1)
        self.assertFalse(locator.locate(13))
        self.assertEqual(locator.probes, 2)
        self.assertEqual(locator.next_probe, 23)

    def test_request_has_one_override_but_busy_coalescing_cannot_make_retry_loop(self):
        locator = LocatorCooldownModel()
        self.assertFalse(locator.locate(0))
        self.assertFalse(locator.locate(2, request=True))
        self.assertEqual(locator.probes, 2)
        self.assertEqual(locator.next_probe, 12)
        for index in range(1000):
            self.assertFalse(locator.locate(2 + index / 1000, request=True))
        self.assertEqual(locator.probes, 2)
        self.assertFalse(locator.locate(11.9999, request=True))
        self.assertFalse(locator.locate(12))
        self.assertEqual(locator.probes, 3)
        self.assertFalse(locator.locate(13, request=True))
        self.assertEqual(locator.probes, 4)  # New failure window gets only one override.

    def test_successful_locator_cache_is_validated_without_repeating_full_probes(self):
        locator = LocatorCooldownModel()
        self.assertTrue(locator.locate(0, success=True))
        for now in range(2, 100, 2):
            self.assertTrue(locator.locate(now))
        self.assertEqual(locator.probes, 1)
        self.assertEqual(locator.validations, 49)
        self.assertFalse(locator.locate(100, cached_valid=False))
        self.assertEqual(locator.probes, 2)
        self.assertFalse(locator.locate(102))
        self.assertEqual(locator.probes, 2)
        self.assertTrue(locator.locate(103, request=True, success=True))
        self.assertTrue(locator.cached)
        self.assertEqual(locator.next_probe, 0)
        self.assertFalse(locator.retry_used)


if __name__ == '__main__':
    print('STATIC SOURCE CONTRACTS + INDEPENDENT ABSTRACT PYTHON MODELS ONLY; '
          'NOT Objective-C execution, device, sandbox, or IPC tests.', flush=True)
    unittest.main(verbosity=2)
