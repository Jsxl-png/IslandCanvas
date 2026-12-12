#!/usr/bin/env python3
"""Shared beta10 root/read contracts + extracted C filesystem control flow.

Executes the production C path opener and ICWithStore's dispatch body with only
ObjC/error/queue adapters. The Linux test-only O_NOFOLLOW_ANY adapter models
Darwin's conflicting-flag EINVAL and walks local temporary directories for links;
production uses ONE Darwin fullpath open, never this walk. This is NOT Darwin
kernel execution and does NOT run Objective-C, dispatch scheduling, sandbox,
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
        self.assertIn('[ownPath stringByAppendingPathComponent:@"com.jsxl.islandcanvas.expanded"]', setter)
        self.assertIn('ICRoot = [rootPath copy];', setter)
        self.assertIn('ICCanonicalOwnCache(homePath, cachePath, canonical)', setter)
        self.assertNotRegex(setter, r'\b(?:mkdir|flock|ICWithStore|getenv)\s*\(')
        for token in ('NSThread.isMainThread', 'processName', 'bundleIdentifier',
                      'NSHomeDirectory()', 'URLForDirectory:NSCachesDirectory',
                      'create:NO error:&foundationError', 'url.isFileURL', 'ICOpenRemoteRootPath(canonical, strlen(canonical))',
                      'ICOwnCacheFD >= 0', 'ICOwnCacheFD = fd', 'ICOwnCachePin = st'):
            self.assertIn(token, setter)
        self.assertLess(setter.index('NSThread.isMainThread'), setter.index('pthread_mutex_lock'))
        self.assertLess(setter.index('ICOwnCacheFD >= 0'), setter.index('NSHomeDirectory()'))

    def test_structured_own_cache_status_is_zero_initialized_and_snapshotted(self):
        setter = function('BOOL ICUseExpandedRemoteStore(')
        self.assertIn('ICOwnCacheInitStatus status = {0};', setter)
        for field in ('status.timestamp =', 'status.stage = gate;', 'status.attempts =',
                      'ICOwnCacheLastInitialization = status;'):
            self.assertIn(field, setter)
        getter = function('ICOwnCacheInitStatus ICExpandedOwnCacheInitializationStatus(')
        self.assertIn('ICOwnCacheInitStatus status = ICOwnCacheLastInitialization;', getter)
        self.assertLess(getter.index('pthread_mutex_lock'), getter.index('ICOwnCacheLastInitialization'))
        self.assertLess(getter.index('ICOwnCacheLastInitialization'), getter.index('pthread_mutex_unlock'))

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
        self.assertIn('O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC', opener)
        self.assertNotRegex(opener, r'\b(?:O_NOFOLLOW|O_SYMLINK)\b')
        self.assertEqual(len(re.findall(r'\bopen\(', opener)), 1)
        self.assertNotRegex(opener, r'openat\(|realpath\(|O_CREAT|O_RDWR|O_WRONLY')
        self.assertIn('#if defined(O_NOFOLLOW_ANY)', opener)
        self.assertIn('errno = ENOTSUP; return -1;', opener)
        self.assertIn('fstat(fd, &st)', opener)
        self.assertIn('!S_ISDIR(st.st_mode)', opener)
        wrapper = function('static int ICOpenRemoteRoot(')
        self.assertIn('ICOpenExpandedOwnCache()', wrapper)
        self.assertIn('openat(caches, "com.jsxl.islandcanvas.expanded"', wrapper)
        self.assertIn('O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC', wrapper)
        self.assertIn('st.st_uid != geteuid() || (st.st_mode & 07777) != 0700', wrapper)
        self.assertNotRegex(wrapper, r'ICRootDirectory\(|O_CREAT|mkdir|fchmod')
        pinned = function('static int ICOpenPinnedOwnCache(')
        for token in ('ICOpenRemoteRootPath(path, length)', 'fstat(fd, &st)',
                      'st.st_uid != geteuid()', 'st.st_dev != pin->st_dev',
                      'st.st_ino != pin->st_ino', 'ESTALE'):
            self.assertIn(token, pinned)
        capability = function('int ICOpenExpandedOwnCache(')
        self.assertIn('@available(iOS 15.0, *)', capability)
        self.assertIn('ICOwnCacheFD < 0', capability)
        self.assertIn('pthread_mutex_lock(&ICOwnCacheMutex)', capability)
        self.assertIn('&ICOwnCachePin', capability)
        self.assertNotIn('ICUseExpandedRemoteStore(', capability)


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
#ifndef O_SYMLINK
#define O_SYMLINK 0x00200000
#endif
#else
#undef O_NOFOLLOW_ANY
#endif
typedef void NSError;
typedef int BOOL;
#define YES 1
#define NO 0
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
        /* XNU xnu-8792.61.2 bsd/vfs/vfs_vnops.c:415: reject BEFORE lookup. */
        if (flags & (O_NOFOLLOW | O_SYMLINK)) { errno = EINVAL; return -1; }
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
static int production_store;
static int ICOpenRemoteRoot(NSError **e) {
    if (production_store) return ICProductionRemoteRoot(e);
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
    last_path[0] = '\0'; memset(marker, 0, sizeof(marker)); root_dev = root_ino = 0;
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
int run_conflicting_flags(const char *path, int symlink_flag) {
    reset();
#ifdef HAVE_ANY
    int fd = probe_open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC |
                              (symlink_flag ? O_SYMLINK : O_NOFOLLOW));
    error_value = errno;
    if (fd >= 0) close(fd);
    return fd >= 0;
#else
    (void)path; (void)symlink_flag; error_value = ENOTSUP; return 0;
#endif
}
int run_swap(const char *path, const char *backup, const char *replacement) {
    swap_backup = backup; swap_replacement = replacement;
    int result = run_store(path, 1);
    swap_backup = swap_replacement = NULL; return result;
}
int run_production_store(const char *path) {
    production_store = 1;
    int result = run_store(path, 1);
    production_store = 0;
    return result;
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
int canonical_cache(const char *home, const char *cache, char *result) {
    return ICCanonicalOwnCache(home, cache, result);
}
int home_application_shape(const char *home) {
    return ICOwnHomeApplicationShape(home);
}
static int own_pin_fd = -1;
static struct stat own_pin;
int pin_cache(const char *path) {
    if (own_pin_fd >= 0) close(own_pin_fd);
    own_pin_fd = ICOpenPinnedOwnCache(path, strlen(path), NULL);
    return own_pin_fd >= 0 && fstat(own_pin_fd, &own_pin) == 0;
}
int check_cache(const char *path) {
    int fd = ICOpenPinnedOwnCache(path, strlen(path), &own_pin);
    int saved = errno;
    if (fd >= 0) close(fd);
    error_value = saved; return fd >= 0;
}
void unpin_cache(void) { if (own_pin_fd >= 0) close(own_pin_fd); own_pin_fd = -1; }
'''


def native_source():
    # Only remove ObjC/error syntax and the dispatch wrapper, not store branches,
    # open flags, stat/link checks, flock logic, callback ordering or close paths.
    inner = STORE.split('dispatch_sync(queue, ^{\n', 1)[1].split('\n    });', 1)[0]
    inner = inner.replace('ICRoot.fileSystemRepresentation', 'test_root').replace('@"', '"')
    production_root = function('static int ICOpenRemoteRoot(').replace('ICOpenRemoteRoot(', 'ICProductionRemoteRoot(').replace('@"', '"')
    cache_adapter = 'static int ICOpenExpandedOwnCache(void);\n'
    return (C_ADAPTER + '\n' + function('static int ICOpenRemoteRootPath(') + '\n' +
            function('static BOOL ICOwnHomeApplicationShape(') + '\n' +
            function('static BOOL ICCanonicalOwnCache(') + '\n' +
            function('static int ICOpenPinnedOwnCache(') + '\n' +
            cache_adapter + production_root + '\n' +
            C_RUNNER.replace('DISPATCH_BODY', inner) + r'''
static int ICOpenExpandedOwnCache(void) {
    if (own_pin_fd < 0) { errno = EPERM; return -1; }
    return ICOpenPinnedOwnCache(test_root, strlen(test_root), &own_pin);
}
''')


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
            lib.run_conflicting_flags.argtypes = [ctypes.c_char_p, ctypes.c_int]
            lib.run_store.argtypes = [ctypes.c_char_p, ctypes.c_int]
            lib.run_production_store.argtypes = [ctypes.c_char_p]
            lib.run_swap.argtypes = [ctypes.c_char_p] * 3
            lib.metric.argtypes = [ctypes.c_int]
            lib.set_unsupported.argtypes = [ctypes.c_int]
            lib.canonical_cache.argtypes = [ctypes.c_char_p] * 3
            lib.home_application_shape.argtypes = [ctypes.c_char_p]
            lib.home_application_shape.restype = ctypes.c_int
            lib.pin_cache.argtypes = lib.check_cache.argtypes = [ctypes.c_char_p]
            lib.unpin_cache.argtypes = []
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

    def test_production_home_cache_relationship_and_only_system_alias(self):
        home = b'/var/mobile/Containers/Data/Application/12345678-1234-ABCD-abcd-123456789012'
        shape = self.native.home_application_shape
        shape.argtypes = [ctypes.c_char_p]
        shape.restype = ctypes.c_int
        for valid in (home, b'/private' + home,
                      b'/var/mobile/Containers/Data/Application/abcdefab-cdef-abcd-efab-cdefabcdefab'):
            self.assertEqual(shape(valid), 1)
        for invalid in (None, b'', home + b'/',
                        home.rsplit(b'/', 1)[0] + b'/not-a-uuid',
                        home.replace(b'Application/', b'AppGroup/'),
                        b'/private/private' + home):
            with self.subTest(home=invalid):
                self.assertEqual(shape(invalid), 0)
        for h in (home, b'/private' + home):
            for c in (home + b'/Library/Caches', b'/private' + home + b'/Library/Caches'):
                with self.subTest(home=h, cache=c):
                    output = ctypes.create_string_buffer(4096)
                    self.assertEqual(self.native.canonical_cache(h, c, output), 1)
                    self.assertEqual(output.value, b'/private' + home + b'/Library/Caches')

    def test_production_relationship_rejects_fake_home_cache_and_uuid_aliases(self):
        home = b'/var/mobile/Containers/Data/Application/12345678-1234-ABCD-abcd-123456789012'
        cases = [(None, None), (b'', b''), (b'/tmp/home', b'/tmp/home/Library/Caches'),
                 (home + b'/', home + b'/Library/Caches'),
                 (home.replace(b'Application/', b'AppGroup/'), home + b'/Library/Caches'),
                 (home.replace(b'12345678', b'XXXXXXXX'), home + b'/Library/Caches')]
        for suffix in (b'/Library/Caches/', b'/Library//Caches', b'/Library/./Caches',
                       b'/Library/../Caches', b'/Caches', b'/Library/Caches/fake'):
            cases.append((home, home + suffix))
        other = home[:-1] + b'3'
        cases.extend([(home, other + b'/Library/Caches'),
                      (b'/private/private' + home, b'/private' + home + b'/Library/Caches')])
        for h, c in cases:
            with self.subTest(home=h, cache=c):
                self.assertEqual(self.native.canonical_cache(h, c, ctypes.create_string_buffer(4096)), 0)

    def test_real_cache_pin_rejects_replaced_inode_without_rebinding(self):
        cache = self.fixture()
        self.addCleanup(self.native.unpin_cache)
        self.assertEqual(self.native.pin_cache(os.fsencode(cache)), 1)
        self.assertEqual(self.native.check_cache(os.fsencode(cache)), 1)
        backup = self.base / 'pinned-old'
        cache.rename(backup)
        cache.mkdir()
        for _ in range(2):
            self.assertEqual(self.native.check_cache(os.fsencode(cache)), 0)
            self.assertEqual(self.native.metric(0), errno.ESTALE)
        cache.rmdir()
        backup.rename(cache)
        self.assertEqual(self.native.check_cache(os.fsencode(cache)), 1)

    def test_real_cache_pin_rejects_symlink_at_cache_and_ancestor(self):
        cache = self.fixture()
        self.addCleanup(self.native.unpin_cache)
        self.assertEqual(self.native.pin_cache(os.fsencode(cache)), 1)
        direct = self.base / 'cache-link'
        direct.symlink_to(cache, target_is_directory=True)
        ancestor = self.base / 'ancestor'
        ancestor.symlink_to(self.base, target_is_directory=True)
        for path in (direct, ancestor / cache.name):
            with self.subTest(path=path):
                self.assertEqual(self.native.check_cache(os.fsencode(path)), 0)
        self.assertEqual(self.native.check_cache(os.fsencode(cache)), 1)

    def test_real_cache_pin_does_not_read_sidecar_or_use_environment_home(self):
        cache = self.fixture()
        sidecar = cache / '.com.apple.mobile_container_manager.metadata.plist'
        sidecar.mkdir()  # Not even readable as a regular plist.
        self.addCleanup(self.native.unpin_cache)
        old = os.environ.get('HOME')
        try:
            os.environ['HOME'] = '/tmp/not-a-process-home'
            self.assertEqual(self.native.pin_cache(os.fsencode(cache)), 1)
            self.assertEqual(self.native.check_cache(os.fsencode(cache)), 1)
        finally:
            if old is None:
                os.environ.pop('HOME', None)
            else:
                os.environ['HOME'] = old

    def test_production_remote_read_never_creates_root_lock_or_changes_modes(self):
        cache = self.fixture('own-cache')
        self.addCleanup(self.native.unpin_cache)
        self.assertEqual(self.native.pin_cache(os.fsencode(cache)), 1)
        mirror = cache / 'com.jsxl.islandcanvas.expanded'
        before = self.snapshot(cache)
        self.assertEqual(self.native.run_production_store(os.fsencode(cache)), 0)
        self.assertEqual(self.snapshot(cache), before)
        mirror.mkdir(mode=0o700)
        before = self.snapshot(cache)
        self.assertEqual(self.native.run_production_store(os.fsencode(cache)), 0)
        self.assertEqual(self.snapshot(cache), before)
        (mirror / '.lock').touch(mode=0o600)
        (mirror / 'marker').write_bytes(b'production-root')
        before = self.snapshot(cache)
        self.assertEqual(self.native.run_production_store(os.fsencode(cache)), 1)
        self.assertEqual(self.native.read_marker(), b'production-root')
        self.assertEqual(self.snapshot(cache), before)
        self.assertEqual(self.native.metric(2), 0)
        self.assertEqual(self.native.metric(5) & (os.O_CREAT | os.O_WRONLY | os.O_RDWR), 0)
        mirror.chmod(0o755)
        before = self.snapshot(cache)
        self.assertEqual(self.native.run_production_store(os.fsencode(cache)), 0)
        self.assertEqual(self.native.metric(0), errno.EPERM)
        self.assertEqual(self.snapshot(cache), before)

    def test_production_remote_read_rejects_cache_replacement_and_mirror_symlink(self):
        cache = self.fixture('production-cache')
        self.addCleanup(self.native.unpin_cache)
        self.assertEqual(self.native.pin_cache(os.fsencode(cache)), 1)
        target = self.fixture('other-root')
        target.chmod(0o700)
        mirror = cache / 'com.jsxl.islandcanvas.expanded'
        mirror.symlink_to(target, target_is_directory=True)
        self.assertEqual(self.native.run_production_store(os.fsencode(cache)), 0)
        self.assertEqual(self.native.metric(6), 0)
        cache.rename(self.base / 'pinned-cache')
        cache.mkdir()
        self.assertEqual(self.native.run_production_store(os.fsencode(cache)), 0)
        self.assertEqual(self.native.metric(0), errno.ESTALE)
        self.assertEqual(self.native.metric(6), 0)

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

    def test_host_shim_rejects_both_darwin_flag_conflicts_before_lookup(self):
        root = self.fixture()
        before = self.snapshot(root)
        for path in (root, self.base / 'missing'):
            for symlink_flag in (0, 1):
                with self.subTest(path=path, symlink_flag=symlink_flag):
                    self.assertEqual(self.native.run_conflicting_flags(os.fsencode(path), symlink_flag), 0)
                    self.assertEqual(self.native.metric(0), errno.EINVAL)
                    self.assertEqual(self.native.metric(1), 1)
                    self.assertEqual(self.native.metric(2), 0)
                    self.assertEqual(self.native.metric(6), 0)
        self.assertEqual(self.snapshot(root), before)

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
