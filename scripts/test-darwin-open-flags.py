#!/usr/bin/env python3
"""Extract production openers, compile real C at -O0/-O2, model Darwin flags.

This is a Linux/iSH semantic shim, NOT Darwin kernel execution. XNU
xnu-8792.61.2 bsd/vfs/vfs_vnops.c:415 rejects ANY with NOFOLLOW or SYMLINK
before lookup. The local component walk supplies symlink fixtures only; it
neither proves Darwin atomicity/sandbox behavior nor becomes production code.
Only NSString type/access/normalization are adapted; opener C is extracted.
Run: python3 [-O] scripts/test-darwin-open-flags.py (no Python assert).
"""
import ctypes
import errno
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {name: (ROOT / path).read_text() for name, path in (
    ('ICOpenRemoteRootPath', 'Shared/ICShared.m'),
    ('ICBOpenAbsolute', 'src/ICExpandedBridge.m'),
    ('ICDBOpenAbsolute', 'src/ICDecorationBridge.m'))}
NAMES = tuple(SOURCES)
TOKENS = r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]'


def extract(source, name):
    match = re.search(r'\bstatic int ' + name + r'\([^;{}]*\)\s*\{', source)
    if not match:
        raise ValueError('Missing production function ' + name)
    brace = source.index('{', match.start())
    depth = 0
    for token in re.finditer(TOKENS, source[brace:]):
        if token[0] == '{':
            depth += 1
        elif token[0] == '}':
            depth -= 1
            if depth == 0:
                return source[match.start():brace + token.end()]
    raise ValueError('Unbalanced function ' + name)


def c_opener(name):
    body = extract(SOURCES[name], name)
    # No flag, branch, stat, close, or errno expression is translated.
    if name != NAMES[0]:
        body = body.replace('NSString *path', 'const char *path')
        body = body.replace('path.fileSystemRepresentation', 'path')
        body = body.replace(name.replace('OpenAbsolute', 'Absolute') + '(path)',
                            'fixture_absolute(path)')
    return body


ADAPTER = r'''
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
/* Preserve host constants; production and shim below use Darwin bit values. */
enum { HOST_DIR = O_DIRECTORY, HOST_NOFOLLOW = O_NOFOLLOW,
       HOST_CLOEXEC = O_CLOEXEC };
#undef O_DIRECTORY
#undef O_NOFOLLOW
#undef O_CLOEXEC
#undef O_NOFOLLOW_ANY
#undef O_SYMLINK
#define O_DIRECTORY 0x00100000
#define O_NOFOLLOW 0x00000100
#define O_CLOEXEC 0x01000000
#define O_SYMLINK 0x00200000
#ifndef TEST_NO_ANY
#define O_NOFOLLOW_ANY 0x20000000
#endif
#define ANY_BIT 0x20000000
static int opens, lookups, stats, closes, weak, last_flags, saved_error, cloexec;
static int open_error, stat_error_at, kind_at, wrong_owner;
static char last_path[PATH_MAX];
static struct stat fixture_pin;
static const char *fixture_absolute(const char *path) {
    /* Foundation is NOT executed. Fixtures are already canonical absolute paths. */
    return path && path[0] == '/' ? path : NULL;
}
static int fixture_walk(const char *path) {
    char copy[PATH_MAX];
    if (strlen(path) >= sizeof(copy)) { errno = ENAMETOOLONG; return -1; }
    strcpy(copy, path);
    int fd = open("/", O_RDONLY | HOST_DIR | HOST_CLOEXEC);
    if (fd < 0) return -1;
    char *save = NULL;
    for (char *part = strtok_r(copy, "/", &save); part;
         part = strtok_r(NULL, "/", &save)) {
        struct stat st;
        if (fstatat(fd, part, &st, AT_SYMLINK_NOFOLLOW) < 0) {
            int e = errno; close(fd); errno = e; return -1;
        }
        if (S_ISLNK(st.st_mode)) { close(fd); errno = ELOOP; return -1; }
        int next = openat(fd, part, O_RDONLY | HOST_DIR | HOST_NOFOLLOW | HOST_CLOEXEC);
        int e = errno; close(fd);
        if (next < 0) { errno = e; return -1; }
        fd = next;
    }
    return fd;
}
static int shim_open(const char *path, int flags) {
    opens++; last_flags = flags;
    snprintf(last_path, sizeof(last_path), "%s", path);
    /* Exact XNU conflict ordering: no lookup or stat before EINVAL. */
    if ((flags & ANY_BIT) && (flags & (O_NOFOLLOW | O_SYMLINK))) {
        errno = EINVAL; return -1;
    }
    if (!(flags & ANY_BIT)) weak++;
    if (open_error) { errno = open_error; return -1; }
    lookups++;
    if (flags & ANY_BIT) return fixture_walk(path);
    /* Deliberately allow a weak control: final-only NOFOLLOW follows ancestors. */
    return open(path, O_RDONLY | HOST_DIR | HOST_CLOEXEC |
                      ((flags & O_NOFOLLOW) ? HOST_NOFOLLOW : 0));
}
static int shim_fstat(int fd, struct stat *st) {
    stats++;
    if (stats == stat_error_at) { errno = EIO; return -1; }
    int result = fstat(fd, st);
    if (!result && stats == kind_at) st->st_mode = S_IFREG | 0600;
    if (!result && wrong_owner) st->st_uid = geteuid() + 1;
    return result;
}
static int shim_close(int fd) {
    closes++; int result = close(fd); errno = EBADF; return result;
}
static int finish(int fd) {
    saved_error = fd < 0 ? errno : 0;
    if (fd < 0) return 0;
    cloexec = !!(fcntl(fd, F_GETFD) & FD_CLOEXEC);
    close(fd); return 1;
}
void setup(int error, int stat_at, int kind, int owner) {
    opens = lookups = stats = closes = weak = last_flags = saved_error = cloexec = 0;
    last_path[0] = '\0'; open_error = error; stat_error_at = stat_at;
    kind_at = kind; wrong_owner = owner; errno = 0;
}
int metric(int key) {
    switch (key) {
        case 0: return saved_error; case 1: return opens; case 2: return lookups;
        case 3: return stats; case 4: return closes; case 5: return weak;
        case 6: return last_flags; case 7: return cloexec; default: return -1;
    }
}
const char *opened_path(void) { return last_path; }
int prepare_pin(const char *path, int changed) {
    if (stat(path, &fixture_pin)) return 0;
    if (changed == 1) fixture_pin.st_ino++;
    if (changed == 2) fixture_pin.st_dev++;
    return 1;
}
#define open shim_open
#define fstat shim_fstat
#define close shim_close
'''


def translation_unit(no_any=False):
    bodies, cases = [], []
    for index, name in enumerate(NAMES[:1] if no_any else NAMES):
        body = c_opener(name)
        bodies.append(body)
        arg = 'path, strlen(path)' if index == 0 else 'path'
        cases.append('case %d: return finish(%s(%s));' % (index, name, arg))
        if no_any:
            continue
        for variant, flag in enumerate(('O_NOFOLLOW', 'O_SYMLINK'), 1):
            renamed = name + '_legacy_' + str(variant)
            legacy = body.replace(name + '(', renamed + '(', 1)
            legacy, count = re.subn(r'(O_NOFOLLOW_ANY)(\s*\|\s*O_CLOEXEC)',
                                   r'\1 | ' + flag + r'\2', legacy)
            if count != 1:
                raise ValueError('Cannot construct exact one-flag legacy variant ' + name)
            bodies.append(legacy)
            cases.append('case %d: return finish(%s(%s));' %
                         (3 * variant + index, renamed, arg))
    bodies.append(extract(SOURCES[NAMES[0]], 'ICOpenPinnedOwnCache'))
    cases.append('case 9: return finish(ICOpenPinnedOwnCache(path, strlen(path), &fixture_pin));')
    # The raw weak-control case validates fixture sensitivity, never production.
    cases.append('case 10: return finish(open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC));')
    return ADAPTER + '\n'.join(bodies) + '\nint run(int which, const char *path) { switch (which) {\n' + '\n'.join(cases) + '\ndefault: return 0; } }\n'


class ProductionSourceContracts(unittest.TestCase):
    def test_three_openers_have_exact_safe_flags_and_one_fullpath_open(self):
        for name in NAMES:
            with self.subTest(opener=name):
                body = extract(SOURCES[name], name)
                flags = re.findall(r'\bopen\([^,]+,\s*([^;]+)\);', body)
                self.assertEqual(len(flags), 1)
                self.assertEqual(re.sub(r'\s+', '', flags[0]),
                                 'O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC')
                self.assertNotRegex(body, r'\b(?:openat|realpath|mkdir|fchmod|chown)\s*\(|'
                                    r'O_CREAT|O_RDWR|O_WRONLY|stringByResolvingSymlinks')
                self.assertLess(body.index('if (fd < 0) return -1;'), body.index('fstat(fd, &st)'))
                self.assertIn('!S_ISDIR(st.st_mode)', body)
                self.assertNotRegex(SOURCES[name], r'#\s*define\s+O_NOFOLLOW_ANY\s+0\b')

    def test_only_shared_has_explicit_missing_sdk_fail_closed_branch(self):
        shared = extract(SOURCES[NAMES[0]], NAMES[0])
        self.assertIn('#if defined(O_NOFOLLOW_ANY)', shared)
        self.assertIn('errno = ENOTSUP; return -1;', shared)
        for name in NAMES[1:]:
            body = extract(SOURCES[name], name)
            self.assertNotRegex(body, r'#\s*(?:if|else)|\b(?:for|while)\s*\(')
            self.assertLess(body.index(name.replace('OpenAbsolute', 'Absolute') + '(path)'),
                            body.index('open('))

    def test_shared_pin_still_requires_directory_owner_device_and_inode(self):
        body = extract(SOURCES[NAMES[0]], 'ICOpenPinnedOwnCache')
        for token in ('ICOpenRemoteRootPath(path, length)', '!S_ISDIR(st.st_mode)',
                      'st.st_uid != geteuid()', 'st.st_dev != pin->st_dev',
                      'st.st_ino != pin->st_ino', 'ESTALE', 'close(fd); errno = error;'):
            self.assertIn(token, body)


class ExtractedProductionC(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('A native C compiler is required; do not silently skip this regression')
        cls.build = tempfile.TemporaryDirectory(prefix='ic-darwin-flags-build-')
        cls.addClassCleanup(cls.build.cleanup)
        cls.libs, cls.no_any = [], []
        for opt in ('-O0', '-O2'):
            for missing in (False, True):
                base = Path(cls.build.name) / (opt[1:] + ('-no-any' if missing else ''))
                base.with_suffix('.c').write_text(translation_unit(missing))
                args = [compiler, '-std=c11', '-D_GNU_SOURCE', opt, '-shared', '-fPIC',
                        '-Wall', '-Wextra', '-Werror', '-Wno-unused-function']
                if missing:
                    args.append('-DTEST_NO_ANY=1')
                result = subprocess.run(args + [str(base.with_suffix('.c')), '-o',
                                        str(base.with_suffix('.so'))],
                                        capture_output=True, text=True, timeout=60)
                if result.returncode:
                    raise RuntimeError('%s missing=%s:\n%s' % (opt, missing, result.stderr))
                lib = ctypes.CDLL(str(base.with_suffix('.so')))
                lib.setup.argtypes = [ctypes.c_int] * 4
                lib.run.argtypes = [ctypes.c_int, ctypes.c_char_p]
                lib.metric.argtypes = [ctypes.c_int]
                lib.opened_path.restype = ctypes.c_char_p
                lib.prepare_pin.argtypes = [ctypes.c_char_p, ctypes.c_int]
                (cls.no_any if missing else cls.libs).append((opt, lib))

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='ic-darwin-flags-fixture-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.path = self.base / 'container' / 'Library' / 'Caches' / 'mirror'
        self.path.mkdir(parents=True, mode=0o700)

    def run_case(self, lib, which, path=None, *, error=0, stat_at=0, kind=0, owner=0):
        lib.setup(error, stat_at, kind, owner)
        return lib.run(which, os.fsencode(self.path if path is None else path))

    def metrics(self, lib):
        return tuple(lib.metric(i) for i in range(8))

    def test_fixed_three_openers_succeed_readonly_directory_cloexec_once(self):
        for opt, lib in self.libs:
            for which, name in enumerate(NAMES):
                with self.subTest(opt=opt, opener=name):
                    self.assertEqual(self.run_case(lib, which), 1)
                    self.assertEqual(self.metrics(lib), (0, 1, 1, 1, 0, 0, 0x21100000, 1))
                    self.assertEqual(lib.opened_path(), os.fsencode(self.path))

    def test_exact_old_and_symlink_variants_fail_einval_before_lookup(self):
        for opt, lib in self.libs:
            for which in range(3, 9):
                for path in (self.path, self.base / 'missing'):
                    # Even injected denial loses to XNU's pre-lookup conflict.
                    for injected in (0, errno.EACCES):
                        with self.subTest(opt=opt, variant=which, path=path, injected=injected):
                            self.assertEqual(self.run_case(lib, which, path, error=injected), 0)
                            self.assertEqual(self.metrics(lib)[:6], (errno.EINVAL, 1, 0, 0, 0, 0))

    def test_symlink_at_each_fixture_component_rejected_without_retry(self):
        components = [self.base / 'container', self.base / 'container/Library',
                      self.base / 'container/Library/Caches', self.path]
        for component in components:
            backup = component.with_name(component.name + '-saved')
            component.rename(backup)
            component.symlink_to(backup.name, target_is_directory=True)
            try:
                for opt, lib in self.libs:
                    # Final-only NOFOLLOW really follows ancestor links in this fixture.
                    if component != self.path:
                        self.assertEqual(self.run_case(lib, 10), 1)
                        self.assertEqual(lib.metric(5), 1)
                    for which, name in enumerate(NAMES):
                        with self.subTest(opt=opt, opener=name, component=component.name):
                            self.assertEqual(self.run_case(lib, which), 0)
                            self.assertEqual(self.metrics(lib)[:6], (errno.ELOOP, 1, 1, 0, 0, 0))
            finally:
                component.unlink()
                backup.rename(component)

    def test_open_errors_including_unsupported_never_trigger_weak_fallback(self):
        errors = (errno.EINVAL, errno.ENOTSUP, errno.ENOSYS, errno.EACCES,
                  errno.EPERM, errno.ENOENT, errno.ELOOP, errno.ENOTDIR,
                  errno.ESTALE, errno.EIO, errno.EMFILE)
        for opt, lib in self.libs:
            for which, name in enumerate(NAMES):
                for error in errors:
                    with self.subTest(opt=opt, opener=name, error=error):
                        self.assertEqual(self.run_case(lib, which, error=error), 0)
                        self.assertEqual(self.metrics(lib)[:6], (error, 1, 0, 0, 0, 0))

    def test_real_missing_and_regular_file_rejected_by_all_three_openers(self):
        regular = self.base / 'regular'
        regular.write_bytes(b'not a directory')
        for opt, lib in self.libs:
            for which, name in enumerate(NAMES):
                for path, error in ((self.base / 'missing', errno.ENOENT),
                                    (regular, errno.ENOTDIR)):
                    with self.subTest(opt=opt, opener=name, path=path):
                        self.assertEqual(self.run_case(lib, which, path), 0)
                        self.assertEqual(self.metrics(lib)[:6], (error, 1, 1, 0, 0, 0))

    def test_stat_failure_and_nondirectory_close_once_preserve_error(self):
        for opt, lib in self.libs:
            for which, name in enumerate(NAMES):
                for changes, error in (({'stat_at': 1}, errno.EIO), ({'kind': 1}, errno.ENOTDIR)):
                    with self.subTest(opt=opt, opener=name, changes=changes):
                        self.assertEqual(self.run_case(lib, which, **changes), 0)
                        self.assertEqual(self.metrics(lib)[:6], (error, 1, 1, 1, 1, 0))

    def test_missing_sdk_any_fails_closed_without_open_at_both_optimizations(self):
        for opt, lib in self.no_any:
            with self.subTest(opt=opt):
                self.assertEqual(self.run_case(lib, 0), 0)
                self.assertEqual(self.metrics(lib)[:6], (errno.ENOTSUP, 0, 0, 0, 0, 0))

    def test_pin_owner_inode_device_type_and_stat_gates_remain_enforced(self):
        for opt, lib in self.libs:
            self.assertEqual(lib.prepare_pin(os.fsencode(self.path), 0), 1)
            self.assertEqual(self.run_case(lib, 9), 1)
            self.assertEqual(lib.metric(3), 2)
            for changes, error in (({'owner': 1}, errno.EPERM), ({'stat_at': 2}, errno.EIO),
                                   ({'kind': 2}, errno.ENOTDIR)):
                with self.subTest(opt=opt, changes=changes):
                    self.assertEqual(self.run_case(lib, 9, **changes), 0)
                    self.assertEqual(lib.metric(0), error)
                    self.assertEqual(lib.metric(4), 1)
                    self.assertEqual(lib.metric(5), 0)
            for changed in (1, 2):
                with self.subTest(opt=opt, pin_change=changed):
                    self.assertEqual(lib.prepare_pin(os.fsencode(self.path), changed), 1)
                    self.assertEqual(self.run_case(lib, 9), 0)
                    self.assertEqual(self.metrics(lib)[:6], (errno.ESTALE, 1, 1, 2, 1, 0))


if __name__ == '__main__':
    unittest.main()
