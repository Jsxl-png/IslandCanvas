#!/usr/bin/env python3
"""Independent album bridge contracts and verbatim production C lease execution.
No Darwin sandbox, CFPreferences, UIKit, process injection or device assertions.
"""
from pathlib import Path
import ctypes, math, plistlib, re, shutil, subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]
SOURCE=(ROOT/'src/ICDecorationBridge.m').read_text()
OLD=(ROOT/'src/ICExpandedBridge.m').read_text()
def block(text,name):
    match=re.search(r'\b'+re.escape(name)+r'\([^;{}]*\)\s*\{',text)
    if not match: raise ValueError(name)
    brace=text.index('{',match.start());depth=0
    for token in re.finditer(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]',text[brace:]):
        if token[0]=='{':depth+=1
        elif token[0]=='}':
            depth-=1
            if not depth:return text[match.start():brace+token.end()]
    raise ValueError(name)
class BridgeContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp=tempfile.TemporaryDirectory(prefix='ic-decoration-bridge-')
        cls.addClassCleanup(cls.temp.cleanup)
        p=Path(cls.temp.name); src=p/'lease.c'
        src.write_text('#include <math.h>\nstatic int '+block(SOURCE,'ICDBFresh')+
                       '\nstatic int '+block(SOURCE,'ICDBPayloadAck')+
                       '\nint check(double t,double n,double l){return ICDBFresh(t,n,l);}\n'
                       'int payload(int p,int b,int r){return ICDBPayloadAck(p,b,r);}\n')
        compiler=shutil.which('clang') or shutil.which('cc')
        if not compiler:raise RuntimeError('native C compiler required')
        cls.libraries=[]
        for optimization in ('-O0','-O2'):
            so=p/(optimization+'.so')
            subprocess.run([compiler,optimization,'-std=c11','-Wall','-Wextra','-Werror','-shared','-fPIC',str(src),'-o',str(so)],check=True)
            lib=ctypes.CDLL(str(so));lib.check.argtypes=[ctypes.c_double]*3;lib.check.restype=ctypes.c_int
            lib.payload.argtypes=[ctypes.c_int]*3;lib.payload.restype=ctypes.c_int
            cls.libraries.append(lib)
    def test_production_payload_ack_all_cases(self):
        for lib in self.libraries:
            for previous in (0,1):
                for same_bytes in (0,1):
                    for same_request in (0,1):
                        self.assertEqual(lib.payload(previous,same_bytes,same_request),
                                         not previous or same_bytes or not same_request)
            self.assertEqual(lib.payload(1,0,1),0)
    def test_production_lease_boundaries(self):
        for lib in self.libraries:
            for stamp,now,expected in [(100,100,1),(100,106,1),(100,106.00001,0),(100,99,0),(0,0,0),(-1,1,0)]:
                self.assertEqual(lib.check(stamp,now,6),expected)
    def test_production_lease_nonfinite(self):
        for lib in self.libraries:
            for invalid in (math.nan,math.inf,-math.inf):
                self.assertEqual(lib.check(invalid,100,6),0)
                self.assertEqual(lib.check(100,invalid,6),0)
    def test_baseline_foreign_identity_and_atomic_primitives_unchanged(self):
        names=['UUID','Absolute','OpenAbsolute','DataAtWithError','ContainerMatchesWithError','ContainerMatches','ValidateContainer','ObjectABI','ProxyContainer','FindContainer','OpenDestination','WriteAll','Replaceable','InstallTemp','AtomicPlist']
        for name in names:
            with self.subTest(name=name):
                self.assertEqual(block(SOURCE,'ICDB'+name).replace('ICDB','ICB'),block(OLD,'ICB'+name))
    def test_raw_media_cap_and_plist_overhead_are_separate(self):
        limit = 31457280
        def constant(source, name):
            return re.search(r'(?:static const \w+ '+name+r'\s*=|#define '+name+r')\s*([^;\n]+)', source)[1]
        # Evaluate only integer arithmetic from the production declarations;
        # independent expected values catch a wrong-but-consistent lower cap.
        def integer(expression, symbols=None):
            for key, value in (symbols or {}).items():
                expression = expression.replace(key, str(value))
            expression = re.sub(r'(?<=\d)[uUlL]+\b', '', expression)
            self.assertRegex(expression, r'^[\d\s()+*]+$')
            return eval(expression, {'__builtins__': {}}, {})
        media_limit = integer(constant(SOURCE, 'ICDBMaxMediaBytes'))
        envelope_limit = integer(constant(SOURCE, 'ICDBMaxEnvelopeBytes'),
                                 {'ICDBMaxMediaBytes': media_limit})
        self.assertEqual(media_limit, limit)
        self.assertEqual(envelope_limit, 2 * limit + 32768)
        shared = (ROOT/'Shared/ICDecorationMedia.m').read_text()
        self.assertEqual(integer(constant(shared, 'IC_DM_BYTES')), limit)
        self.assertIn('st->st_size <= IC_DM_BYTES', shared)
        self.assertIn('data.length > IC_DM_BYTES', shared)
        publish, read = block(SOURCE, 'ICDBPublish'), block(SOURCE, 'ICDecorationReadEnvelopeStatus')
        self.assertIn('material.length > ICDBMaxMediaBytes', publish)
        self.assertIn('expandedMaterial.length > ICDBMaxMediaBytes', publish)
        self.assertIn('material.length <= ICDBMaxMediaBytes', read)
        self.assertIn('expandedMaterial.length <= ICDBMaxMediaBytes', read)
        self.assertIn('material.length + expandedMaterial.length <= 2u * ICDBMaxMediaBytes', read)
        self.assertLess(publish.index('material.length > ICDBMaxMediaBytes'),
                        publish.index('ICDBOpenDestination('))
        self.assertIn('ICDBAtomicPlist(root, "envelope.plist", envelope, ICDBMaxEnvelopeBytes)', publish)
        for function in (publish, read):
            self.assertIn('"envelope.plist", ICDBMaxEnvelopeBytes', function)
        self.assertNotRegex(SOURCE, r'8u\s*\*\s*1024u\s*\*\s*1024u')

    def test_real_binary_plist_fits_full_raw_cap_but_overhead_never_grants_raw_bytes(self):
        # Python's binary plist serializer, not Foundation/Objective-C execution.
        # Config shape mirrors normalized production config without weakening it.
        defaults = (ROOT/'Shared/ICDecorations.h').read_text()
        config = {key: value == 'YES' for key, value in
                  re.findall(r'X\((\w+),\s*(YES|NO)\)', defaults)}
        config.update({key: float(value) for key, value in
                       re.findall(r'X\((\w+),\s*(-?[\d.]+),', defaults)})
        config.update({key: int(value) for key, value in
                       re.findall(r'X\((\w+),\s*(-?\d+)\)', defaults)})
        for key in ('recordingSelectedID', 'albumSelectedID', 'albumExpandedSelectedID'):
            config[key] = 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA'
        self.assertEqual(len(config), 53)
        self.assertEqual(config['albumSideScale'], 1.0)
        self.assertIs(config['albumSideHideBackdrop'], False)
        self.assertIs(config['recordingSyncCompactPlayback'], False)
        self.assertEqual({key for key in config if key.startswith('albumExpanded')}, {
            'albumExpandedEnabled', 'albumExpandedReplacementEnabled', 'albumExpandedSyncPlayback',
            'albumExpandedHeartbeatEnabled', 'albumExpandedRotation', 'albumExpandedCircle',
            'albumExpandedHideBackdrop', 'albumExpandedSpeed', 'albumExpandedPlaybackSpeed',
            'albumExpandedOpacity', 'albumExpandedScale', 'albumExpandedRightScale',
            'albumExpandedHeartbeatSpeed', 'albumExpandedOffsetX', 'albumExpandedOffsetY',
            'albumExpandedRotationDirection', 'albumExpandedSelectedID'})
        self.assertIs(config['independentSwitches'], False)
        limit = 31457280
        for size in (0, 1, 8*1024*1024+1, limit-1, limit, limit+1):
            raw = {'schema': 1, 'requestID': 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',
                   'publishedAt': 100.0, 'configuration': config, 'material': b'\0'*size,
                   'expandedMaterial': b''}
            encoded = plistlib.dumps(raw, fmt=plistlib.FMT_BINARY)
            self.assertLessEqual(len(encoded), size + 32768)
            self.assertEqual(plistlib.loads(encoded), raw)
            # Per-material validation remains 30 MiB; framing never grants extra raw bytes.
            if size == limit+1:
                self.assertLessEqual(len(encoded), limit+32768)
                self.assertGreater(len(raw['material']), limit)
        dual = {'schema': 1, 'requestID': 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',
                'publishedAt': 100.0, 'configuration': config, 'material': b'\0'*limit,
                'expandedMaterial': b'\1'*limit}
        self.assertLessEqual(len(plistlib.dumps(dual, fmt=plistlib.FMT_BINARY)), 2*limit+32768)

    def test_namespace_and_no_waveform_state(self):
        self.assertIn('@"com.jsxl.islandcanvas.decorations"',SOURCE)
        for name in ('"request.plist"','"envelope.plist"'):self.assertIn(name,SOURCE)
        for name in ('"bridge.plist"','"settings.plist"','"bridge-request.plist"','ICExpandedReadMirror','ICSelectedExpandedAsset','notify_get_state'):
            self.assertNotIn(name,SOURCE)
    def test_private_owner_before_mode_repair(self):
        helper=block(SOURCE,'ICDBDirectoryAtWithStatus')
        self.assertLess(helper.index('st.st_uid != geteuid()'),helper.index('fchmod('))
        lock=block(SOURCE,'ICDBLock')
        self.assertLess(lock.index('st.st_uid != geteuid()'),lock.index('fchmod('))
        self.assertIn('if (!create ||',lock)
    def test_own_capability_no_foreign_sidecar(self):
        own=block(SOURCE,'ICDBOwnRoot')
        self.assertIn('ICOpenExpandedOwnCache()',own)
        self.assertNotIn('ICDBFindContainer',own)
        self.assertNotIn('metadata',own)
        self.assertIn('ICDBPrivateDirectory(root)',own)
    def test_private_reader_is_bounded_and_descriptor_stable(self):
        reader=block(SOURCE,'ICDBPrivatePlist')
        for token in ('AT_SYMLINK_NOFOLLOW','O_NOFOLLOW','O_NONBLOCK','S_ISREG','st_nlink != 1','entry.st_uid != geteuid()', '0600','st.st_dev == entry.st_dev','st.st_ino == entry.st_ino','st.st_size <= limit','errno == EINTR','tail == 0','after.st_ctimespec','after.st_mtimespec'):
            self.assertIn(token,reader)
        for token in ('fchmod','O_CREAT','dataWithContentsOfFile','writeToFile'):self.assertNotIn(token,reader)
    def test_reader_requires_exact_request_lease_root_reopen(self):
        wrapper=block(SOURCE,'ICDecorationReadEnvelope')
        self.assertRegex(wrapper, r'\{\s*return ICDecorationReadEnvelopeStatus\(requestID, NULL\);\s*\}')
        read=block(SOURCE,'ICDecorationReadEnvelopeStatus')
        for token in ('NSThread.isMainThread','ICDBIsOwnProcess()','ICDBUUID(requestID)','ICDBLock(root, NO)','raw.count == 6', '[material isKindOfClass:NSData.class]', '[expandedMaterial isKindOfClass:NSData.class]',
                      'material.length + expandedMaterial.length <= 2u * ICDBMaxMediaBytes', '[config isEqual:raw[@"configuration"]]','[raw[@"requestID"] isEqual:requestID]','timeIntervalSince1970, 6)','ICDBOwnRoot(NO)','a.st_dev == b.st_dev','a.st_ino == b.st_ino',
                      'ICDBUUID(raw[@"requestID"])', '[request[@"requestID"] isEqual:requestID]',
                      '[request[@"schema"] isEqual:@1]', 'BOOL acknowledged = valid &&',
                      'return acknowledged ? raw : nil;'):
            self.assertIn(token,read)
        self.assertLess(read.index('ICDBOwnRoot(NO)',read.index('NSDictionary *request')),read.index('ICDBUnlock'))
        self.assertLess(read.index('a.st_ino == b.st_ino'), read.index('BOOL acknowledged ='))
        self.assertLess(read.index('BOOL acknowledged ='), read.index('return acknowledged ? raw : nil;'))
        self.assertNotIn('bootstrap',read)

    def test_wait_status_requires_fully_valid_different_ack_but_returns_no_payload(self):
        read=block(SOURCE,'ICDecorationReadEnvelopeStatus')
        self.assertIn('if (awaitingAcknowledgement) *awaitingAcknowledgement = NO;', read)
        self.assertIn('*awaitingAcknowledgement = valid && !acknowledged &&', read)
        # Checking a second six-second lease after unlock prevents an expired
        # envelope from becoming a waiting grace period. Bad root/owner/lock
        # errors must remain hard failure, not pending acknowledgement.
        status=read.split('*awaitingAcknowledgement = valid && !acknowledged &&',1)[1]
        self.assertIn('ICDBFresh([raw[@"publishedAt"] doubleValue], NSDate.date.timeIntervalSince1970, 6)', status)
        self.assertIn('return acknowledged ? raw : nil;', status)
        self.assertNotIn('return raw;', read)

    def test_publisher_changed_payload_requires_new_request_and_preserves_generation_lock(self):
        publish=block(SOURCE,'ICDBPublish')
        for token in ('[previous[@"configuration"] isEqual:config]', '[previous[@"material"] isEqual:material]',
                      '[previous[@"expandedMaterial"] isEqual:expandedMaterial]',
                      'ICDBPayloadAck(previous != nil, samePayload,', '[previous[@"requestID"] isEqual:requestID]',
                      'needsRequest = requestID && !payloadAck', 'if (requestID && payloadAck &&',
                      'if (generation == ICDBGeneration)', 'ICDecorationBridgeNeedsRequestNotification'):
            self.assertIn(token,publish)
        write=publish.index('ICDBAtomicPlist(root, "envelope.plist"')
        self.assertLess(publish.index('if (requestID && payloadAck &&'), write)
        self.assertLess(publish.index('pthread_mutex_lock(&ICDBGenerationMutex)'), write)
        self.assertLess(write, publish.index('pthread_mutex_unlock(&ICDBGenerationMutex)'))
        self.assertLess(publish.index('ICDBUnlock(lock); close(root);', write),
                        publish.index('notify_post(ICDecorationBridgeNeedsRequestNotification'))
        helper=block(SOURCE,'ICDBPayloadAck')
        self.assertIn('!hasPrevious || samePayload || !sameRequest', helper)
    def test_source_io_precedes_target_lock_and_generation_checked(self):
        publish=block(SOURCE,'ICDBPublish')
        self.assertLess(publish.index('ICDecorationReadMaterial'),publish.index('ICDBLock('))
        self.assertLess(publish.index('ICReadDecorations()'),publish.index('ICDBLock('))
        self.assertIn('generation == ICDBGeneration',publish)
        self.assertIn('NSString *requestID = ICDBReadRequest',publish)
        self.assertIn('if (requestID &&',publish)
        self.assertNotIn('ICDecorationDecode',publish)
    def test_no_notify_grants_display(self):
        read=block(SOURCE,'ICDecorationReadEnvelopeStatus')
        self.assertNotIn('notify_',read)
        self.assertNotIn('ICReadDecorations(',read)
        actor=block(SOURCE,'ICDBIsOwnProcess')
        for token in ('getuid() == 501','geteuid() == 501','MediaRemoteUI','bundleIdentifier','_NSGetExecutablePath'):self.assertIn(token,actor)
    def test_request_producer_uses_bridge_canonical_uuid(self):
        # Cross-file SOURCE contract plus format model, not Foundation execution.
        # The old lowercased producer passed each file's isolated tests but was
        # rejected by ICDBUUID before request persistence or notify_post.
        album=(ROOT/'src/ICAlbumDecorations.m').read_text()
        changed=block(album,'ICADChanged')
        self.assertRegex(changed, r'ICADRequestID\s*=\s*NSUUID\.UUID\.UUIDString\s*;')
        self.assertNotIn('lowercaseString', changed)
        canonical=block(SOURCE,'ICDBUUID')
        self.assertIn('initWithUUIDString:value].UUIDString',canonical)
        self.assertIn('[canonical isEqualToString:value]',canonical)
        import uuid
        fixed='01234567-89AB-4CDE-8F01-23456789ABCD'
        def bridge_model(value):
            parsed=str(uuid.UUID(value)).upper()
            return parsed if parsed == value else None
        self.assertEqual(bridge_model(fixed),fixed)
        self.assertIsNone(bridge_model(fixed.lower()))
        checker=(ROOT/'scripts/check-package.py').read_text()
        for resource in ('Root.plist','RecordingStyle.plist','AlbumStyle.plist','ExpandedAlbumStyle.plist'):
            self.assertIn(resource,checker)
        self.assertIn('Decoration integration missing in runtime slice',checker)
        self.assertIn('Decoration integration missing in Preferences slice',checker)

    def test_source_guard_mutations_are_rejected(self):
        # In-memory fixtures only: changing a safety gate must fail its source
        # contract even though most unrelated tokens still remain present.
        from unittest.mock import patch
        mutations=(
            ('test_reader_requires_exact_request_lease_root_reopen',
             'a.st_dev == b.st_dev && a.st_ino == b.st_ino', 'a.st_dev == b.st_dev'),
            ('test_wait_status_requires_fully_valid_different_ack_but_returns_no_payload',
             '*awaitingAcknowledgement = valid && !acknowledged &&',
             '*awaitingAcknowledgement = !acknowledged &&'),
            ('test_reader_requires_exact_request_lease_root_reopen',
             'return acknowledged ? raw : nil;', 'return valid ? raw : nil;'),
            ('test_publisher_changed_payload_requires_new_request_and_preserves_generation_lock',
             'if (requestID && payloadAck &&', 'if (requestID &&'),
            ('test_publisher_changed_payload_requires_new_request_and_preserves_generation_lock',
             'if (generation == ICDBGeneration)', 'if (YES)'),
        )
        for test,old,new in mutations:
            with self.subTest(contract=test):
                self.assertIn(old,SOURCE)
                with patch.dict(globals(),SOURCE=SOURCE.replace(old,new,1)):
                    with self.assertRaises(AssertionError):getattr(self,test)()

    def test_build_and_preferences_connected(self):
        make=(ROOT/'Makefile').read_text();prefs=(ROOT/'prefs/Makefile').read_text()
        for name in ('src/ICDecorationBridge.m','src/ICRecordingDecorations.m','src/ICAlbumDecorations.m','Shared/ICDecorations.m','Shared/ICDecorationMedia.m'):self.assertIn(name,make)
        for name in ('ICDecorationsListController.m','ICDecorationMaterialController.m','../Shared/ICDecorations.m','../Shared/ICDecorationMedia.m'):self.assertIn(name,prefs)
        self.assertIn('ICExpandedAlbumStyleListController',(ROOT/'prefs/Resources/Root.plist').read_text())
if __name__=='__main__':unittest.main(verbosity=2)
