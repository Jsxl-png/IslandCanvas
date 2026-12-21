#!/usr/bin/env python3
"""beta15 decoration library contracts + exact production C readers.

Run normally and with python3 -O. unittest checks survive -O. No device,
package/build, linking, preferences, network or old-test edits. --compile only
produces isolated temporary arm64/arm64e objects with the supplied local SDK.
UIKit, Photos providers, ImageIO and CFPreferences are NOT executed on Linux.
"""
import argparse
import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
P = (ROOT / 'prefs/ICDecorationMaterialController.m').read_text()
S = (ROOT / 'Shared/ICShared.m').read_text()
H = (ROOT / 'Shared/ICShared.h').read_text()
LIMIT = 30 * 1024 * 1024


def part(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


class Contracts(unittest.TestCase):
    def test_list_is_metadata_not_gif_decode(self):
        body = part(P, '- (void)refreshMaterials {', '- (void)refreshSelection {')
        for required in ('ICReadLibrary()', 'ICDMMaterialCandidate(asset)',
                         'visited > 1000', 'self.refreshing', 'self.refreshAgain',
                         'ticket.cancelled', 'generation != owner.generation'):
            self.assertIn(required, body)
        for forbidden in ('ICDecorationDecode(', 'ICDecorationReadMaterial(',
                          'ICAssetThumbnail(', '@"thumbnail":'):
            self.assertNotIn(forbidden, body)

    def test_thumbnail_work_and_storage_are_bounded(self):
        body = part(P, '- (void)requestThumbnail:', '- (void)requestVisibleThumbnails')
        for required in ('ICAssetThumbnail(asset)', 'ICDMListThumbnail(',
                         'self.thumbnailTickets.count >= 16', 'ticket.cancelled',
                         'generation != owner.generation', 'owner.thumbnailTickets[uuid] != ticket',
                         'thumbnailFailures', 'indexPathsForVisibleRows'):
            self.assertIn(required, body)
        for forbidden in ('ICDecorationDecode(', 'ICDecorationReadMaterial('):
            self.assertNotIn(forbidden, body)
        for required in ('self.thumbnails.countLimit = 80',
                         'self.thumbnails.totalCostLimit = 512u * 1024u',
                         'self.thumbnailQueue.maxConcurrentOperationCount = 2',
                         'const size_t side = 40'):
            self.assertIn(required, P)

    def test_preview_is_latest_only_and_no_frame_cache(self):
        body = part(P, '- (void)loadPreview:', '- (void)requestThumbnail:')
        self.assertIn('ICDecorationReadMaterial(uuid)', body)
        self.assertIn('ICDecorationDecode(data)', body)
        self.assertIn('generation != owner.previewGeneration', body)
        self.assertGreaterEqual(body.count('ticket.cancelled'), 4)
        self.assertIn('self.previewQueue.maxConcurrentOperationCount = 1', P)
        self.assertNotIn('NSCache<NSString *, ICDecorationFrames', P)
        settings = part(P, '- (void)refreshSelection {', '- (void)loadPreview:')
        self.assertIn('owner.settingsGeneration', settings)
        self.assertIn('owner.previewID &&', settings)
        self.assertNotIn('ICReadLibrary()', settings)
        self.assertNotIn('ICDecorationDecode(', settings)
        observer = part(P, 'ICDecorationsChangedNotification.UTF8String', 'self.decorationsToken')
        self.assertIn('refreshSelection', observer)
        self.assertNotIn('refreshMaterials', observer)

    def test_exit_memory_and_dealloc_cancel(self):
        for start, end in (('- (void)viewDidDisappear:', '- (void)cancelDisplayWork'),
                           ('- (void)didReceiveMemoryWarning', '- (void)becameActive')):
            self.assertIn('[self cancelDisplayWork]', part(P, start, end))
        cancel = part(P, '- (void)cancelDisplayWork', '- (void)didReceiveMemoryWarning')
        for required in ('self.settingsTicket.cancelled = YES', 'self.previewTicket.cancelled = YES',
                         'self.preview.frames = nil', 'cancelAllOperations',
                         'ticket.cancelled = YES', 'removeAllObjects'):
            self.assertIn(required, cancel)
        self.assertIn('[self.thumbnails removeAllObjects]', P)
        self.assertIn('[_providerProgress cancel]', P)

    def test_independent_selection_and_management(self):
        for required in ('danceKey || [@[@"recordingSelectedID", @"albumSelectedID"] containsObject:selectionKey',
                         'ICWriteDecorations(@{key:uuid}, &error)', 'ICDanceWrite(@{key:uuid}, &error)', '[self writeSelection:@""]',
                         '取消本页选择', '重命名', '删除共享素材？', 'addTextFieldWithConfigurationHandler',
                         'ICRenameAsset(uuid, name, &error)', 'ICDeleteAssetWithCleanup(uuid,'):
            self.assertIn(required, P)
        for required in ('ICClearDecorationSelectionsMatchingAsset(uuid, cleanupError)',
                         'ICDanceClearSelectionMatchingAsset(uuid, &danceCleared, cleanupError)'):
            self.assertIn(required, P)
        for forbidden in ('ICWriteSettings(', '@"enabled":', '@"albumEnabled":',
                          '@"recordingEnabled":', 'ICWriteDecorations(patch,'):
            self.assertNotIn(forbidden, P)
        mutation = part(P, '- (void)changeAsset:', '- (void)finishImport:')
        self.assertIn('if (!saved) owner.pendingError', mutation)
        self.assertIn('BOOL danceCleared = NO;', mutation)
        self.assertIn('if (!ICDanceClearSelectionMatchingAsset(uuid, &danceCleared, cleanupError)) return NO;', mutation)
        self.assertIn('if (!legacyCleared && danceCleared)', mutation)
        self.assertIn('ICDanceRestoreSelectionIfEmpty(uuid, NULL)', mutation)
        self.assertIn('if (!ICClearDecorationSelectionsMatchingAsset)', mutation)

    def test_legacy_delete_keeps_wrapper_and_rollback(self):
        wrapper = part(S, 'BOOL ICDeleteAsset(', 'BOOL ICDeleteAssetWithCleanup(')
        self.assertIn('ICDeleteAssetWithCleanup(assetID, nil, error)', wrapper)
        body = part(S, 'BOOL ICDeleteAssetWithCleanup(', '/* A cancellation ticket')
        for required in ('originalSettings', 'if (cleanup && !cleanup(inner))',
                         'settingsRestored', 'assetRestored', 'close(library); return NO;',
                         'if (ok)', 'ICNotify()'):
            self.assertIn(required, body)
        self.assertLess(body.index('ICRenameExclusive('), body.index('cleanup(inner)'))
        self.assertLess(body.index('cleanup(inner)'), body.index('ICRemoveDirectory('))
        self.assertIn('__attribute__((weak_import))', H)
        self.assertIn('SAME', H)

    def test_conditional_selection_clear_rechecks_under_shared_writer_mutex(self):
        decorations = (ROOT / 'Shared/ICDecorations.m').read_text()
        body = part(decorations, 'BOOL ICClearDecorationSelectionsMatchingAsset(', '\n}')
        for required in ('ICDecorationsCanAccessSource()', 'assetID.length == 36', 'NSUUID',
                         'pthread_mutex_lock(&ICDecorationsMutex)',
                         'ICReadDecorationsLocked()',
                         '@"recordingSelectedID", @"albumSelectedID", @"albumExpandedSelectedID"',
                         '[selected caseInsensitiveCompare:canonical] == NSOrderedSame',
                         'changes[key] = @""', 'restore[key] = selected',
                         'CFPreferencesSetMultiple', 'ICDecorationSynchronize()',
                         'CFNotificationCenterPostNotification'):
            self.assertIn(required, body)
        self.assertLess(body.index('pthread_mutex_lock'), body.index('ICReadDecorationsLocked()'))
        self.assertLess(body.index('ICReadDecorationsLocked()'), body.index('CFPreferencesSetMultiple'))
        self.assertLess(body.index('pthread_mutex_unlock'), body.index('CFNotificationCenterPostNotification'))
        for forbidden in ('ICWriteDecorations(', 'ICDeleteAsset(', 'ICReadLibrary()',
                          '@"enabled"', '@"albumEnabled"', '@"recordingEnabled"'):
            self.assertNotIn(forbidden, body)
        self.assertIn('BOOL ICClearDecorationSelectionsMatchingAsset(', decorations)
        self.assertIn('Weak import keeps callers fail-closed', H)

    def test_file_security_scope_and_coordination(self):
        files = part(P, '- (void)documentPicker:(UIDocumentPickerViewController *)controller',
                     '- (void)picker:(PHPickerViewController *)picker')
        for required in ('startAccessingSecurityScopedResource', 'stopAccessingSecurityScopedResource',
                         'NSFileCoordinator', 'ICDMReadExternal(readURL, &readError)', '@finally'):
            self.assertIn(required, files)
        self.assertLess(files.index('startAccessingSecurityScopedResource'),
                        files.index('dispatch_async(ICDMMaterialQueue()'))
        self.assertIn('initForOpeningContentTypes:@[UTTypeData] asCopy:YES', P)
        reader = part(P, 'static NSData *ICDMReadExternal(', 'static BOOL ICDMWriteBytes')
        self.assertIn('O_NOFOLLOW_ANY', reader)
        self.assertIn('ICDMExternalStat(&st)', reader)
        self.assertNotIn('realpath(', P)

    def test_photo_byte_capability_and_lifetime(self):
        photo = part(P, '- (void)picker:(PHPickerViewController *)picker', '\n@end')
        for required in ('loadDataRepresentationForTypeIdentifier:type',
                         'owner.importProvider = provider', 'owner.providerProgress =',
                         'data.length <= 30u * 1024u * 1024u',
                         'NSData *snapshot = [representation copy]', 'ticket.cancelled'):
            self.assertIn(required, photo)
        self.assertLess(photo.index('UTTypeGIF.identifier'), photo.index('UTTypePNG.identifier'))
        for required in ('conformsToType:UTTypeImage', 'provider.registeredTypeIdentifiers', 'BOOL requireGIF'):
            self.assertIn(required, photo)
        for forbidden in ('loadObjectOfClass', 'loadFileRepresentationForTypeIdentifier',
                          'loadInPlaceFileRepresentation', 'PHPhotoLibrary', 'requestAuthorization'):
            self.assertNotIn(forbidden, photo)

    def test_photo_conversion_cannot_flatten_gif_or_apng(self):
        convert = (ROOT/'prefs/ICImageImport.h').read_text()
        for required in ('if (requireGIF && !gif)', 'CGImageSourceGetCount(src)',
                         'animated && !(gif || png || webp)', 'CGImageSourceGetCount(check) == outCount',
                         'CGImageDestinationCreateWithDataConsumer', '!sink.failed',
                         'CGDataConsumerRelease(consumer)', 'kCGImagePropertyGIFDelayTime'):
            self.assertIn(required, convert)
        self.assertNotIn('NSTemporaryDirectory()',P)
        self.assertIn('ICDMPhysicalPath(ICRootDirectory())',P)
        importer = part(P, 'static NSDictionary *ICDMImportData(', 'static BOOL ICDMMaterialCandidate(')
        self.assertLess(importer.index('ICDecorationDecode(data)'), importer.index('ICImportAsset('))
        for required in ('O_NOFOLLOW_ANY', '0700', '0600', 'O_EXCL',
                         'unlinkat(directory, "material", 0)', 'AT_REMOVEDIR'):
            self.assertIn(required, importer)


class ProductionReader(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-dml-c-')
        cls.addClassCleanup(cls.temp.cleanup)
        cls.directory = Path(cls.temp.name)
        helper = part(P, '// BEGIN PORTABLE DECORATION EXTERNAL READER\n',
                      '// END PORTABLE DECORATION EXTERNAL READER')
        cls.libraries = []
        prefix = '''#define _GNU_SOURCE
#include <stdint.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
static int mode, injected;
static ssize_t testRead(int fd, void *buffer, size_t size) {
    if (mode == 1 && !injected++) { errno = EINTR; return -1; }
    if (mode == 2) { errno = EIO; return -1; }
    if (mode == 3) return 0;
    if (mode == 1 && size > 3) size = 3;
    ssize_t n = read(fd, buffer, size);
    if (mode == 4 && n > 0 && !injected++) {
        struct stat st;
        if (!fstat(fd, &st)) {
            struct timespec times[2] = {st.st_atim, st.st_mtim};
            times[1].tv_sec += 3;
            if (futimens(fd, times)) return -1;
        }
    }
    return n;
}
#define read testRead
'''
        wrapper = '''
#undef read
size_t room(size_t n, size_t k) { return ICDMByteRoom(n, k); }
int statOK(int regular, unsigned links, unsigned owner, long long size) {
    struct stat st = {0}; st.st_mode = regular ? S_IFREG : S_IFDIR;
    st.st_nlink = links; st.st_uid = owner; st.st_size = size;
    return ICDMExternalStat(&st);
}
long long readFile(const char *path, int testMode) {
    mode = testMode; injected = 0;
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    size_t length = 0; void *bytes = ICDMReadExternalFD(fd, &length);
    close(fd); if (!bytes) return -1; free(bytes); return (long long)length;
}
'''
        source = cls.directory / 'reader.c'
        source.write_text(prefix + helper + wrapper)
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('C compiler required; no production reader tests were run')
        for optimization in ('-O0', '-O2'):
            library = cls.directory / ('reader' + optimization + '.so')
            subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror', optimization,
                            '-shared', '-fPIC', str(source), '-o', str(library)], check=True)
            lib = ctypes.CDLL(str(library))
            lib.room.argtypes = [ctypes.c_size_t, ctypes.c_size_t]
            lib.room.restype = ctypes.c_size_t
            lib.statOK.argtypes = [ctypes.c_int, ctypes.c_uint, ctypes.c_uint, ctypes.c_longlong]
            lib.readFile.argtypes = [ctypes.c_char_p, ctypes.c_int]
            lib.readFile.restype = ctypes.c_longlong
            cls.libraries.append(lib)

    def test_sink_size_overflow_and_limit(self):
        for lib in self.libraries:
            for n, k, expected in ((0, LIMIT, 1), (LIMIT, 0, 1), (LIMIT, 1, 0),
                                    (LIMIT + 1, 0, 0), (LIMIT - 3, 4, 0),
                                    (LIMIT - 3, 3, 1), (0, ctypes.c_size_t(-1).value, 0)):
                self.assertEqual(lib.room(n, k), expected)

    def test_owner_links_regular_and_size_are_not_weakened(self):
        owner = os.geteuid()
        for lib in self.libraries:
            for regular, links, uid, size, expected in (
                (1, 1, owner, LIMIT, 1), (1, 1, owner, 1, 1),
                (0, 1, owner, 2, 0), (1, 2, owner, 2, 0),
                (1, 0, owner, 2, 0), (1, 1, owner + 1, 2, 0),
                (1, 1, owner, 0, 0), (1, 1, owner, -1, 0),
                (1, 1, owner, LIMIT + 1, 0)):
                self.assertEqual(lib.statOK(regular, links, uid, size), expected)

    def test_real_reads_eintr_io_short_and_mutation(self):
        path = self.directory / 'regular'
        for lib in self.libraries:
            for mode, expected in ((0, 180), (1, 180), (2, -1), (3, -1), (4, -1)):
                path.write_bytes(b'byte-snapshot-1234' * 10)
                self.assertEqual(lib.readFile(os.fsencode(path), mode), expected)

    def test_real_hardlink_symlink_fifo_empty_and_large(self):
        with tempfile.TemporaryDirectory(prefix='ic-dml-inputs-') as directory:
            directory = Path(directory)
            path = directory / 'file'
            for lib in self.libraries:
                path.write_bytes(b'private')
                hard = directory / 'hard'; os.link(path, hard)
                self.assertEqual(lib.readFile(os.fsencode(path), 0), -1); hard.unlink()
                link = directory / 'link'; link.symlink_to(path)
                self.assertEqual(lib.readFile(os.fsencode(link), 0), -1); link.unlink()
                fifo = directory / 'fifo'; os.mkfifo(fifo)
                self.assertEqual(lib.readFile(os.fsencode(fifo), 0), -1); fifo.unlink()
                self.assertEqual(lib.readFile(os.fsencode(directory), 0), -1)
                for size, expected in ((0, -1), (LIMIT + 1, -1), (LIMIT, LIMIT)):
                    with path.open('wb') as file:
                        file.truncate(size)
                    self.assertEqual(lib.readFile(os.fsencode(path), 0), expected)


def compile_objects(sdk, vendor):
    with tempfile.TemporaryDirectory(prefix='ic-dml-objects-') as directory:
        for architecture in ('arm64', 'arm64e'):
            for name in ('prefs/ICDecorationMaterialController.m', 'Shared/ICShared.m', 'Shared/ICDecorations.m'):
                output = Path(directory) / (Path(name).stem + '.' + architecture + '.o')
                subprocess.run(['clang', '-target', architecture + '-apple-ios14.0',
                                '-isysroot', str(sdk), '-I' + str(vendor), '-I' + str(ROOT / 'Shared'),
                                '-Wall', '-Wextra', '-Werror', '-fobjc-arc', '-fblocks',
                                '-Wno-deprecated-declarations', '-Wno-nullability-completeness',
                                '-c', str(ROOT / name), '-o', str(output)], check=True)
                print('OBJECT OK:', architecture, name, flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compile', action='store_true')
    parser.add_argument('--sdk', type=Path, default=Path('/tmp/lbbuild2/theos/sdks/iPhoneOS16.5.sdk'))
    parser.add_argument('--vendor', type=Path, default=Path('/tmp/lbbuild2/theos/vendor/include'))
    args = parser.parse_args()
    if args.compile:
        compile_objects(args.sdk, args.vendor)
    unittest.main(argv=[sys.argv[0]], verbosity=2)
