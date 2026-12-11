#!/usr/bin/env python3
"""Root access regression: source contracts and syscall-shim C execution.

Executes the production pure-C directory helper and errno switch with scripted
syscalls, NOT Darwin open(), O_NOFOLLOW_ANY, a sandbox, Objective-C, or a device.
The shim deliberately does not model kernel symlink/sandbox enforcement. Source
contracts cover those flags and pinned-descriptor ordering; deployment still
requires real Darwin validation. No device/network/git operations are performed.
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


class RootSourceContracts(unittest.TestCase):
    def test_absolute_open_is_fullpath_any_nofollow_no_ancestor_walk_or_fallback(self):
        opened = function('ICBOpenAbsolute')
        self.assertRegex(opened, r'open\(path\.fileSystemRepresentation,\s*'
                         r'O_RDONLY\s*\|\s*O_DIRECTORY\s*\|\s*O_NOFOLLOW\s*\|\s*'
                         r'O_NOFOLLOW_ANY\s*\|\s*O_CLOEXEC\)')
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

    def test_own_root_uses_one_verified_container_and_pinned_ancestors(self):
        own = function('ICBOpenOwnMirror')
        self.assertIn('ICBAbsolute(ICRootDirectoryPath())', own)
        self.assertNotRegex(own, r'ICRootDirectory\(|ICBValidateContainer\(|ICBFindContainer\(|'
                                r'ICBProxyContainer\(|ICBOpenDestination\(|\bmkdir(?:at)?\(')
        self.assertEqual(own.count('ICBOpenAbsolute(containerPath)'), 1)
        self.assertIn('ICBContainerID(containerPath.lastPathComponent)', own)
        self.assertIn('containerPath.stringByDeletingLastPathComponent isEqualToString:ICBApplicationRoot', own)
        self.assertIn('ICBDirectoryAtWithStatus(caches, ICBMirrorName.fileSystemRepresentation, create, YES, detail)', own)
        ordering = ('ICBOpenAbsolute(containerPath)', 'ICBContainerMatchesWithError(container, &error)',
                    'ICBDirectoryAt(container, "Library", NO, NO)', 'close(container)',
                    'ICBDirectoryAt(library, "Caches", NO, NO)', 'close(library)',
                    'ICBDirectoryAtWithStatus(caches', 'close(caches)', 'st.st_uid != geteuid()',
                    '*resolvedPath = path', '"ready", 0')
        # Container may be closed earlier only on failed identity validation.
        positions = [own.index(token) if token != 'close(container)' else
                     own.index(token, own.index('int library =')) for token in ordering]
        self.assertEqual(positions, sorted(positions))
        self.assertIn('ICBRootFailure(detail, "mirror-owner", EPERM)', own)
        self.assertNotRegex(own, r'\bfchmod\(|\bchown\(|\bfchown\(')

    def test_root_stage_emitters_are_closed_and_never_use_path_names(self):
        helpers = '\n'.join(function(name) for name in (
            'ICBOpenOwnMirror', 'ICBDirectoryAtWithStatus', 'ICExpandedReadMirrorWithStatus'))
        emitted = set(re.findall(r'ICBRootFailure\(detail, "([^"]+)"', helpers))
        emitted.update(re.findall(r'(?:ICBRootDiagnostic\)\{|rootStatus\s*=\s*\{)\s*"([^"]+)"', helpers))
        emitted.update(re.findall(r'(?:stage\s*=)\s*"(mirror-[^"]+)"', helpers))
        self.assertEqual(emitted, ROOT_STAGES)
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
