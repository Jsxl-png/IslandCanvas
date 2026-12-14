#!/usr/bin/env python3
"""Thumbnail recovery: exact production reader C + ObjC source contracts.

No UIKit/ImageIO decoder is executed on Linux. The C tests execute extracted
production helpers at -O0/-O2 with strict warnings, including mid-read mutation.
Run normally and with python3 -O; no repository fixtures/build outputs are made.
"""
import ctypes
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'Shared/ICShared.m').read_text()
LIMIT = 30 * 1024 * 1024


def part(start, end):
    return SOURCE.split(start, 1)[1].split(end, 1)[0]


class RecoveryContracts(unittest.TestCase):
    def test_cache_hit_does_not_read_original(self):
        body = part('UIImage *ICAssetThumbnail(', '\nstatic NSString *ICImageFilename(CGImageSourceRef source) {')
        hit = body.index('image = ICThumbnailDecodeData(data, nil);')
        read = body.index('ICThumbnailReadFD(input, &originalStat, &length)')
        self.assertLess(hit, read)
        self.assertIn('return image;', body[hit:read])
        self.assertNotIn('ICDataAt(dir, stored[@"filename"]', body)
        self.assertNotIn('mmap(', body)
        self.assertNotIn('if (!data)', body)  # decode failure, not NSData presence, gates recovery
        self.assertIn('ICThumbnailDecodeData(original, stored)', body)

    def test_recovery_keeps_manifest_security_and_final_identity(self):
        body = part('UIImage *ICAssetThumbnail(', '\nstatic NSString *ICImageFilename(CGImageSourceRef source) {')
        self.assertIn('ICUUID(asset[@"id"])', body)
        self.assertGreaterEqual(body.count('isEqualToDictionary:stored'), 2)
        self.assertIn('O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC', body)
        self.assertIn('O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK', body)
        self.assertIn('ICFileStat(dir, stored[@"filename"], ICMaxFileBytes, &originalStat', body)
        self.assertIn('ICThumbnailSameFile(&originalStat, &after)', body)
        self.assertIn('return current ? image : nil;', body)
        self.assertIn('if (current) [cache setObject:image', body)
        for forbidden in ('ICAtomic', 'UIImagePNGRepresentation', 'unlink', 'renameat', 'ICNotify'):
            self.assertNotIn(forbidden, body)

    def test_all_decoding_is_outside_store_blocks(self):
        body = part('UIImage *ICAssetThumbnail(', '\nstatic NSString *ICImageFilename(CGImageSourceRef source) {')
        blocks = re.findall(r'ICWithStore\(\^BOOL.*?\}, NULL\);', body, re.S)
        self.assertEqual(len(blocks), 3)
        for block in blocks:
            self.assertNotIn('ICThumbnailDecodeData(', block)
            self.assertNotIn('CGImageSource', block)
            self.assertNotIn('ICThumbnailReadFD(', block)

    def test_decoding_retains_signature_type_count_status_and_dimensions(self):
        body = part('static UIImage *ICThumbnailDecodeData(', '\nUIImage *ICAssetThumbnail(')
        for token in ('ICImageFilename(source)', 'ICImageSignatureMatches(data, filename)',
                      'count > 0 && count <= ICMaxGIFFrames', '(gif || count == 1)',
                      'CGImageSourceGetStatus(source) == kCGImageStatusComplete',
                      'CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete',
                      'ICDimensions(', 'ICDecodeThumbnail(source, 0)', '@"media.png"'):
            self.assertIn(token, body)
        self.assertNotIn('ICImageDescription(', body)  # recovery decodes frame zero only
        for token in ('ICMaxFileBytes = 30u * 1024u * 1024u',
                      'ICMaxThumbnailBytes = 512u * 1024u', 'ICMaxGIFFrames = 1000',
                      'ICThumbnailPixels = 192', 'gif ? 4096 : 16384',
                      'gif ? 16777216 : 40000000'):
            self.assertIn(token, SOURCE)


PRELUDE = r'''
#define _GNU_SOURCE
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
static const size_t ICMaxFileBytes = 30u * 1024u * 1024u;
static int mutation, mutationFD, fired;
static ssize_t injected_read(int fd, void *buffer, size_t count) {
    ssize_t n = read(fd, buffer, mutation && count > 8 ? 8 : count);
    if (n > 0 && mutation && !fired++) {
        struct stat st;
        if (fstat(mutationFD, &st)) abort();
        if (mutation == 1 && ftruncate(mutationFD, 1)) abort();
        if (mutation == 2 && pwrite(mutationFD, "x", 1, st.st_size) != 1) abort();
        if (mutation == 3 && fchmod(mutationFD, 0400)) abort();
        if (mutation == 4) {
            struct timespec times[2] = {st.st_atim, st.st_mtim};
            times[1].tv_sec += 1;
            if (futimens(mutationFD, times)) abort();
        }
    }
    return n;
}
#define read injected_read
'''
WRAPPER = r'''
#undef read
int allowed_size(uint64_t size) {
    struct stat st = {0}; st.st_mode = S_IFREG | 0600;
    st.st_nlink = 1; st.st_size = (off_t)size;
    return ICThumbnailStatAllowed(&st);
}
long read_path(const char *path, const char *replacement, int action) {
    struct stat expected;
    if (lstat(path, &expected)) return -1;
    if (replacement && rename(replacement, path)) return -1;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return -1;
    mutation = action; fired = 0;
    mutationFD = action ? open(path, O_WRONLY | O_CLOEXEC | O_NONBLOCK) : -1;
    size_t n = 0; void *bytes = ICThumbnailReadFD(fd, &expected, &n);
    close(fd); if (mutationFD >= 0) close(mutationFD);
    if (!bytes) return -1;
    free(bytes); return (long)n;
}
int changed_field(int field) {
    struct stat a = {0}, b = {0};
    if (field == 0) b.st_dev = 1;
    if (field == 1) b.st_ino = 1;
    if (field == 2) b.st_size = 1;
    if (field == 3) b.st_mode = 1;
    if (field == 4) b.st_uid = 1;
    if (field == 5) b.st_gid = 1;
    if (field == 6) b.st_nlink = 1;
    if (field == 7) b.st_mtim.tv_nsec = 1;
    if (field == 8) b.st_ctim.tv_nsec = 1;
    return ICThumbnailSameFile(&a, &b);
}
'''


class ProductionReader(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('C compiler required for production reader tests')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-thumbnail-recovery-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = Path(cls.temp.name)
        helper = part('// BEGIN PORTABLE THUMBNAIL RECOVERY READER\n',
                      '// END PORTABLE THUMBNAIL RECOVERY READER')
        source = directory / 'reader.c'
        source.write_text(PRELUDE + helper + WRAPPER)
        cls.libraries = []
        for optimization in ('-O0', '-O2'):
            output = directory / (optimization + '.so')
            subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror', optimization,
                            '-shared', '-fPIC', str(source), '-o', str(output)], check=True)
            lib = ctypes.CDLL(str(output))
            lib.read_path.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
            lib.read_path.restype = ctypes.c_long
            lib.allowed_size.argtypes = [ctypes.c_uint64]
            lib.changed_field.argtypes = [ctypes.c_int]
            cls.libraries.append(lib)

    def test_exact_byte_boundaries(self):
        for lib in self.libraries:
            for size, expected in ((0, 0), (1, 1), (LIMIT - 1, 1), (LIMIT, 1),
                                   (LIMIT + 1, 0), (2**63 - 1, 0)):
                self.assertEqual(lib.allowed_size(size), expected)

    def test_reader_accepts_bounded_files_and_rejects_empty_oversized(self):
        for lib in self.libraries:
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / 'original'
                for size in (0, 1, 65, LIMIT, LIMIT + 1):
                    with path.open('wb') as stream:
                        stream.truncate(size)
                    self.assertEqual(lib.read_path(os.fsencode(path), None, 0), size if 0 < size <= LIMIT else -1)

    def test_symlink_hardlink_fifo_and_directory_rejected(self):
        for lib in self.libraries:
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                target = root / 'target'; target.write_bytes(b'valid bytes')
                link = root / 'symlink'; link.symlink_to(target)
                self.assertEqual(lib.read_path(os.fsencode(link), None, 0), -1)
                hard = root / 'hard'; os.link(target, hard)
                self.assertEqual(lib.read_path(os.fsencode(hard), None, 0), -1)
                fifo = root / 'fifo'; os.mkfifo(fifo)
                self.assertEqual(lib.read_path(os.fsencode(fifo), None, 0), -1)
                self.assertEqual(lib.read_path(os.fsencode(root), None, 0), -1)

    def test_same_size_replacement_between_pin_and_open_rejected(self):
        for lib in self.libraries:
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / 'original'; path.write_bytes(b'a' * 64)
                replacement = Path(directory) / 'replacement'; replacement.write_bytes(b'b' * 64)
                self.assertEqual(lib.read_path(os.fsencode(path), os.fsencode(replacement), 0), -1)

    def test_mid_read_truncate_growth_mode_and_mtime_changes_rejected(self):
        for lib in self.libraries:
            for mutation in (1, 2, 3, 4):
                with tempfile.TemporaryDirectory() as directory:
                    path = Path(directory) / 'original'; path.write_bytes(b'a' * 64)
                    self.assertEqual(lib.read_path(os.fsencode(path), None, mutation), -1)

    def test_identity_recheck_covers_inode_size_permissions_owner_links_times(self):
        for lib in self.libraries:
            self.assertEqual(lib.changed_field(-1), 1)
            for field in range(9):
                self.assertEqual(lib.changed_field(field), 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
