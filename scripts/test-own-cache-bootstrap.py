#!/usr/bin/env python3
"""Focused C and source-contract tests for own-cache bootstrap/recovery.

The native tests include the production ICOwnCacheBootstrap.h directly and run
its helpers at -O0/-O2, including terminal EINVAL from a first cache open.
Runtime/UI behavior is checked only as source structure; this does not execute
Darwin kernel open(), Objective-C, UIKit, timers, Foundation, or device APIs.
Run: python3 [-O] scripts/test-own-cache-bootstrap.py
"""
import ctypes
import errno
import math
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = ROOT / 'Shared/ICOwnCacheBootstrap.h'
SHARED = (ROOT / 'Shared/ICShared.m').read_text()
SHARED_H = (ROOT / 'Shared/ICShared.h').read_text()
RUNTIME = (ROOT / 'src/ICExpandedRuntime.m').read_text()


def function(source, signature):
    start = source.index(signature)
    end = source.index('\n}', start) + 2
    return source[start:end]


BOOTSTRAP = function(SHARED, 'BOOL ICUseExpandedRemoteStore(')
STATUS_GETTER = function(SHARED, 'ICOwnCacheInitStatus ICExpandedOwnCacheInitializationStatus(')
REQUEST = function(RUNTIME, 'static void ICXRequestStore(')
READ = function(RUNTIME, 'static void ICXReadStore(void) {')
ACTIVATE = function(RUNTIME, 'static void ICXActivateStore(')
TRY_OWN = function(RUNTIME, 'static BOOL ICXTryOwnCache(')
START = function(RUNTIME, 'static void ICXStart(')
PUBLISH = function(RUNTIME, 'static void ICXPublishDiagnostics(')


class NativeBootstrapHeader(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise unittest.SkipTest('No native C compiler; source contracts still run.')
        cls.tmp = tempfile.TemporaryDirectory(prefix='ic-own-cache-bootstrap-')
        cls.addClassCleanup(cls.tmp.cleanup)
        source = Path(cls.tmp.name) / 'bootstrap.c'
        source.write_text(r'''#include <math.h>
#include "ICOwnCacheBootstrap.h"
unsigned stage_count(void) { return ICOCStageCount; }
unsigned error_count(void) { return ICOCErrorCount; }
unsigned max_attempts(void) { return ICOC_MAX_ATTEMPTS; }
unsigned stage_open(void) { return ICOCOpen; }
unsigned stage_stat(void) { return ICOCStat; }
const char *stage_name(unsigned n) { return ICOCStageName(n); }
const char *error_name(unsigned n) { return ICOCErrorName(n); }
unsigned classify(int e) { return ICOCClassifyErrno(e); }
int retryable(unsigned s, int e) { return ICOCCanRetry(s, e); }
double deadline(unsigned a, double n, int r) { return ICOCRetryDeadline(a, n, r); }
int due(unsigned a, double d, double n) { return ICOCRetryDue(a, d, n); }
''')
        cls.libs = []
        for opt in ('-O0', '-O2'):
            output = Path(cls.tmp.name) / (opt[1:] + '.so')
            result = subprocess.run([
                compiler, '-std=c11', opt, '-Wall', '-Wextra', '-Werror',
                '-shared', '-fPIC', '-I', str(HEADER.parent), str(source),
                '-lm', '-o', str(output)], capture_output=True, text=True)
            if result.returncode:
                raise RuntimeError('Bootstrap C compile %s failed:\n%s' % (opt, result.stderr))
            lib = ctypes.CDLL(str(output))
            for name in ('stage_count', 'error_count', 'max_attempts', 'stage_open', 'stage_stat'):
                getattr(lib, name).restype = ctypes.c_uint
            for name in ('stage_name', 'error_name'):
                getattr(lib, name).argtypes = [ctypes.c_uint]
                getattr(lib, name).restype = ctypes.c_char_p
            lib.classify.argtypes = [ctypes.c_int]
            lib.classify.restype = ctypes.c_uint
            lib.retryable.argtypes = [ctypes.c_uint, ctypes.c_int]
            lib.retryable.restype = ctypes.c_int
            lib.deadline.argtypes = [ctypes.c_uint, ctypes.c_double, ctypes.c_int]
            lib.deadline.restype = ctypes.c_double
            lib.due.argtypes = [ctypes.c_uint, ctypes.c_double, ctypes.c_double]
            lib.due.restype = ctypes.c_int
            cls.libs.append(lib)

    def test_stage_and_error_names_are_closed_and_ordered(self):
        stages = ('not-attempted', 'actor-thread', 'actor-process', 'actor-bundle',
                  'home-unavailable', 'cache-url', 'home-shape', 'cache-relationship',
                  'path-encoding', 'cache-open', 'cache-stat', 'cache-type', 'cache-owner',
                  'cache-identity', 'unsupported', 'ready', 'already-pinned', 'foundation-exception')
        errors = ('none', 'denied', 'missing', 'symlink', 'not-directory', 'invalid',
                  'changed', 'io', 'resource', 'unsupported', 'other')
        for lib in self.libs:
            self.assertEqual(lib.stage_count(), len(stages))
            self.assertEqual(lib.error_count(), len(errors))
            self.assertEqual([lib.stage_name(i).decode() for i in range(len(stages))], list(stages))
            self.assertEqual([lib.error_name(i).decode() for i in range(len(errors))], list(errors))
            self.assertIsNone(lib.stage_name(len(stages)))
            self.assertIsNone(lib.error_name(len(errors)))

    def test_errno_classification_maps_known_classes_and_unknown(self):
        expected = {
            0: 0,
            errno.EACCES: 1, errno.EPERM: 1,
            errno.ENOENT: 2, errno.ELOOP: 3, errno.ENOTDIR: 4,
            errno.EINVAL: 5, errno.ENAMETOOLONG: 5,
            errno.ESTALE: 6, errno.EIO: 7,
            errno.EMFILE: 8, errno.ENFILE: 8, errno.ENOMEM: 8,
            errno.EAGAIN: 8, errno.EINTR: 8, errno.EBUSY: 8,
            errno.ENOTSUP: 9, 123456: 10,
        }
        for lib in self.libs:
            for error, category in expected.items():
                with self.subTest(optimization='O0/O2', error=error):
                    self.assertEqual(lib.classify(error), category)

    def test_retry_policy_is_exact_stage_and_errno_whitelist(self):
        allowed = {errno.ENOENT, errno.EACCES, errno.EPERM, errno.EIO,
                   errno.EMFILE, errno.ENFILE, errno.ENOMEM, errno.EAGAIN,
                   errno.EINTR, errno.EBUSY}
        for lib in self.libs:
            open_stage, stat_stage = lib.stage_open(), lib.stage_stat()
            for stage in range(lib.stage_count() + 2):
                for error in range(-1, 256):
                    expected = int(stage in (open_stage, stat_stage) and error in allowed)
                    self.assertEqual(lib.retryable(stage, error), expected,
                                     'stage=%d errno=%d' % (stage, error))

    def test_first_cache_open_invalid_is_terminal_not_a_retryable_attempt(self):
        for lib in self.libs:
            self.assertEqual(lib.stage_name(lib.stage_open()), b'cache-open')
            self.assertEqual(lib.error_name(lib.classify(errno.EINVAL)), b'invalid')
            retryable = lib.retryable(lib.stage_open(), errno.EINVAL)
            self.assertEqual(retryable, 0)
            self.assertEqual(lib.deadline(1, 100.0, retryable), 0.0)
            self.assertEqual(lib.due(1, 0.0, 1000.0), 0)

    def test_bounded_attempts_backoff_and_terminal_state(self):
        delays = (1, 2, 4, 8, 16, 30)
        for lib in self.libs:
            self.assertEqual(lib.max_attempts(), 7)
            for attempt, delay in enumerate(delays, 1):
                deadline = lib.deadline(attempt, 100.25, 1)
                self.assertAlmostEqual(deadline, 100.25 + delay, places=9)
                self.assertEqual(lib.due(attempt, deadline, 100.25), 0)
                self.assertEqual(lib.due(attempt, deadline, deadline - 0.001), 0)
                self.assertEqual(lib.due(attempt, deadline, deadline), 1)
            for attempts in (0, 7, 8, 100):
                self.assertEqual(lib.deadline(attempts, 100.0, 1), 0.0)
                self.assertEqual(lib.due(attempts, 200.0, 300.0), 0)
            self.assertEqual(lib.deadline(1, 100.0, 0), 0.0)
            self.assertEqual(lib.due(1, 0.0, 300.0), 0)

    def test_retry_clock_rejects_nan_infinity_and_negative_values(self):
        bad = (float('nan'), float('inf'), float('-inf'), -1.0)
        for lib in self.libs:
            for now in bad:
                self.assertEqual(lib.deadline(1, now, 1), 0.0)
                self.assertEqual(lib.due(1, 101.0, now), 0)
            for deadline in (float('nan'), float('inf'), float('-inf'), 0.0, -1.0):
                self.assertEqual(lib.due(1, deadline, 1000.0), 0)

    def test_simulated_timer_waits_until_deadline_and_stops_after_seventh_attempt(self):
        # The schedule is driven exclusively by the production C helper. The
        # timer poll cadence is modeled; runtime/UIKit execution is not claimed.
        for lib in self.libs:
            attempts = 1
            now = 10.0
            observed_delays = []
            while attempts < lib.max_attempts():
                deadline = lib.deadline(attempts, now, 1)
                observed_delays.append(round(deadline - now))
                self.assertEqual(lib.due(attempts, deadline, now), 0)
                self.assertEqual(lib.due(attempts, deadline, deadline - 0.25), 0)
                polls = 0
                while now < deadline:
                    now += 0.25
                    polls += 1
                    if now < deadline:
                        self.assertEqual(lib.due(attempts, deadline, now), 0)
                self.assertGreaterEqual(polls, 4)
                self.assertEqual(lib.due(attempts, deadline, now), 1)
                attempts += 1
            self.assertEqual(attempts, 7)
            self.assertEqual(observed_delays, [1, 2, 4, 8, 16, 30])
            self.assertEqual(lib.deadline(attempts, now, 1), 0.0)
            self.assertEqual(lib.due(attempts, now, now + 1000.0), 0)


class SourceRecoveryContracts(unittest.TestCase):
    def test_initializer_actor_gate_precedes_lock_and_status_is_struct_zeroed(self):
        lock = BOOTSTRAP.index('pthread_mutex_lock(&ICOwnCacheMutex)')
        for gate in ('NSThread.isMainThread', 'processName', 'bundleIdentifier'):
            self.assertLess(BOOTSTRAP.index(gate), lock)
        self.assertIn('ICOwnCacheInitStatus status = {0};', BOOTSTRAP)
        self.assertIn('status.stage = gate;', BOOTSTRAP)
        self.assertIn('ICOwnCacheLastInitialization = status;', BOOTSTRAP)
        attempts = re.sub(r'\s+', '', BOOTSTRAP.split('status.attempts =', 1)[1].split(';', 1)[0])
        self.assertEqual(attempts, '(gate==ICOCNotAttempted&&ICOwnCacheFD<0&&'
                         'ICOwnCacheLastInitialization.attempts<ICOC_MAX_ATTEMPTS)?'
                         'ICOwnCacheLastInitialization.attempts+1:ICOwnCacheLastInitialization.attempts')
        self.assertIn('ICOC_MAX_ATTEMPTS', BOOTSTRAP)
        self.assertLess(BOOTSTRAP.index('gate != ICOCNotAttempted'), BOOTSTRAP.index('NSHomeDirectory()'))
        self.assertIn('FOUNDATION_EXPORT ICOwnCacheInitStatus ICExpandedOwnCacheInitializationStatus(void);', SHARED_H)
        self.assertIn('return status;', STATUS_GETTER)
        self.assertLess(STATUS_GETTER.index('pthread_mutex_lock'), STATUS_GETTER.index('pthread_mutex_unlock'))

    def test_initialization_keeps_no_create_no_fallback_and_pinned_identity_contract(self):
        self.assertIn('create:NO error:&foundationError', BOOTSTRAP)
        self.assertNotRegex(BOOTSTRAP, r'\bmkdir\s*\(|create\s*:\s*YES|O_CREAT')
        self.assertNotRegex(BOOTSTRAP, r'getenv\s*\(|ICRootDirectory\s*\(|ICWithStore\s*\(')
        self.assertIn('ICCanonicalOwnCache(homePath, cachePath, canonical)', BOOTSTRAP)
        opener = function(SHARED, 'static int ICOpenRemoteRootPath(')
        self.assertIn('O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC', opener)
        self.assertNotRegex(opener, r'\b(?:O_NOFOLLOW|O_SYMLINK)\b')
        self.assertEqual(len(re.findall(r'\bopen\(', opener)), 1)
        self.assertIn('fstat(fd, &st)', opener)
        self.assertIn('!S_ISDIR(st.st_mode)', opener)
        self.assertIn('errno = ENOTSUP; return -1;', opener)
        self.assertNotRegex(opener, r'openat\s*\(|O_CREAT|realpath\s*\(')
        pinned = function(SHARED, 'static int ICOpenPinnedOwnCache(')
        for token in ('st.st_uid != geteuid()', 'st.st_dev != pin->st_dev',
                      'st.st_ino != pin->st_ino', 'ESTALE'):
            self.assertIn(token, pinned)
        self.assertIn('ICOwnCacheFD = fd;', BOOTSTRAP)
        self.assertIn('ICOwnCachePin = st;', BOOTSTRAP)
        self.assertIn('ICRemoteStore = YES;', BOOTSTRAP)
        self.assertNotIn('ICRemoteStore = YES;', BOOTSTRAP[:BOOTSTRAP.index('ICOwnCacheFD = fd;')])

    def test_attempt_timestamp_is_independent_from_heartbeat_clock(self):
        self.assertIn('NSTimeInterval wall = NSDate.date.timeIntervalSince1970;', BOOTSTRAP)
        self.assertIn('isfinite(wall) && wall > 0 && wall <= UINT32_MAX', BOOTSTRAP)
        self.assertIn('status.timestamp =', BOOTSTRAP)
        self.assertIn('ICOwnCacheLastInitialization = status;', BOOTSTRAP)
        self.assertIn('ICDOwnInitPacket(own.timestamp,ICD_BUILD,own.stage,own.error,own.attempts,own.flags)', PUBLISH)
        self.assertNotIn('ICXDiagnosticTime(),ICD_BUILD,own.timestamp', PUBLISH)
        self.assertIn('ICXOwnInitialization = ICExpandedOwnCacheInitializationStatus();', TRY_OWN)

    def test_runtime_activates_once_only_after_delayed_ack_is_required(self):
        self.assertEqual(RUNTIME.count('ICXActivateStore('), 2)  # Definition plus one gated call.
        self.assertIn('if (ICXStoreReady) return;', ACTIVATE)
        ack = ACTIVATE.index('if (delayed) ICXBridgeAckRequired = YES;')
        ready = ACTIVATE.index('ICXStoreReady = YES;')
        request = ACTIVATE.index('ICXRequestStore(YES);')
        self.assertLess(ack, ready)
        self.assertLess(ack, request)
        self.assertIn('if (delayed) ICXBridgeAckRequired = YES;', ACTIVATE)
        self.assertIn('ICXBridgeAckRequired = YES;', START)
        self.assertIn('if (ICXStoreReady) return;', START)
        self.assertIn('if (delayed) ICXOwnInitialization.flags |= ICOCDelayedAckRequired;', TRY_OWN)

    def test_unready_request_and_read_return_before_generation_or_work(self):
        cases = [(REQUEST, ['++ICXReadGeneration', 'ICXRequestedID =', 'dispatch_async(ICXStoreQueue']),
                 (READ, ['++ICXReadGeneration', 'ICXLoading = YES', 'dispatch_async(ICXStoreQueue'])]
        for body, side_effects in cases:
            guard = body.index('if (!ICXStoreReady) return;')
            for side_effect in side_effects:
                self.assertLess(guard, body.index(side_effect))
        self.assertIn('ICXBridgeAckRequired = YES;', ACTIVATE)
        self.assertIn('ICXRequestStore(YES);', ACTIVATE)
        self.assertIn('ICXReadStore();', ACTIVATE)

    def test_retry_is_gated_by_deadline_and_header_retryability_not_diagnostic_state(self):
        self.assertIn('BOOL ready = ICUseExpandedRemoteStore();', TRY_OWN)
        self.assertIn('ICExpandedOwnCacheInitializationStatus()', TRY_OWN)
        self.assertIn('ICOCRetryDeadline(ICXOwnInitialization.attempts', TRY_OWN)
        self.assertIn('(ICXOwnInitialization.flags & ICOCRetryable) != 0', TRY_OWN)
        self.assertIn('ICOCRetryDue(ICXOwnInitialization.attempts,ICXOwnRetryAt,CACurrentMediaTime())', START)
        self.assertNotRegex(START, r'ICXTryOwnCache\([^)]*\)\s*;\s*ICXTryOwnCache\(')
        self.assertIn('NSTimer timerWithTimeInterval:1 repeats:YES block:', START)
        self.assertIn('if (ICXStoreReady) return;', START)
        due_check = START.index('ICOCRetryDue(ICXOwnInitialization.attempts,ICXOwnRetryAt,CACurrentMediaTime())')
        attempt_call = START.index('ICXTryOwnCache(YES)', due_check)
        self.assertLess(due_check, attempt_call)
        self.assertIn('ICXTryOwnCache(YES)) return;', START)
        self.assertIn('ICOCExhausted', TRY_OWN)
        self.assertIn('ICOCWaiting', TRY_OWN)


if __name__ == '__main__':
    unittest.main(verbosity=2)
