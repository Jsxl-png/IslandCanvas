#!/usr/bin/env python3
"""Root access regression: source contracts and syscall-shim C execution.

Executes the production pure-C directory helper and errno switch with scripted
syscalls, NOT Darwin kernel open(), a sandbox, Objective-C, or a device. The
own-cache shim models Darwin ANY+NOFOLLOW/SYMLINK conflicts as EINVAL, but does
not model kernel symlink/sandbox enforcement. Source contracts cover those
flags and pinned-descriptor ordering; deployment still requires real Darwin
validation. No device/network/git operations are performed.
"""
import ctypes
import errno
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'src/ICExpandedBridge.m').read_text()
LITERAL = r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\''
ROOT_STAGES = {'not-attempted', 'path', 'container-shape', 'container-open',
               'container-identity', 'library-open', 'caches-open', 'mirror-open',
               'mirror-create', 'mirror-stat', 'mirror-mode', 'mirror-owner', 'ready'}
ROOT_ERRORS = {'none', 'denied', 'missing', 'symlink', 'not-directory', 'invalid',
               'changed', 'io', 'resource', 'unsupported', 'other'}
READ_STAGES = {'not-read', 'thread', 'process', 'open-root', 'endpoint-before',
               'shared-read', 'endpoint-after', 'root-reopen', 'root-identity',
               'asset-identity', 'final-lock', 'final-snapshot', 'ack-format', 'success'}


def function(name):
    found = re.search(r'\b' + name + r'\([^;{}]*\)\s*\{', SOURCE)
    if not found:
        raise ValueError('Missing production function ' + name)
    brace, depth = SOURCE.index('{', found.start()), 0
    for item in re.finditer(LITERAL + r'|/\*[\s\S]*?\*/|//[^\n]*|[{}]', SOURCE[brace:]):
        if item[0] == '{':
            depth += 1
        elif item[0] == '}':
            depth -= 1
            if not depth:
                return SOURCE[found.start():brace + item.end()]
    raise ValueError('Unbalanced ' + name)


class ProductionDirectoryShim(unittest.TestCase):
    """Verbatim production C control flow, but ALL relevant syscalls are shims."""

    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('clang') or shutil.which('cc')
        if not compiler:
            raise RuntimeError('C compiler required for root-directory shim tests')
        cls.directory = tempfile.TemporaryDirectory(prefix='ic-root-shim-')
        cls.addClassCleanup(cls.directory.cleanup)
        # Only Objective-C return literals/types in the errno-name switch are
        # adapted to C strings. The switch cases and control flow are unchanged.
        failure = 'static int ' + function('ICBRootFailure')
        directory = 'static int ' + function('ICBDirectoryAtWithStatus')
        errors = 'static const char *' + function('ICBRootErrorName').replace('@"', '"')
        shim = r'''
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <stddef.h>
typedef int BOOL;
#define YES 1
#define NO 0
typedef struct { const char *stage; int error; } ICBRootDiagnostic;
static int first_open_error, second_open_error, mkdir_error, stat_error_at;
static int chmod_error, verify_mode, current_mode, fake_kind, calls[5], bad_flags;
static int last_create_mode, last_chmod_mode;
static int shim_openat(int parent, const char *name, int flags) {
    int call = ++calls[0];
    if (parent != 7 || strcmp(name, "fixed-mirror") ||
        flags != (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)) bad_flags++;
    int error = call == 1 ? first_open_error : second_open_error;
    if (error) { errno = error; return -1; }
    return 11;
}
static int shim_mkdirat(int parent, const char *name, mode_t mode) {
    calls[1]++; last_create_mode = mode;
    if (parent != 7 || strcmp(name, "fixed-mirror")) bad_flags++;
    if (mkdir_error) { errno = mkdir_error; return -1; }
    return 0;
}
static int shim_fstat(int fd, struct stat *st) {
    int call = ++calls[2];
    if (fd != 11) bad_flags++;
    if (stat_error_at == call) { errno = EIO; return -1; }
    memset(st, 0, sizeof(*st));
    st->st_mode = (fake_kind ? S_IFREG : S_IFDIR) | current_mode;
    st->st_uid = geteuid();
    return 0;
}
static int shim_fchmod(int fd, mode_t mode) {
    calls[3]++; last_chmod_mode = mode;
    if (fd != 11) bad_flags++;
    if (chmod_error) { errno = chmod_error; return -1; }
    if (verify_mode) current_mode = mode;
    return 0;
}
static int shim_close(int fd) {
    calls[4]++;
    if (fd != 11) bad_flags++;
    errno = EBADF; /* must not overwrite a saved failure class */
    return 0;
}
#define openat shim_openat
#define mkdirat shim_mkdirat
#define fstat shim_fstat
#define fchmod shim_fchmod
#define close shim_close
'''
        wrapper = r'''
static ICBRootDiagnostic diagnostic;
void setup(int open1, int open2, int mk, int stat_at, int chmod_err,
           int mode, int verifies, int kind) {
    first_open_error = open1; second_open_error = open2; mkdir_error = mk;
    stat_error_at = stat_at; chmod_error = chmod_err; current_mode = mode;
    verify_mode = verifies; fake_kind = kind; bad_flags = 0;
    last_create_mode = last_chmod_mode = 0;
    memset(calls, 0, sizeof(calls));
    diagnostic.stage = "not-attempted"; diagnostic.error = 0;
}
int probe(int create, int private_mode, int output) {
    return ICBDirectoryAtWithStatus(7, "fixed-mirror", create, private_mode,
                                  output ? &diagnostic : NULL);
}
int count(int which) { return calls[which]; }
int bad(void) { return bad_flags; }
int created_mode(void) { return last_create_mode; }
int changed_mode(void) { return last_chmod_mode; }
int detail_error(void) { return diagnostic.error; }
const char *detail_stage(void) { return diagnostic.stage; }
const char *error_name(int error) { return ICBRootErrorName(error); }
'''
        path = Path(cls.directory.name)
        (path / 'shim.c').write_text(shim + failure + '\n' + directory + '\n' + errors + wrapper)
        result = subprocess.run([compiler, '-std=c11', '-D_GNU_SOURCE', '-shared', '-fPIC',
                                 '-Wall', '-Wextra', '-Werror', str(path / 'shim.c'),
                                 '-o', str(path / 'shim.so')], capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError(result.stderr)
        cls.native = ctypes.CDLL(str(path / 'shim.so'))
        cls.native.setup.argtypes = [ctypes.c_int] * 8
        cls.native.probe.argtypes = [ctypes.c_int] * 3
        cls.native.detail_stage.restype = ctypes.c_char_p
        cls.native.error_name.argtypes = [ctypes.c_int]
        cls.native.error_name.restype = ctypes.c_char_p

    def run_case(self, *, create=True, private=True, open1=0, open2=0, mk=0,
                 stat_at=0, chmod_err=0, mode=0o700, verifies=1, kind=0, output=True):
        self.native.setup(open1, open2, mk, stat_at, chmod_err, mode, verifies, kind)
        result = self.native.probe(create, private, output)
        self.assertEqual(self.native.bad(), 0)
        return result

    def counts(self):
        return tuple(self.native.count(i) for i in range(5))

    def failure(self, stage, error):
        self.assertEqual(self.native.detail_stage().decode(), stage)
        self.assertEqual(self.native.detail_error(), error)
        self.assertIn(stage, ROOT_STAGES)
        self.assertIn(self.native.error_name(error).decode(), ROOT_ERRORS)

    def test_exact_mode_existing_write_skips_mkdir_and_even_denied_chmod(self):
        self.assertEqual(self.run_case(chmod_err=errno.EPERM), 11)
        self.assertEqual(self.counts(), (1, 0, 1, 0, 0))

    def test_exact_mode_read_never_creates_or_chmods(self):
        self.assertEqual(self.run_case(create=False, chmod_err=errno.EPERM), 11)
        self.assertEqual(self.counts(), (1, 0, 1, 0, 0))

    def test_creation_only_after_missing_and_only_when_create_allowed(self):
        self.assertEqual(self.run_case(open1=errno.ENOENT), 11)
        self.assertEqual(self.counts(), (2, 1, 1, 0, 0))
        self.assertEqual(self.native.created_mode(), 0o700)
        self.assertEqual(self.run_case(open1=errno.ENOENT, create=False), -1)
        self.assertEqual(self.counts(), (1, 0, 0, 0, 0))
        self.failure('mirror-open', errno.ENOENT)

    def test_nonmissing_open_failures_never_attempt_creation(self):
        for error in (errno.EACCES, errno.EPERM, errno.ELOOP, errno.ENOTDIR,
                      errno.EINVAL, errno.ESTALE, errno.EIO, errno.EMFILE, errno.ENOTSUP):
            with self.subTest(error=error):
                self.assertEqual(self.run_case(open1=error), -1)
                self.assertEqual(self.counts(), (1, 0, 0, 0, 0))
                self.failure('mirror-open', error)

    def test_create_denied_is_distinct_from_open_denied(self):
        self.assertEqual(self.run_case(open1=errno.ENOENT, mk=errno.EACCES), -1)
        self.assertEqual(self.counts(), (1, 1, 0, 0, 0))
        self.failure('mirror-create', errno.EACCES)

    def test_creation_race_reopens_and_does_not_trust_eexist(self):
        self.assertEqual(self.run_case(open1=errno.ENOENT, mk=errno.EEXIST), 11)
        self.assertEqual(self.counts(), (2, 1, 1, 0, 0))
        for error in (errno.ELOOP, errno.ENOTDIR, errno.ENOENT, errno.EACCES):
            with self.subTest(error=error):
                self.assertEqual(self.run_case(open1=errno.ENOENT, mk=errno.EEXIST, open2=error), -1)
                self.assertEqual(self.counts(), (2, 1, 0, 0, 0))
                self.failure('mirror-open', error)

    def test_fstat_failure_and_not_directory_close_and_preserve_errno(self):
        self.assertEqual(self.run_case(stat_at=1), -1)
        self.assertEqual(self.counts(), (1, 0, 1, 0, 1))
        self.failure('mirror-stat', errno.EIO)
        self.assertEqual(self.run_case(kind=1), -1)
        self.assertEqual(self.counts(), (1, 0, 1, 0, 1))
        self.failure('mirror-stat', errno.ENOTDIR)

    def test_wrong_mode_read_fails_without_permission_broadening(self):
        for mode in (0o000, 0o500, 0o600, 0o701, 0o750, 0o770, 0o777, 0o1700, 0o4700):
            with self.subTest(mode=oct(mode)):
                self.assertEqual(self.run_case(create=False, mode=mode), -1)
                self.assertEqual(self.counts(), (1, 0, 1, 0, 1))
                self.failure('mirror-mode', errno.EPERM)

    def test_wrong_mode_write_denied_chmod_is_mode_not_open_failure(self):
        self.assertEqual(self.run_case(mode=0o755, chmod_err=errno.EACCES), -1)
        self.assertEqual(self.counts(), (1, 0, 1, 1, 1))
        self.assertEqual(self.native.changed_mode(), 0o700)
        self.failure('mirror-mode', errno.EACCES)

    def test_successful_chmod_is_verified_not_assumed(self):
        self.assertEqual(self.run_case(mode=0o755), 11)
        self.assertEqual(self.counts(), (1, 0, 2, 1, 0))
        self.assertEqual(self.native.changed_mode(), 0o700)
        self.assertEqual(self.run_case(mode=0o755, verifies=0), -1)
        self.failure('mirror-mode', errno.EPERM)
        self.assertEqual(self.run_case(mode=0o755, stat_at=2), -1)
        self.failure('mirror-mode', errno.EIO)

    def test_nonprivate_existing_ancestors_never_have_mode_changed(self):
        self.assertEqual(self.run_case(create=False, private=False, mode=0o755), 11)
        self.assertEqual(self.counts(), (1, 0, 1, 0, 0))
        self.assertEqual(self.run_case(private=False, mode=0o755), 11)
        self.assertEqual(self.counts(), (1, 0, 1, 0, 0))

    def test_new_directory_still_checks_exact_mode_even_if_nonprivate(self):
        self.assertEqual(self.run_case(private=False, open1=errno.ENOENT, mode=0o755), 11)
        self.assertEqual(self.counts(), (2, 1, 2, 1, 0))
        self.assertEqual(self.native.changed_mode(), 0o700)

    def test_null_status_preserves_success_and_failure(self):
        self.assertEqual(self.run_case(output=False), 11)
        self.assertEqual(self.run_case(output=False, open1=errno.EACCES), -1)
        self.assertEqual(self.counts(), (1, 0, 0, 0, 0))

    def test_production_errno_switch_has_closed_coarse_classes(self):
        expected = {0: 'none', errno.EACCES: 'denied', errno.EPERM: 'denied',
                    errno.ENOENT: 'missing', errno.ELOOP: 'symlink',
                    errno.ENOTDIR: 'not-directory', errno.EINVAL: 'invalid',
                    errno.ESTALE: 'changed', errno.EIO: 'io',
                    errno.EMFILE: 'resource', errno.ENFILE: 'resource',
                    errno.ENOMEM: 'resource', errno.ENOSPC: 'resource',
                    errno.ENOTSUP: 'unsupported', errno.ENOSYS: 'unsupported'}
        for error, name in expected.items():
            with self.subTest(error=error):
                self.assertEqual(self.native.error_name(error).decode(), name)
        self.assertEqual(self.native.error_name(123456).decode(), 'other')
        # Include unknown/negative values. Neither decimal errno nor an error
        # message, user path, filename, or string input can become a category.
        for error in range(-16, 512):
            self.assertIn(self.native.error_name(error).decode(), ROOT_ERRORS)
        self.assertEqual(set(re.findall(r'@"([^"]+)"', function('ICBRootErrorName'))), ROOT_ERRORS)


class ProductionOwnCacheShim(unittest.TestCase):
    """Execute extracted Shared pin + Bridge own/destination C control flow.

    Only Foundation string/API expressions become fixed C fixture strings. The
    sidecar stub always records access, so a denial cannot silently authorize
    foreign publication or accidentally prevent the own path. No Darwin claim.
    """
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('clang') or shutil.which('cc')
        if not compiler:
            raise RuntimeError('C compiler required for own-cache pin shim')
        cls.build = tempfile.TemporaryDirectory(prefix='ic-own-cache-')
        cls.addClassCleanup(cls.build.cleanup)
        shared = (ROOT / 'Shared/ICShared.m').read_text()
        def shared_function(signature):
            start = shared.index(signature)
            return shared[start:shared.index('\n}', start) + 2]
        own = 'static int ' + function('ICBOpenOwnMirror')
        replacements = {
            'NSString **resolvedPath': 'const char **resolvedPath',
            'NSString *cachePath': 'const char *cachePath',
            'NSString *path = [cachePath stringByAppendingPathComponent:ICBMirrorName]':
                'const char *path = cachePath ? fixed_root : NULL',
            '![path isEqualToString:ICRootDirectoryPath()]': 'strcmp(path, ICRootDirectoryPath())',
            'ICBMirrorName.fileSystemRepresentation': '"com.jsxl.islandcanvas.expanded"',
            'nil': 'NULL',
        }
        for before, after in replacements.items():
            own = own.replace(before, after)
        foreign = 'static int ' + function('ICBOpenDestination')
        foreign = foreign.replace('NSString *containerPath', 'const char *containerPath')
        foreign = foreign.replace('ICBMirrorName.fileSystemRepresentation', '"com.jsxl.islandcanvas.expanded"')
        adapter = r'''
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <limits.h>
#include <stddef.h>
typedef int BOOL;
#define YES 1
#define NO 0
#define O_NOFOLLOW_ANY 0x20000000
#ifndef O_SYMLINK
#define O_SYMLINK 0x00200000
#endif
typedef struct { const char *stage; int error; } ICBRootDiagnostic;
static const char *fixed_cache = "/private/var/mobile/Containers/Data/Application/12345678-1234-1234-1234-123456789012/Library/Caches";
static const char *fixed_root = "/private/var/mobile/Containers/Data/Application/12345678-1234-1234-1234-123456789012/Library/Caches/com.jsxl.islandcanvas.expanded";
static int initialized, wrong_root, cache_error, cache_owner, cache_inode, cache_device;
static int mirror_owner, mirror_mode, cache_kind, sidecar_valid, missing_mirror;
static int opens, relative_opens, sidecars, creates, chmods, closes, bad;
static struct stat pin;
static int fake_open(const char *path, int flags) {
    opens++;
    /* Darwin semantic shim, not a kernel execution: XNU rejects conflicts. */
    if ((flags & O_NOFOLLOW_ANY) && (flags & (O_NOFOLLOW | O_SYMLINK))) {
        errno = EINVAL; return -1;
    }
    if (strcmp(path, fixed_cache) || flags != (O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)) bad++;
    if (cache_error) { errno = cache_error; return -1; }
    return 11;
}
static int fake_openat(int parent, const char *name, int flags) {
    relative_opens++;
    if (flags != (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)) bad++;
    if (parent == 10 && !strcmp(name, "Library")) return 20;
    if (parent == 20 && !strcmp(name, "Caches")) return 11;
    if (parent != 11 || strcmp(name, "com.jsxl.islandcanvas.expanded")) bad++;
    if (missing_mirror) { errno = ENOENT; return -1; }
    return 12;
}
static int fake_mkdirat(int parent, const char *name, mode_t mode) {
    creates++;
    if (parent != 11 || strcmp(name, "com.jsxl.islandcanvas.expanded") || mode != 0700) bad++;
    missing_mirror = 0; return 0;
}
static int fake_fstat(int fd, struct stat *st) {
    memset(st, 0, sizeof(*st));
    st->st_mode = S_IFDIR | 0700; st->st_uid = geteuid(); st->st_dev = 7; st->st_ino = 42;
    if (fd == 11) {
        st->st_uid += cache_owner; st->st_ino += cache_inode; st->st_dev += cache_device;
        if (cache_kind) st->st_mode = S_IFREG | 0700;
    } else if (fd == 12) { st->st_uid += mirror_owner; st->st_mode = S_IFDIR | mirror_mode; }
    else if (fd != 20) bad++;
    return 0;
}
static int fake_fchmod(int fd, mode_t mode) {
    chmods++; if (fd != 12 || mode != 0700) bad++; mirror_mode = mode; return 0;
}
static int fake_close(int fd) { closes++; if (fd < 0) bad++; errno = EBADF; return 0; }
#define open fake_open
#define openat fake_openat
#define mkdirat fake_mkdirat
#define fstat fake_fstat
#define fchmod fake_fchmod
#define close fake_close
'''
        capabilities = r'''
static const char *ICExpandedOwnCachePath(void) { return initialized ? fixed_cache : NULL; }
static const char *ICRootDirectoryPath(void) { return wrong_root ? "/tmp/forged" : fixed_root; }
static int ICOpenExpandedOwnCache(void) {
    if (!initialized) { errno = EPERM; return -1; }
    return ICOpenPinnedOwnCache(fixed_cache, strlen(fixed_cache), &pin);
}
static const char *ICBFindContainer(BOOL retry) { (void)retry; return "/foreign/container"; }
static int ICBOpenAbsolute(const char *path) { (void)path; return 10; }
static BOOL ICBContainerMatches(int fd) {
    if (fd != 10) { bad++; } sidecars++; errno = EACCES; return sidecar_valid;
}
static int ICBDirectoryAt(int parent, const char *name, BOOL create, BOOL privateMode) {
    return ICBDirectoryAtWithStatus(parent, name, create, privateMode, NULL);
}
'''
        runner = r'''
static ICBRootDiagnostic detail;
void setup(int gate, int root, int error, int owner, int inode, int device,
           int kind, int root_owner, int mode, int sidecar, int missing) {
    initialized = gate; wrong_root = root; cache_error = error; cache_owner = owner;
    cache_inode = inode; cache_device = device; cache_kind = kind; mirror_owner = root_owner;
    mirror_mode = mode; sidecar_valid = sidecar; missing_mirror = missing;
    opens = relative_opens = sidecars = creates = chmods = closes = bad = 0;
    memset(&pin, 0, sizeof(pin)); pin.st_dev = 7; pin.st_ino = 42;
    detail = (ICBRootDiagnostic){ "not-attempted", 0 };
}
int conflicting_probe(int symlink_flag) {
    return fake_open(fixed_cache, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC |
                                  (symlink_flag ? O_SYMLINK : O_NOFOLLOW));
}
int last_errno(void) { return errno; }
int own_probe(int create) { return ICBOpenOwnMirror(create, NULL, NULL, &detail); }
int foreign_probe(void) { return ICBOpenDestination(NO); }
int metric(int key) {
    switch (key) { case 0: return opens; case 1: return relative_opens;
        case 2: return sidecars; case 3: return creates; case 4: return chmods;
        case 5: return closes; default: return bad; }
}
const char *root_stage(void) { return detail.stage; }
int root_error(void) { return detail.error; }
'''
        code = (adapter + shared_function('static int ICOpenRemoteRootPath(') + '\n' +
                shared_function('static int ICOpenPinnedOwnCache(') + '\n' +
                'static int ' + function('ICBRootFailure') + '\n' +
                'static int ' + function('ICBDirectoryAtWithStatus') + '\n' +
                capabilities + own + '\n' + foreign + runner)
        path = Path(cls.build.name)
        (path / 'own.c').write_text(code)
        result = subprocess.run([compiler, '-std=c11', '-D_GNU_SOURCE', '-shared', '-fPIC',
                                 '-Wall', '-Wextra', '-Werror', str(path / 'own.c'),
                                 '-o', str(path / 'own.so')], capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError(result.stderr)
        cls.native = ctypes.CDLL(str(path / 'own.so'))
        cls.native.setup.argtypes = [ctypes.c_int] * 11
        cls.native.root_stage.restype = ctypes.c_char_p

    def setup_case(self, *, gate=1, root=0, error=0, owner=0, inode=0, device=0,
                   kind=0, root_owner=0, mode=0o700, sidecar=0, missing=0):
        self.native.setup(gate, root, error, owner, inode, device, kind,
                          root_owner, mode, sidecar, missing)

    def check_failure(self, stage, error):
        self.assertEqual(self.native.root_stage().decode(), stage)
        self.assertEqual(self.native.root_error(), error)
        self.assertEqual(self.native.metric(6), 0)

    def test_host_shim_rejects_any_with_nofollow_or_symlink_before_mirror(self):
        for symlink_flag in (0, 1):
            with self.subTest(symlink_flag=symlink_flag):
                self.setup_case()
                self.assertEqual(self.native.conflicting_probe(symlink_flag), -1)
                self.assertEqual(self.native.last_errno(), errno.EINVAL)
                self.assertEqual(self.native.metric(0), 1)
                self.assertEqual(sum(self.native.metric(i) for i in range(1, 5)), 0)
                self.assertEqual(self.native.metric(6), 0)

    def test_own_read_write_succeed_even_when_foreign_sidecar_denies(self):
        for create in (0, 1):
            with self.subTest(create=create):
                self.setup_case()
                self.assertEqual(self.native.own_probe(create), 12)
                self.assertEqual(self.native.metric(2), 0)
                self.assertEqual(self.native.metric(0), 1)
                self.assertEqual(self.native.metric(1), 1)
                self.assertEqual(self.native.metric(3), 0)
                self.assertEqual(self.native.metric(4), 0)
                self.assertEqual(self.native.metric(6), 0)
                self.assertEqual(self.native.root_stage(), b'ready')

    def test_gate_and_forged_shared_root_fail_before_io(self):
        for changes in ({'gate': 0}, {'root': 1}):
            with self.subTest(changes=changes):
                self.setup_case(**changes)
                self.assertEqual(self.native.own_probe(1), -1)
                self.check_failure('path', errno.EINVAL)
                self.assertEqual(sum(self.native.metric(i) for i in range(5)), 0)

    def test_cache_denial_symlink_missing_and_wrong_kind_never_open_mirror(self):
        for error in (errno.EACCES, errno.ELOOP, errno.ENOENT, errno.ENOTDIR,
                      errno.EINVAL, errno.ENOTSUP, errno.ENOSYS):
            with self.subTest(error=error):
                self.setup_case(error=error)
                self.assertEqual(self.native.own_probe(1), -1)
                self.check_failure('caches-open', error)
                self.assertEqual(self.native.metric(1), 0)
                self.assertEqual(self.native.metric(3), 0)
        self.setup_case(kind=1)
        self.assertEqual(self.native.own_probe(1), -1)
        self.check_failure('caches-open', errno.ENOTDIR)

    def test_cache_owner_and_device_inode_changes_fail_without_sidecar_fallback(self):
        for changes, error in (({'owner': 1}, errno.EPERM), ({'inode': 1}, errno.ESTALE),
                               ({'device': 1}, errno.ESTALE)):
            with self.subTest(changes=changes):
                self.setup_case(**changes, sidecar=1)
                self.assertEqual(self.native.own_probe(1), -1)
                self.check_failure('container-identity', error)
                self.assertEqual(self.native.metric(1), 0)
                self.assertEqual(self.native.metric(2), 0)
                self.assertEqual(self.native.metric(3), 0)

    def test_foreign_sidecar_denial_stops_before_library_even_if_own_pin_valid(self):
        self.setup_case()
        self.assertEqual(self.native.foreign_probe(), -1)
        self.assertEqual(self.native.metric(2), 1)
        self.assertEqual(self.native.metric(1), 0)
        self.setup_case(sidecar=1)
        self.assertEqual(self.native.foreign_probe(), 12)
        self.assertEqual(self.native.metric(2), 1)
        self.assertEqual(self.native.metric(1), 3)
        self.assertEqual(self.native.metric(6), 0)

    def test_own_mirror_owner_mode_and_create_policy_remain_enforced(self):
        self.setup_case(root_owner=1)
        self.assertEqual(self.native.own_probe(0), -1)
        self.check_failure('mirror-owner', errno.EPERM)
        self.setup_case(mode=0o755)
        self.assertEqual(self.native.own_probe(0), -1)
        self.check_failure('mirror-mode', errno.EPERM)
        self.assertEqual(self.native.metric(4), 0)
        self.setup_case(missing=1)
        self.assertEqual(self.native.own_probe(0), -1)
        self.check_failure('mirror-open', errno.ENOENT)
        self.assertEqual(self.native.metric(3), 0)
        self.setup_case(missing=1)
        self.assertEqual(self.native.own_probe(1), 12)
        self.assertEqual(self.native.metric(3), 1)
        self.assertEqual(self.native.metric(2), 0)
        self.assertEqual(self.native.metric(6), 0)


class RootSourceContracts(unittest.TestCase):
    def test_absolute_open_is_fullpath_any_nofollow_no_ancestor_walk_or_fallback(self):
        opened = function('ICBOpenAbsolute')
        self.assertRegex(opened, r'open\(path\.fileSystemRepresentation,\s*'
                         r'O_RDONLY\s*\|\s*O_DIRECTORY\s*\|\s*'
                         r'O_NOFOLLOW_ANY\s*\|\s*O_CLOEXEC\)')
        flags = re.search(r'\bopen\([^,]+,\s*([^;]+)\)', opened).group(1)
        self.assertNotRegex(flags, r'\b(?:O_NOFOLLOW|O_SYMLINK)\b')
        self.assertEqual(len(re.findall(r'\bopen\(', opened)), 1)
        self.assertNotRegex(opened, r'\bopenat\(|componentsSeparatedBy|for\s*\(|while\s*\(|'
                                   r'realpath|stringByResolvingSymlinksInPath|#if|#else')
        self.assertLess(opened.index('ICBAbsolute(path)'), opened.index('open('))
        self.assertLess(opened.index('if (fd < 0) return -1'), opened.index('fstat(fd, &st)'))
        self.assertIn('!S_ISDIR(st.st_mode)', opened)
        self.assertRegex(opened, r'close\(fd\);\s*errno = error;\s*return -1;')
        self.assertNotRegex(SOURCE, r'#\s*define\s+O_NOFOLLOW_ANY\s+0\b')

    def test_sidecar_validation_remains_descriptor_bounded(self):
        self.assertIn('ICBContainerMatchesWithError(container, NULL)', function('ICBContainerMatches'))
        check = function('ICBContainerMatchesWithError')
        self.assertIn('ICBDataAtWithError(container', check)
        self.assertIn('ICBMaxPlistBytes', check)
        self.assertIn('MCMMetadataIdentifier', check)
        self.assertIn('com.apple.mediaremoteui', check)
        self.assertIn('caseInsensitiveCompare:', check)
        self.assertIn('error ?: EINVAL', check)
        self.assertNotRegex(check, r'ICRootDirectory|ICBOpenAbsolute|contentsOfFile|realpath')

    def test_own_root_uses_shared_capability_not_foreign_sidecar(self):
        own = function('ICBOpenOwnMirror')
        self.assertIn('ICExpandedOwnCachePath()', own)
        self.assertIn('path isEqualToString:ICRootDirectoryPath()', own)
        self.assertNotRegex(own, r'ICRootDirectory\(|ICBValidateContainer\(|ICBFindContainer\(|'
                                r'ICBProxyContainer\(|ICBOpenDestination\(|ICBContainerMatches|'
                                r'ICBOpenAbsolute\(|\bmkdir(?:at)?\(')
        ordering = ('ICExpandedOwnCachePath()', 'if (!cachePath', '*gatePassed = YES',
                    'ICOpenExpandedOwnCache()', 'ICBDirectoryAtWithStatus(caches',
                    'close(caches)', 'st.st_uid != geteuid()', '*resolvedPath = path', '"ready", 0')
        positions = [own.index(token) for token in ordering]
        self.assertEqual(positions, sorted(positions))
        self.assertIn('ICBRootFailure(detail, "mirror-owner", EPERM)', own)
        self.assertIn('error == ESTALE || error == EPERM', own)
        self.assertNotRegex(own, r'\bfchmod\(|\bchown\(|\bfchown\(')
        destination = function('ICBOpenDestination')
        self.assertLess(destination.index('ICBContainerMatches(container)'),
                        destination.index('ICBDirectoryAt(container, "Library"'))
        self.assertIn('ICBContainerMatches(container)', function('ICBFindContainer'))
        self.assertIn('ICBContainerMatches(fd)', function('ICBValidateContainer'))

    def test_root_stage_emitters_are_closed_and_never_use_path_names(self):
        helpers = '\n'.join(function(name) for name in (
            'ICBOpenOwnMirror', 'ICBDirectoryAtWithStatus', 'ICExpandedReadMirrorWithStatus'))
        emitted = set(re.findall(r'ICBRootFailure\(detail, "([^"]+)"', helpers))
        emitted.update(re.findall(r'(?:ICBRootDiagnostic\)\{|rootStatus\s*=\s*\{)\s*"([^"]+)"', helpers))
        emitted.update(re.findall(r'(?:stage\s*=)\s*"(mirror-[^"]+)"', helpers))
        self.assertEqual(emitted, ROOT_STAGES - {'container-shape', 'container-open', 'library-open'})
        self.assertNotRegex(function('ICBRootStageName'), r'strerror|fileSystemRepresentation|lastPathComponent')
        error = function('ICBRootErrorName')
        self.assertNotRegex(error, r'strerror|NSLog|stringWithFormat|fileSystemRepresentation')

    def test_root_stage_name_has_only_internal_closed_literal_sources(self):
        # StageName converts a trusted internal C string, never a caller path.
        name = function('ICBRootStageName')
        self.assertRegex(name, r'return \[NSString stringWithUTF8String:'
                               r'detail\.stage \?: "not-attempted"\];')
        self.assertEqual(re.findall(r'\bdetail->stage\s*=\s*([^;]+);', SOURCE), ['stage'])
        self.assertNotRegex(SOURCE, r'\brootStatus\.stage\s*=|\bdetail\.stage\s*=')
        directory = function('ICBDirectoryAtWithStatus')
        dynamic = re.findall(r'ICBRootFailure\(detail,\s*([^,]+),', directory)
        self.assertTrue(dynamic)
        self.assertTrue(all(value == 'stage' or re.fullmatch(r'"mirror-(?:open|create)"', value)
                            for value in dynamic))
        self.assertEqual(re.findall(r'(?:\*stage|\bstage)\s*=\s*([^;]+);', directory),
                         ['"mirror-stat"', '"mirror-mode"'])
        own = function('ICBOpenOwnMirror')
        arguments = re.findall(r'ICBRootFailure\(detail,\s*([^,]+),', own)
        self.assertTrue(arguments)
        for argument in arguments:
            with self.subTest(argument=argument):
                self.assertRegex(argument, r'^"[a-z-]+"$')
                self.assertIn(argument[1:-1], ROOT_STAGES)
        for report in ('ICBRequestStatus', 'ICBReadStatus'):
            self.assertIn('ICBRootStageName(root)', function(report))
            self.assertIn('ICBRootErrorName(root.error)', function(report))
            self.assertNotRegex(function(report), r'strerror|fileSystemRepresentation|'
                                                 r'stringWithFormat|@\(root\.error\)')

    def test_relay_and_preferences_agree_on_all_five_schema3_categories(self):
        expected = {'requestRootStage': ROOT_STAGES, 'readRootStage': ROOT_STAGES,
                    'requestRootError': ROOT_ERRORS, 'readRootError': ROOT_ERRORS,
                    'readStage': READ_STAGES}
        preferences = (ROOT / 'prefs/ICExpandedListController.m').read_text()
        for label, source in [('relay', function('ICBRelayStatus')), ('prefs', preferences)]:
            with self.subTest(consumer=label):
                tables = re.findall(r'NSDictionary\s*\*categories\s*=\s*@\{([\s\S]*?)\};', source)
                self.assertEqual(len(tables), 1)
                pairs = re.findall(r'@"(\w+)"\s*:\s*@\[([^\]]*)\]', tables[0])
                self.assertCountEqual([key for key, _ in pairs], expected)
                for key, array in pairs:
                    self.assertCountEqual(re.findall(r'@"([^\"]+)"', array), expected[key])

    def test_request_root_failure_returns_before_lock_write_or_notification(self):
        request = function('ICExpandedRequestMirrorWithStatus')
        root_failure = request.index('if (root < 0) return ICBRequestStatus(')
        self.assertLess(root_failure, request.index('ICBLock(root, YES)'))
        self.assertLess(root_failure, request.index('ICBAtomicPlist(root,'))
        self.assertLess(root_failure, request.index('notify_post('))
        self.assertIn('ICBRequestOpenRoot : ICBRequestGate, NO, NO, rootStatus)', request)
        reader = function('ICExpandedReadMirrorWithStatus')
        self.assertLess(reader.index('if (root < 0) return ICBReadStatus('),
                        reader.index('ICBReadEndpoint(root)'))
        self.assertIn('ICBOpenOwnMirror(NO, &path, NULL, &rootStatus)', reader)
        self.assertNotRegex(reader, r'mkdir|fchmod|ICBLock\(root, YES\)|notify_post|ICBAtomicPlist')


if __name__ == '__main__':
    unittest.main()
