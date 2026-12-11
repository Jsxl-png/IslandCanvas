#!/usr/bin/env python3
"""Independent album bridge contracts and verbatim production C lease execution.
No Darwin sandbox, CFPreferences, UIKit, process injection or device assertions.
"""
from pathlib import Path
import ctypes, math, re, shutil, subprocess, tempfile, unittest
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
        src.write_text('#include <math.h>\nstatic int '+block(SOURCE,'ICDBFresh')+'\nint check(double t,double n,double l){return ICDBFresh(t,n,l);}\n')
        compiler=shutil.which('clang') or shutil.which('cc')
        if not compiler:raise RuntimeError('native C compiler required')
        cls.libraries=[]
        for optimization in ('-O0','-O2'):
            so=p/(optimization+'.so')
            subprocess.run([compiler,optimization,'-std=c11','-Wall','-Wextra','-Werror','-shared','-fPIC',str(src),'-o',str(so)],check=True)
            lib=ctypes.CDLL(str(so));lib.check.argtypes=[ctypes.c_double]*3;lib.check.restype=ctypes.c_int
            cls.libraries.append(lib)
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
        read=block(SOURCE,'ICDecorationReadEnvelope')
        for token in ('NSThread.isMainThread','ICDBIsOwnProcess()','ICDBUUID(requestID)','ICDBLock(root, NO)','raw.count == 5','[config isEqual:raw[@"configuration"]]','[raw[@"requestID"] isEqual:requestID]','timeIntervalSince1970, 6)','ICDBOwnRoot(NO)','a.st_dev == b.st_dev','a.st_ino == b.st_ino'):
            self.assertIn(token,read)
        self.assertLess(read.index('ICDBOwnRoot(NO)',read.index('NSDictionary *request')),read.index('ICDBUnlock'))
        self.assertNotIn('bootstrap',read)
    def test_source_io_precedes_target_lock_and_generation_checked(self):
        publish=block(SOURCE,'ICDBPublish')
        self.assertLess(publish.index('ICDecorationReadMaterial'),publish.index('ICDBLock('))
        self.assertLess(publish.index('ICReadDecorations()'),publish.index('ICDBLock('))
        self.assertIn('generation == ICDBGeneration',publish)
        self.assertIn('NSString *requestID = ICDBReadRequest',publish)
        self.assertIn('if (requestID &&',publish)
        self.assertNotIn('ICDecorationDecode',publish)
    def test_no_notify_grants_display(self):
        read=block(SOURCE,'ICDecorationReadEnvelope')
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
        for resource in ('Decorations.plist','RecordingStyle.plist','AlbumStyle.plist'):
            self.assertIn(resource,checker)
        self.assertIn('Decoration integration missing in runtime slice',checker)
        self.assertIn('Decoration integration missing in Preferences slice',checker)

    def test_build_and_preferences_connected(self):
        make=(ROOT/'Makefile').read_text();prefs=(ROOT/'prefs/Makefile').read_text()
        for name in ('src/ICDecorationBridge.m','src/ICRecordingDecorations.m','src/ICAlbumDecorations.m','Shared/ICDecorations.m','Shared/ICDecorationMedia.m'):self.assertIn(name,make)
        for name in ('ICDecorationsListController.m','ICDecorationMaterialController.m','../Shared/ICDecorations.m','../Shared/ICDecorationMedia.m'):self.assertIn(name,prefs)
        self.assertIn('ICDecorationsListController',(ROOT/'prefs/Resources/Root.plist').read_text())
if __name__=='__main__':unittest.main(verbosity=2)
