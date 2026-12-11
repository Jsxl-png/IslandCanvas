#!/usr/bin/env python3
"""Shared beta10 root/read contracts + extracted C filesystem control flow.

Executes the production C path opener and ICWithStore's dispatch body with only
ObjC/error/queue adapters. The Linux test-only O_NOFOLLOW_ANY adapter walks local
temporary directories; production uses ONE Darwin fullpath open, never this walk.
This does NOT run Objective-C, dispatch scheduling, Darwin O_NOFOLLOW_ANY, sandbox,
entitlements, device/container APIs or Bridge publication/identity checks.
Run python3 [-O] scripts/test-expanded-root-shared.py; no Python assert statements.
"""
import ctypes
import errno
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'Shared/ICShared.m').read_text()
HEADER = (ROOT / 'Shared/ICShared.h').read_text()


def function(signature):
    start = SOURCE.index(signature)
    return SOURCE[start:SOURCE.index('\n}', start) + 2]


STORE = function('static BOOL ICWithStore(')
REMOTE, COMPACT = STORE.split('        if (ICRemoteStore) {', 1)[1].split('        } else {', 1)
COMPACT = COMPACT.split('\n        }\n        struct stat st;', 1)[0]


class SourceContracts(unittest.TestCase):
    def test_pure_snapshot_and_remote_legacy_getter(self):
        self.assertIn('FOUNDATION_EXPORT NSString *ICRootDirectoryPath(void);', HEADER)
        self.assertEqual(function('NSString *ICRootDirectoryPath('),
                         'NSString *ICRootDirectoryPath(void) {\n    return [ICRoot copy];\n}')
        self.assertEqual(function('NSString *ICRootDirectory('),
                         'NSString *ICRootDirectory(void) {\n'
                         '    if (!ICRemoteStore)\n'
                         '        ICWithStore(^BOOL(int root, NSError **error) { (void)root; (void)error; return YES; }, NULL);\n'
                         '    return ICRootDirectoryPath();\n}')
        self.assertEqual(re.findall(r'ICRemoteStore\s*=\s*(YES|NO)', SOURCE), ['NO', 'YES'])
        setter = function('BOOL ICUseExpandedRemoteStore(')
        self.assertIn('ICRemoteStore = YES;', setter)
        self.assertIn('com.jsxl.islandcanvas.expanded"] copy]', setter)
        self.assertNotRegex(setter, r'\b(?:open|mkdir|flock|ICWithStore)\s*\(')

    def test_remote_read_opens_existing_readonly_lock_and_serializes(self):
        self.assertIn('root = ICOpenRemoteRoot(&failure);', REMOTE)
        self.assertIn('openat(root, ".lock", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)', REMOTE)
        self.assertNotRegex(REMOTE, r'mkdir|O_CREAT|O_RDWR|O_WRONLY|ICRootDirectory\(')
        self.assertIn('!S_ISREG(st.st_mode) || (ICRemoteStore && st.st_nlink != 1)', STORE)
        self.assertIn('DISPATCH_QUEUE_SERIAL', STORE)
        self.assertIn('dispatch_sync(queue, ^{', STORE)
        positions = [STORE.index(s) for s in ('fstat(lock, &st)', 'flock(lock, LOCK_EX)',
                    'success = body(root, &failure)', 'flock(lock, LOCK_UN)', 'close(lock); close(root);\n    });')]
        self.assertEqual(positions, sorted(positions))
        for name in ('NSDictionary *ICReadSettings(', 'NSArray<NSDictionary *> *ICReadLibrary(',
                     'NSDictionary *ICSelectedAsset(', 'NSDictionary *ICSelectedExpandedAsset('):
            self.assertIn('ICWithStore(', function(name))

    def test_compact_branch_and_common_lock_control_flow_match_baseline(self):
        # Reverse ONLY the new remote branch/condition, then compare the exact
        # beta9/baseline15c89c2 ICWithStore body; compact mkdir/open/flock is unchanged.
        old_branch = '\n'.join(line[4:] for line in COMPACT.lstrip('\n').splitlines())
        old_branch = old_branch.replace('        root = open(', '        int root = open(')
        old_branch = old_branch.replace('        lock = openat(', '        int lock = openat(')
        start = STORE.index('        int root;')
        end = STORE.index('        struct stat st;', start)
        old = STORE[:start] + old_branch + '\n' + STORE[end:]
        old = old.replace(' || (ICRemoteStore && st.st_nlink != 1)', '')
        self.assertEqual(hashlib.sha256(old.encode()).hexdigest(),
                         '502f4a1b6d7976b5103652a904cce7ba519a89eb2bf0990f035ddee6f684137f')

    def test_remote_root_is_single_fullpath_nofollow_no_unsafe_fallback(self):
        opener = function('static int ICOpenRemoteRootPath(')
        self.assertIn('O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NOFOLLOW_ANY | O_CLOEXEC', opener)
        self.assertEqual(len(re.findall(r'\bopen\(', opener)), 1)
        self.assertNotRegex(opener, r'openat\(|realpath\(|O_CREAT|O_RDWR|O_WRONLY')
        self.assertIn('#if defined(O_NOFOLLOW_ANY)', opener)
        self.assertIn('errno = ENOTSUP; return -1;', opener)
        self.assertIn('fstat(fd, &st)', opener)
        self.assertIn('!S_ISDIR(st.st_mode)', opener)
        wrapper = function('static int ICOpenRemoteRoot(')
        self.assertIn('@available(iOS 15.0, *)', wrapper)
        self.assertIn('ICRootDirectoryPath()', wrapper)
        self.assertIn('lengthOfBytesUsingEncoding:NSUTF8StringEncoding', wrapper)
        self.assertNotIn('ICRootDirectory()', wrapper)


C_ADAPTER = r'''
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef HAVE_ANY
#define O_NOFOLLOW_ANY 0x20000000
#else
#undef O_NOFOLLOW_ANY
#endif
typedef void NSError;
static const char *test_root, *swap_backup, *swap_replacement;
static int ICRemoteStore, success, error_value, calls_open, calls_mkdir;
static int calls_lock, calls_unlock, lock_flags, callback_count, callback_locked;
static int unsupported;
static char last_path[PATH_MAX], marker[32];
static unsigned long long root_dev, root_ino;
static NSError *failure;

/* TEST ONLY: Linux has no Darwin ANY. Walk local fixtures to supply rejection
 * behavior to the extracted code. This is not a Darwin/sandbox implementation. */
static int local_nofollow(const char *path) {
    char copy[PATH_MAX];
    if (strlen(path) >= sizeof(copy)) { errno = ENAMETOOLONG; return -1; }
    strcpy(copy, path);
    int dir = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir < 0) return -1;
    char *save = NULL;
    for (char *p = strtok_r(copy, "/", &save); p; p = strtok_r(NULL, "/", &save)) {
        int next = openat(dir, p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        int saved = errno;
        close(dir);
        if (next < 0) { errno = saved; return -1; }
        dir = next;
    }
    return dir;
}
static int probe_open(const char *path, int flags) {
    calls_open++;
    snprintf(last_path, sizeof(last_path), "%s", path);
    int fd;
#ifdef HAVE_ANY
    if (flags & O_NOFOLLOW_ANY) {
        if (unsupported) { errno = EINVAL; return -1; }
        fd = local_nofollow(path);
    } else
#endif
        fd = open(path, flags);
    if (fd >= 0 && swap_backup && swap_replacement) {
        if (rename(path, swap_backup) || symlink(swap_replacement, path)) {
            int saved = errno; close(fd); errno = saved; return -1;
        }
    }
    return fd;
}
static int probe_openat(int dir, const char *name, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) {
        va_list args; va_start(args, flags); mode = (mode_t)va_arg(args, int); va_end(args);
    }
    if (!strcmp(name, ".lock")) lock_flags = flags;
    return openat(dir, name, flags, mode);
}
static int probe_mkdir(const char *path, mode_t mode) {
    calls_mkdir++; return mkdir(path, mode);
}
static int probe_flock(int fd, int op) {
    if (op == LOCK_EX) calls_lock++;
    if (op == LOCK_UN) calls_unlock++;
    return flock(fd, op);
}
static int ICPosixFail(NSError **e, const char *s) { (void)e; (void)s; return 0; }
static int ICFail(NSError **e, int c, const char *s) { (void)e; (void)c; (void)s; errno = EINVAL; return 0; }
static int body(int root, NSError **e) {
    (void)e; callback_count++;
    struct stat st;
    if (fstat(root, &st)) return 0;
    root_dev = (unsigned long long)st.st_dev; root_ino = (unsigned long long)st.st_ino;
    int lock = openat(root, ".lock", O_RDONLY | O_NOFOLLOW);
    if (lock >= 0) {
        if (flock(lock, LOCK_EX | LOCK_NB) < 0) callback_locked = errno;
        close(lock);
    }
    int fd = openat(root, "marker", O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd >= 0) { (void)read(fd, marker, sizeof(marker) - 1); close(fd); }
    return 1;
}
#define open probe_open
#define openat probe_openat
#define mkdir probe_mkdir
#define flock probe_flock
'''

C_RUNNER = r'''
static int ICOpenRemoteRoot(NSError **e) {
    int fd = ICOpenRemoteRootPath(test_root, strlen(test_root));
    if (fd < 0) ICPosixFail(e, "Open remote media directory");
    return fd;
}
static void dispatch_body(void) {
DISPATCH_BODY
}
static void reset(void) {
    success = 0; failure = NULL; error_value = 0;
    calls_open = calls_mkdir = calls_lock = calls_unlock = 0;
    callback_count = callback_locked = 0; lock_flags = -1;
    last_path[0] = marker[0] = '\0'; root_dev = root_ino = 0;
}
int run_store(const char *path, int remote) {
    reset(); test_root = path; ICRemoteStore = remote;
    dispatch_body(); error_value = errno; return success;
}
int run_root(const char *path, size_t length) {
    reset(); int fd = ICOpenRemoteRootPath(path, length);
    error_value = errno;
    if (fd >= 0) close(fd);
    return fd >= 0;
}
int run_swap(const char *path, const char *backup, const char *replacement) {
    swap_backup = backup; swap_replacement = replacement;
    int result = run_store(path, 1);
    swap_backup = swap_replacement = NULL; return result;
}
void set_unsupported(int value) { unsupported = value; }
int metric(int key) {
    switch (key) {
        case 0: return error_value;
        case 1: return calls_open;
        case 2: return calls_mkdir;
        case 3: return calls_lock;
        case 4: return calls_unlock;
        case 5: return lock_flags;
        case 6: return callback_count;
        case 7: return callback_locked;
        default: return -1;
    }
}
const char *opened_path(void) { return last_path; }
const char *read_marker(void) { return marker; }
unsigned long long read_dev(void) { return root_dev; }
unsigned long long read_ino(void) { return root_ino; }
'''


def native_source():
    # Only remove ObjC/error syntax and the dispatch wrapper, not store branches,
    # open flags, stat/link checks, flock logic, callback ordering or close paths.
    inner = STORE.split('dispatch_sync(queue, ^{\n', 1)[1].split('\n    });', 1)[0]
    inner = inner.replace('ICRoot.fileSystemRepresentation', 'test_root').replace('@"', '"')
    return (C_ADAPTER + '\n' + function('static int ICOpenRemoteRootPath(') + '\n' +
            C_RUNNER.replace('DISPATCH_BODY', inner))


class NativeFilesystemContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise unittest.SkipTest('No native C compiler; static contracts still run.')
        cls.build = tempfile.TemporaryDirectory(prefix='ic-shared-root-')
        cls.addClassCleanup(cls.build.cleanup)
        source = Path(cls.build.name) / 'root.c'
        source.write_text(native_source())
        cls.libraries = []
        for supported in (True, False):
            binary = Path(cls.build.name) / ('any.so' if supported else 'unsupported.so')
            args = [compiler, '-std=c11', '-D_GNU_SOURCE', '-shared', '-fPIC',
                    '-Wall', '-Wextra', '-Werror', '-Wno-unused-function']
            if supported:
                args.append('-DHAVE_ANY=1')
            result = subprocess.run(args + [str(source), '-o', str(binary)],
                                    capture_output=True, text=True)
            if result.returncode:
                raise RuntimeError('Native helper compilation failed:\n' + result.stderr)
            lib = ctypes.CDLL(str(binary))
            lib.run_root.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
            lib.run_store.argtypes = [ctypes.c_char_p, ctypes.c_int]
            lib.run_swap.argtypes = [ctypes.c_char_p] * 3
            lib.metric.argtypes = [ctypes.c_int]
            lib.set_unsupported.argtypes = [ctypes.c_int]
            lib.opened_path.restype = lib.read_marker.restype = ctypes.c_char_p
            lib.read_dev.restype = lib.read_ino.restype = ctypes.c_ulonglong
            cls.libraries.append(lib)
        cls.native, cls.no_any = cls.libraries
        # iSH reports EPERM rather than EWOULDBLOCK on a contended flock.
        # Calibrate with independent OS descriptors, never pretend Darwin was run.
        probe = Path(cls.build.name) / 'flock-calibration'
        probe.touch()
        first, second = os.open(probe, os.O_RDONLY), os.open(probe, os.O_RDONLY)
        cls.contention_errno = None
        try:
            fcntl.flock(first, fcntl.LOCK_EX)
            try:
                fcntl.flock(second, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as failure:
                cls.contention_errno = failure.errno
        finally:
            os.close(second)
            os.close(first)
        if cls.contention_errno not in (errno.EWOULDBLOCK, errno.EAGAIN):
            print('Local flock contention errno: %s (not Darwin validation)' % cls.contention_errno)

    def assert_callback_lock_held(self, lib):
        if self.contention_errno is not None:
            self.assertEqual(lib.metric(7), self.contention_errno)
        else:
            # An environment without effective flock is not lock validation;
            # source/call-order checks and real syscall return checks still run.
            self.assertEqual(lib.metric(3), 1)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='ic-shared-fixtures-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.native.set_unsupported(0)

    def fixture(self, name='root', lock=True, marker=b'original'):
        path = self.base / name
        path.mkdir()
        if lock:
            (path / '.lock').write_bytes(b'')
        (path / 'marker').write_bytes(marker)
        return path

    def snapshot(self, root):
        if not root.exists():
            return None
        entries = [root] + sorted(root.rglob('*'))
        # Ignore atime, which a legitimate read/list may change; all directory
        # entries, modes, links, size, content, mtime/ctime must remain unchanged.
        result = []
        for path in entries:
            stat = path.lstat()
            content = path.read_bytes() if path.is_file() and not path.is_symlink() else None
            result.append((str(path.relative_to(root)), stat.st_mode, stat.st_nlink,
                           stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns, content))
        return result

    def test_missing_root_and_lock_are_never_created_remotely(self):
        missing = self.base / 'missing'
        before = self.snapshot(self.base)
        self.assertEqual(self.native.run_store(os.fsencode(missing), 1), 0)
        self.assertEqual(self.snapshot(self.base), before)
        self.assertEqual(self.native.metric(2), 0)
        existing = self.fixture(lock=False)
        before = self.snapshot(existing)
        self.assertEqual(self.native.run_store(os.fsencode(existing), 1), 0)
        self.assertEqual(self.snapshot(existing), before)
        self.assertFalse((existing / '.lock').exists())
        self.assertEqual(self.native.metric(6), 0)
        self.assertEqual(self.native.metric(2), 0)
        self.assertEqual(self.native.metric(5) & (os.O_CREAT | os.O_RDWR | os.O_WRONLY), 0)

    def test_remote_read_uses_existing_readonly_lock_and_has_no_mutation(self):
        root = self.fixture()
        before = self.snapshot(root)
        self.assertEqual(self.native.run_store(os.fsencode(root), 1), 1)
        self.assertEqual(self.snapshot(root), before)
        self.assertEqual(self.native.metric(2), 0)
        self.assertEqual(self.native.metric(3), 1)
        self.assertEqual(self.native.metric(4), 1)
        self.assertEqual(self.native.metric(6), 1)
        self.assert_callback_lock_held(self.native)  # Existing lock held in callback.
        self.assertEqual(self.native.metric(5), os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
        self.assertEqual(self.native.read_marker(), b'original')
        stat = root.stat()
        self.assertEqual((self.native.read_dev(), self.native.read_ino()), (stat.st_dev, stat.st_ino))

    def test_compact_read_still_creates_root_and_lock_even_without_any(self):
        for index, lib in enumerate(self.libraries):
            with self.subTest(supported=(index == 0)):
                root = self.base / ('compact' + str(index))
                self.assertEqual(lib.run_store(os.fsencode(root), 0), 1)
                self.assertTrue(root.is_dir())
                self.assertTrue((root / '.lock').is_file())
                self.assertEqual(lib.metric(2), 1)
                self.assertEqual(lib.metric(5), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
                self.assert_callback_lock_held(lib)

    def test_malformed_absolute_paths_rejected_before_any_open(self):
        bad = (None, b'', b'/', b'relative', b'var/a', b'//a/b', b'/a//b',
               b'/a/', b'/.', b'/..', b'/a/./b', b'/a/../b', b'/a/..',
               b'/a\0/b', b'/var/a\0evil', b'/var//a', b'/var/../a')
        for path in bad:
            with self.subTest(path=path):
                self.assertEqual(self.native.run_root(path, len(path) if path else 0), 0)
                self.assertEqual(self.native.metric(0), errno.EINVAL)
                self.assertEqual(self.native.metric(1), 0)

    def test_only_var_prefix_is_canonicalized_and_never_realpath(self):
        for path, expected in ((b'/var/__ic_missing__/root', b'/private/var/__ic_missing__/root'),
                               (b'/private/var/__ic_missing__/root', b'/private/var/__ic_missing__/root'),
                               (b'/variable/__ic_missing__', b'/variable/__ic_missing__')):
            with self.subTest(path=path):
                self.assertEqual(self.native.run_root(path, len(path)), 0)
                self.assertEqual(self.native.metric(1), 1)
                self.assertEqual(self.native.opened_path(), expected)
        oversized = b'/var/' + b'a' * 8192
        self.assertEqual(self.native.run_root(oversized, len(oversized)), 0)
        self.assertEqual(self.native.metric(0), errno.ENAMETOOLONG)
        self.assertEqual(self.native.metric(1), 0)

    def test_unsupported_compile_or_kernel_flags_fail_closed_without_retry(self):
        root = self.fixture()
        before = self.snapshot(root)
        self.assertEqual(self.no_any.run_store(os.fsencode(root), 1), 0)
        self.assertEqual(self.no_any.metric(0), errno.ENOTSUP)
        self.assertEqual(self.no_any.metric(1), 0)
        self.native.set_unsupported(1)
        self.assertEqual(self.native.run_store(os.fsencode(root), 1), 0)
        self.assertEqual(self.native.metric(0), errno.EINVAL)
        self.assertEqual(self.native.metric(1), 1)  # No weaker-flags retry.
        self.assertEqual(self.native.metric(6), 0)
        self.assertEqual(self.snapshot(root), before)

    def test_symlink_root_or_any_ancestor_and_non_directory_root_rejected(self):
        root = self.fixture()
        direct = self.base / 'direct-link'
        direct.symlink_to(root, target_is_directory=True)
        ancestor = self.base / 'ancestor-link'
        ancestor.symlink_to(self.base, target_is_directory=True)
        file = self.base / 'file-root'
        file.write_bytes(b'not a directory')
        before = self.snapshot(root)
        for path in (direct, ancestor / root.name, file):
            with self.subTest(path=path):
                self.assertEqual(self.native.run_store(os.fsencode(path), 1), 0)
                self.assertEqual(self.native.metric(6), 0)
                self.assertEqual(self.native.metric(2), 0)
                self.assertEqual(self.snapshot(root), before)

    def test_symlink_hardlink_directory_and_fifo_locks_rejected(self):
        for kind in ('symlink', 'hardlink', 'directory', 'fifo'):
            with self.subTest(kind=kind):
                root = self.fixture(name=kind, lock=False)
                lock = root / '.lock'
                target = self.base / (kind + '-target')
                if kind in ('symlink', 'hardlink'):
                    target.write_bytes(b'private')
                    if kind == 'symlink':
                        lock.symlink_to(target)
                    else:
                        os.link(target, lock)
                elif kind == 'directory':
                    lock.mkdir()
                else:
                    os.mkfifo(lock)
                # Snapshot only regular files; the FIFO must never block.
                before = [(p.name, p.lstat().st_mode, p.lstat().st_nlink)
                          for p in sorted(root.iterdir())]
                self.assertEqual(self.native.run_store(os.fsencode(root), 1), 0)
                self.assertEqual(self.native.metric(6), 0)
                self.assertEqual(self.native.metric(3), 0)
                self.assertEqual(self.native.metric(2), 0)
                self.assertEqual([(p.name, p.lstat().st_mode, p.lstat().st_nlink)
                                  for p in sorted(root.iterdir())], before)
                if target.exists():
                    self.assertEqual(target.read_bytes(), b'private')

    def test_root_swap_after_open_stays_descriptor_bound_and_next_symlink_read_fails(self):
        root = self.fixture()
        replacement = self.fixture(name='replacement', marker=b'replacement')
        backup = self.base / 'old-root'
        original = root.stat()
        before_replacement = self.snapshot(replacement)
        # Test adapter renames root and substitutes a symlink immediately AFTER
        # the single root open. Lock and callback must still use the old fd.
        self.assertEqual(self.native.run_swap(os.fsencode(root), os.fsencode(backup),
                                              os.fsencode(replacement)), 1)
        self.assertEqual(self.native.read_marker(), b'original')
        self.assertEqual((self.native.read_dev(), self.native.read_ino()),
                         (original.st_dev, original.st_ino))
        self.assert_callback_lock_held(self.native)
        self.assertEqual(self.native.metric(2), 0)
        self.assertEqual(self.snapshot(replacement), before_replacement)
        self.assertEqual(self.native.run_store(os.fsencode(root), 1), 0)
        self.assertEqual(self.native.metric(6), 0)
        self.assertEqual(self.snapshot(replacement), before_replacement)


if __name__ == '__main__':
    unittest.main(verbosity=2)
