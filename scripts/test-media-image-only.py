#!/usr/bin/env python3
"""Image-only import/runtime contracts and exact production C signature gate.

Run with python3 and python3 -O. Compiles extracted production helpers at -O0
and -O2. Real encoded PNG/GIF fixtures and video-container bytes exercise the
magic gate; this does NOT execute ImageIO, UIKit, PHPicker, or device runtime.
Use test-decoration-media.py for real FD-reader and decode-budget C tests.
"""
import base64
import ctypes
import pathlib
import re
import shutil
import struct
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SHARED = (ROOT / 'Shared/ICShared.m').read_text()
PREFS = (ROOT / 'prefs/ICLibraryController.m').read_text()
DM = (ROOT / 'Shared/ICDecorationMedia.m').read_text()
DMP = (ROOT / 'prefs/ICDecorationMaterialController.m').read_text()
LIMIT = 30 * 1024 * 1024


def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class ImageOnlyContracts(unittest.TestCase):
    def test_manifest_closed_set_and_historical_video_fail_closed(self):
        names = section(SHARED, 'static NSString *ICFileKind(', 'static BOOL ICImageAssetManifest(')
        self.assertEqual(set(re.findall(r'@"(media\.[a-z]+)"', names)),
                         {'media.jpg', 'media.png', 'media.heic', 'media.heif',
                          'media.tif', 'media.bmp', 'media.webp', 'media.gif'})
        self.assertNotIn('@"video"', names)
        manifest = section(SHARED, 'static BOOL ICImageAssetManifest(', 'static NSDictionary *ICMetadataAt(')
        self.assertIn('[kind isEqual:asset[@"kind"]]', manifest)
        self.assertIn('(!asset[@"type"] || [kind isEqual:asset[@"type"]])', manifest)
        metadata = section(SHARED, 'static NSDictionary *ICMetadataAt(', 'static NSDictionary *ICAssetLocked(')
        self.assertIn('ICImageAssetManifest(raw)', metadata)
        self.assertIn('ICFileStat(dir, raw[@"filename"], ICMaxFileBytes', metadata)
        self.assertNotIn('unlink', metadata)  # Historical files are NOT deleted.
        for start, end in [('NSArray<NSDictionary *> *ICReadLibrary(', 'NSDictionary *ICSelectedAsset('),
                           ('NSDictionary *ICSelectedAsset(', 'NSDictionary *ICSelectedExpandedAsset('),
                           ('NSDictionary *ICSelectedExpandedAsset(', 'NSString *ICAssetPath(')]:
            body = section(SHARED, start, end)
            self.assertRegex(body, r'ICMetadataAt\(|ICAssetLocked\(')

    def test_import_and_runtime_both_validate_bytes_type_and_static_count(self):
        importer = section(SHARED, 'NSDictionary *ICImportAsset(', 'BOOL ICRenameAsset(')
        load = section(SHARED, '- (void)loadAsset:', '- (void)tick:')
        for body in (importer, load):
            self.assertIn('ICMediaEncodedType(data.bytes, data.length)', body)
            self.assertIn('ICImageSignatureMatches(data, description[@"filename"])', body)
            self.assertIn('ICImageDescription(source,', body)
        self.assertIn('ICImageAssetManifest(asset) ? ICUUID(asset[@"id"]) : nil', load)
        self.assertIn('[description[@"filename"] isEqual:stored[@"filename"]]', load)
        self.assertIn('if (!gif && count != 1)', SHARED)
        self.assertIn('(!gif && count != 1)', DM)
        self.assertIn('ICDMEncodedCanvas(snapshot.bytes, snapshot.length, &canvas)', DM)
        for forbidden in ('AVURLAsset', 'AVPlayer', 'AVQueuePlayer', 'AVAssetImageGenerator',
                          'ICVideoAsset', 'ICVideoReadyContext', 'videoLayer', 'source.mov'):
            self.assertNotIn(forbidden, SHARED)

    def test_main_and_shared_decoration_selections_do_not_alias(self):
        expanded = (ROOT/'src/ICExpandedBridge.m').read_text()
        decorations = (ROOT/'src/ICDecorationBridge.m').read_text()
        selection = section(PREFS, 'static NSString *ICSelectionKey(', 'static NSString *ICScopeName(')
        self.assertIn('expandedSelection ? @"expandedSelectedID" : @"selectedID"', selection)
        self.assertIn('ICWriteSettings(@{selectionKey:assetID}', PREFS)
        self.assertIn('BOOL rightKey = [selectionKey isEqualToString:@"recordingRightSelectedID"];', DMP)
        self.assertIn('BOOL compactKey = rightKey || [@[@"recordingSelectedID", @"albumSelectedID"] containsObject:selectionKey];', DMP)
        self.assertIn('albumExpandedSelectedID', DMP)
        self.assertIn('BOOL expandedAlbum = [self.selectionKey isEqualToString:@"albumExpandedSelectedID"]', DMP)
        write = section(DMP, '- (void)writeSelection:', '- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:')
        self.assertIn('ICRightWrite(@{key:uuid}', write)
        self.assertIn('ICRightRead()', DMP)
        self.assertNotIn('ICWriteSettings(', DMP)
        self.assertNotIn('ICWriteDecorations(', PREFS)
        self.assertIn('config[@"albumSelectedID"]', decorations)
        self.assertIn('config[@"albumExpandedSelectedID"]', decorations)
        self.assertIn('expandedMaterial', decorations)
        self.assertNotIn('@"recordingSelectedID"', decorations)
        self.assertNotIn('ICSelectedAsset(', decorations)
        self.assertNotIn('ICSelectedExpandedAsset(', decorations)
        projection = section(expanded, 'static NSDictionary *ICBSettings(', 'static NSDictionary *ICBKinds(')
        for unrelated in ('@"selectedID"', '@"recordingSelectedID"', '@"albumSelectedID"', '@"albumExpandedSelectedID"'):
            self.assertNotIn(unrelated, projection)
        self.assertIn('@"com.jsxl.islandcanvas.expanded"', expanded)
        self.assertIn('@"com.jsxl.islandcanvas.decorations"', decorations)
        # Selection updates validate each main-library key, never cross-fill one from another.
        write_main = section(SHARED, 'BOOL ICWriteSettings(', 'NSArray<NSDictionary *> *ICReadLibrary(')
        self.assertIn('!ICAssetLocked(root, selected)', write_main)
        self.assertIn('!ICAssetLocked(root, expandedSelected)', write_main)

    def test_picker_and_user_visible_limit(self):
        self.assertIn('configuration.filter = PHPickerFilter.imagesFilter;', PREFS)
        self.assertIn('initForOpeningContentTypes:@[UTTypeData]', PREFS)
        for forbidden in ('UTTypeMovie', 'UTTypeVideo', 'videosFilter', 'AVFoundation'):
            self.assertNotIn(forbidden, PREFS)
        for source in (PREFS, DMP):
            self.assertIn('30MB', source)
            self.assertIn('31457280字节', source)
            self.assertNotIn('100 MiB', source)
            self.assertNotIn('8 MiB', source)
        self.assertIn('const uint64_t limit = 30ull * 1024ull * 1024ull;', PREFS)
        self.assertIn('#define IC_DM_BYTES (30u * 1024u * 1024u)', DM)
        self.assertIn('st->st_size <= 30u * 1024u * 1024u', DMP)
        for token in ('IC_DM_PIXELS (32ull', 'IC_DM_RGBA (32ull', 'IC_DM_FRAMES 160u',
                      'IC_DM_SIDE 4096u', 'ICDMAccumulate(pixels, canvas, &totalPixels)'):
            self.assertIn(token, DM)
        self.assertIn('30 MiB', DMP)
        self.assertIn('不支持视频', DMP)


class ProductionSignatureGate(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('C compiler is required')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-image-only-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = pathlib.Path(cls.temp.name)
        helper = section(SHARED, '// BEGIN PORTABLE IMAGE-ONLY MEDIA HELPERS\n',
                         '// END PORTABLE IMAGE-ONLY MEDIA HELPERS')
        constant = re.search(r'static const NSUInteger ICMaxFileBytes = [^;]+;', SHARED).group()
        source = directory / 'production.c'
        source.write_text('#include <stdint.h>\n#include <stddef.h>\n#include <string.h>\n'
                          'typedef size_t NSUInteger;\n' + constant + '\n' + helper +
                          '\nint gate(const unsigned char *b, size_t n) { return ICMediaEncodedType(b,n); }\n'
                          'int sizeAllowed(uint64_t n) { return ICMediaBytesAllowed(n); }\n')
        cls.libraries = []
        for optimization in ('-O0', '-O2'):
            library = directory / (optimization + '.so')
            subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror', optimization,
                            '-shared', '-fPIC', str(source), '-o', str(library)], check=True)
            lib = ctypes.CDLL(str(library))
            lib.gate.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
            lib.gate.restype = ctypes.c_int
            lib.sizeAllowed.argtypes = [ctypes.c_uint64]
            lib.sizeAllowed.restype = ctypes.c_int
            cls.libraries.append(lib)

    def test_size_limit_exact_boundary(self):
        for lib in self.libraries:
            for size, expected in ((0, 0), (1, 1), (8*1024*1024+1, 1), (LIMIT-1, 1),
                                   (LIMIT, 1), (LIMIT+1, 0), (100*1024*1024, 0), (2**64-1, 0)):
                self.assertEqual(lib.sizeAllowed(size), expected)
            png = b'\x89PNG\r\n\x1a\n'
            # The signature gate reads only the header; the byte length is independently bounded.
            self.assertEqual(lib.gate(png, LIMIT), 2)
            self.assertEqual(lib.gate(png, LIMIT + 1), 0)

    def test_actual_encoded_png_gif_fixtures_and_existing_format_headers(self):
        fixtures = [
            (base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII='), 2),
            (base64.b64decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'), 3),
            (b'\xff\xd8\xff\xe0\x00\x10JFIF\x00', 1),
            (b'II\x2a\x00\x08\x00\x00\x00', 6),
            (b'MM\x00\x2a\x00\x00\x00\x08', 6),
            (b'BM' + b'\x00'*24, 7),
            (b'RIFF' + struct.pack('<I', 16) + b'WEBPVP8 ' + b'\x00'*8, 8),
            (struct.pack('>I', 20) + b'ftypheic' + b'\x00'*4 + b'mif1', 4),
            (struct.pack('>I', 16) + b'ftypmif1' + b'\x00'*4, 5),
        ]
        for lib in self.libraries:
            for data, expected in fixtures:
                self.assertEqual(lib.gate(data, len(data)), expected)
            self.assertEqual(lib.gate(None, 10), 0)
            self.assertEqual(lib.gate(b'', 0), 0)
            self.assertEqual(lib.gate(b'\x89PNG\r\n\x1a', 7), 0)

    def test_video_headers_rejected_even_when_filename_is_image(self):
        videos = [struct.pack('>I', 24) + b'ftypisom' + b'\x00'*4 + b'isommp42',
                  struct.pack('>I', 20) + b'ftypqt  ' + b'\x00'*4 + b'qt  ',
                  b'\x00\x00\x00\x14moov' + b'\x00'*12,
                  b'RIFF' + b'\x00'*4 + b'AVI ' + b'\x00'*20,
                  b'\x1a\x45\xdf\xa3' + b'webm' + b'\x00'*24,
                  b'\x00\x00\x01\xba' + b'\x00'*24,
                  struct.pack('>I', 15) + b'ftypheic' + b'\x00'*4,
                  struct.pack('>I', 4096) + b'ftypheic' + b'\x00'*4]
        for lib in self.libraries:
            for extension in ('.mp4', '.mov', '.png', '.jpg', '.gif', '.webp'):
                for data in videos:
                    with self.subTest(renamed_as=extension, header=data[:12]):
                        self.assertEqual(lib.gate(data, len(data)), 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
