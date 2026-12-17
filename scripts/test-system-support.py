#!/usr/bin/env python3
"""Execute the real pure-C version helper and static deployment/package contracts.
No package build, UIKit/device execution or native-island capability guarantee.
Run with normal Python and -O; each run compiles and executes C at -O0 and -O2.
"""
import ctypes
import importlib.util
import itertools
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('system_package_checker', ROOT / 'scripts/check-package.py')
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)

HARNESS = r'''
#include "ICSystemSupport.h"
#include "ICSystemSupport.h"
#include <stdio.h>
int main(void) {
    long major, minor, patch;
    int expected, count = 0;
    while (scanf("%ld %ld %ld %d", &major, &minor, &patch, &expected) == 4) {
        int actual = ICSystemVersionSupported(major, minor, patch);
        if (actual != expected) {
            fprintf(stderr, "%ld.%ld.%ld: got %d, expected %d\n",
                    major, minor, patch, actual, expected);
            return 1;
        }
        ++count;
    }
    if (!feof(stdin) || !count) return 2;
    printf("%d\n", count);
    return 0;
}
'''


def thin_macho(minimum, subtype, command=0x32, signed=True, platform=2):
    if command == 0x32:
        version = struct.pack('<6I', command, 24, platform, minimum, 0, 0)
    else:
        version = struct.pack('<4I', command, 16, minimum, 0)
    size = len(version) + (16 if signed else 0)
    header = struct.pack('<8I', 0xfeedfacf, 0x100000c, subtype, 6,
                         2 if signed else 1, size, 0, 0)
    signature = struct.pack('<4I', 0x1d, 16, 32 + size, 1) if signed else b''
    return header + version + signature + b'X'


def fat_macho(slices):
    offset = 8 + len(slices) * 20
    entries = []
    for subtype, data in slices:
        entries.append(struct.pack('>5I', 0x100000c, subtype, offset, len(data), 0))
        offset += len(data)
    return struct.pack('>2I', 0xcafebabe, len(slices)) + b''.join(entries) + b''.join(data for _, data in slices)


class RealCSystemSupport(unittest.TestCase):
    def run_helper(self, optimization):
        compiler = shutil.which('cc') or shutil.which('clang')
        self.assertIsNotNone(compiler, 'C compiler required; never silently skip')
        bits = ctypes.sizeof(ctypes.c_long) * 8
        low, high = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
        values = (low, -1, 0, 1, 2, 3, 4, 15, 16, 17, 18, 255, 65536, high)
        cases = []
        for major, minor, patch in itertools.product(values, repeat=3):
            expected = 0
            if min(major, minor, patch) >= 0:
                if major == 16:
                    expected = 1
                elif major == 17:
                    # Deliberately enumerate accepted 17.x minor versions.
                    expected = int(minor in (0, 1, 2) or (minor == 3 and patch in (0, 1)))
            cases.append(f'{major} {minor} {patch} {expected}\n')
        # Named regression targets: 16.6.1 is a priority device version, not
        # an exclusive branch or a reason to drop the remaining supported OSes.
        for major, minor, patch, expected in (
                (16, 0, 0, 1), (16, 6, 1, 1), (16, 6, 0, 1), (16, 7, 0, 1),
                (17, 0, 0, 1), (17, 2, 1, 1), (17, 3, 0, 1), (17, 3, 1, 1),
                (15, 8, 3, 0), (17, 3, 2, 0), (17, 4, 0, 0), (18, 0, 0, 0)):
            cases.append(f'{major} {minor} {patch} {expected}\n')
        with tempfile.TemporaryDirectory(prefix='ic-system-support-') as tmp:
            source = Path(tmp) / 'system.c'
            executable = Path(tmp) / 'system'
            source.write_text(HARNESS)
            subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                            '-pedantic', optimization, '-DNDEBUG', '-I', str(ROOT / 'Shared'),
                            str(source), '-o', str(executable)], check=True)
            result = subprocess.run([str(executable)], input=''.join(cases), text=True,
                                    capture_output=True, check=True)
            self.assertEqual(result.stdout.strip(), str(len(cases)))

    def test_real_c_header_O0_boundaries_negatives_and_long_extremes(self):
        self.run_helper('-O0')

    def test_real_c_header_O2_boundaries_negatives_and_long_extremes(self):
        self.run_helper('-O2')


class RealCDeviceSupport(unittest.TestCase):
    """Execute the production C table and uname failure path, not a Python copy."""
    def test_real_header_closed_hardware_table_O0_and_O2(self):
        compiler = shutil.which('cc') or shutil.which('clang')
        self.assertIsNotNone(compiler, 'C compiler required; never silently skip')
        allowed = {'iPhone15,2', 'iPhone15,3', 'iPhone15,4', 'iPhone15,5', 'iPhone16,1', 'iPhone16,2'}
        machines = {f'iPhone{family},{variant}' for family in range(1, 31) for variant in range(11)}
        machines.update(('arm64', 'arm64e', 'x86_64', 'i386', 'unknown', 'Simulator',
                         'iPad14,1', 'iPod9,1', 'iPhone', 'iPhone15', 'iPhone15,',
                         'iPhone15,02', 'iPhone16,01', 'iPhone15,2,1'))
        for machine in allowed:
            machines.update((machine.lower(), machine.upper(), 'x' + machine,
                             machine + 'x', machine + '.0', machine + '-Simulator'))
        cases = ''.join(f'{machine} {int(machine in allowed)}\n' for machine in sorted(machines))
        harness = r'''
#define uname ICTestUname
#include "ICDeviceSupport.h"
#include "ICDeviceSupport.h"
#undef uname
#include <stdio.h>
static const char *testMachine;
static int testResult;
int ICTestUname(struct utsname *identity) {
    if (testResult) return testResult;
    memset(identity, 0, sizeof(*identity));
    (void)snprintf(identity->machine, sizeof(identity->machine), "%s", testMachine);
    return 0;
}
int main(void) {
    char machine[128]; int expected, count = 0;
    if (ICDeviceMachineSupported(NULL) || ICDeviceMachineSupported("") ||
        ICDeviceMachineSupported(" iPhone15,2") || ICDeviceMachineSupported("iPhone15,2 ")) return 2;
    while (scanf("%127s %d", machine, &expected) == 2) {
        testMachine = machine; testResult = 0;
        if (ICDeviceMachineSupported(machine) != expected || ICDeviceHardwareSupported() != expected) {
            fprintf(stderr, "machine %s: expected %d\n", machine, expected); return 3;
        }
        testResult = -1;
        if (ICDeviceHardwareSupported()) return 4;
        ++count;
    }
    if (!feof(stdin) || !count) return 5;
    printf("%d\n", count); return 0;
}
'''
        with tempfile.TemporaryDirectory(prefix='ic-device-support-') as tmp:
            source = Path(tmp) / 'device.c'
            source.write_text(harness)
            for optimization in ('-O0', '-O2'):
                with self.subTest(optimization=optimization):
                    executable = Path(tmp) / ('device' + optimization[-1])
                    subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                                    '-pedantic', optimization, '-DNDEBUG', '-I', str(ROOT / 'Shared'),
                                    str(source), '-o', str(executable)], check=True)
                    result = subprocess.run([str(executable)], input=cases, text=True,
                                            capture_output=True, check=True)
                    self.assertEqual(result.stdout.strip(), str(len(machines)))


def source_block(text, marker):
    start = text.index(marker)
    brace = text.index('{', start)
    depth = 0
    for match in re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}]', text[brace:]):
        if match[0] == '{':
            depth += 1
        elif match[0] == '}':
            depth -= 1
            if depth == 0:
                return text[start:brace + match.end()]
    raise ValueError('Unbalanced source block: ' + marker)


class StartupTargetSourceContracts(unittest.TestCase):
    def test_lookup_is_read_only_cached_and_exact_version_helper(self):
        text = (ROOT / 'Shared/ICDeviceSupport.h').read_text()
        wrapper = source_block(text, 'static inline BOOL ICStartupTargetSupported(void)')
        self.assertIn('dispatch_once(&once', wrapper)
        self.assertIn('ICSystemVersionSupported(version.majorVersion, version.minorVersion,', wrapper)
        self.assertIn('version.patchVersion) && ICDeviceHardwareSupported()', wrapper)
        lookup = source_block(text, 'static inline int ICDeviceHardwareSupported(void)')
        self.assertIn('if (uname(&identity) != 0) return 0;', lookup)
        self.assertIn('ICDeviceMachineSupported(identity.machine)', lookup)
        code = re.sub(r'/\*[\s\S]*?\*/|//[^\n]*', '', text)
        for forbidden in ('getenv', 'setenv', 'MGCopyAnswer', 'dlsym', 'sysctl', 'UIDevice', 'UDID'):
            self.assertNotIn(forbidden, code)
        self.assertEqual(text.count('uname(&identity)'), 1)

    def test_every_independent_constructor_and_publisher_is_gated_before_dispatch(self):
        entries = {
            'src/Tweak.m': [('ICInitialize', 'ICStart();')],
            'src/ICExpandedRuntime.m': [('ICExpandedInitialize', 'ICXStart();')],
            'src/ICRecordingDecorations.m': [('ICRConstructor', 'ICRInstall();')],
            'src/ICAlbumDecorations.m': [('ICADInitialize', 'ICADStart();')],
            'src/ICExpandedBridge.m': [('ICBInitialize', 'ICExpandedBridgeStart();'),
                                     ('ICExpandedBridgeStart', 'dispatch_once(&once')],
            'src/ICDecorationBridge.m': [('ICDBInitialize', 'ICDecorationBridgeStart();'),
                                       ('ICDecorationBridgeStart', 'dispatch_once(&once')],
        }
        for name, functions in entries.items():
            text = (ROOT / name).read_text()
            self.assertEqual(text.count('#import "../Shared/ICDeviceSupport.h"'), 1)
            # Do not allow this startup wrapper to drift into layout/media/read paths.
            self.assertEqual(text.count('ICStartupTargetSupported()'), len(functions))
            for function, action in functions:
                with self.subTest(path=name, function=function):
                    body = source_block(text, function + '(void) {')
                    gate = 'if (!ICStartupTargetSupported()) return;'
                    self.assertEqual(body.count(gate), 1)
                    self.assertLess(body.index(gate), body.index(action))
                    if 'dispatch_async(' in body:
                        self.assertLess(body.index(gate), body.index('dispatch_async('))
                    self.assertNotRegex(body, r'if \(version(?:\.majorVersion)? [<>]')

    def test_existing_actor_filters_stay_separate_and_precede_work(self):
        recording = (ROOT / 'src/ICRecordingDecorations.m').read_text()
        body = source_block(recording, 'ICRConstructor(void) {')
        self.assertLess(body.index('ICStartupTargetSupported()'), body.index('ICRIsActor()'))
        self.assertLess(body.index('ICRIsActor()'), body.index('dispatch_async('))
        album = (ROOT / 'src/ICAlbumDecorations.m').read_text()
        body = source_block(album, 'ICADInitialize(void) {')
        self.assertLess(body.index('ICStartupTargetSupported()'), body.index('_NSGetExecutablePath('))
        self.assertLess(body.index('ICADActor('), body.index('dispatch_async('))
        for name, actor in (('ICExpandedBridge', 'ICBIsProcess(@"SpringBoard", @"com.apple.springboard")'),
                            ('ICDecorationBridge', 'ICDecorationsCanAccessSource()')):
            text = (ROOT / ('src/' + name + '.m')).read_text()
            body = source_block(text, name + 'Start(void) {')
            self.assertLess(body.index('ICStartupTargetSupported()'), body.index(actor))
            self.assertLess(body.index(actor), body.index('dispatch_once(&once'))


class DeploymentSourceContracts(unittest.TestCase):
    def test_runtime_and_preferences_share_exact_target_and_slices(self):
        for name in ('Makefile', 'prefs/Makefile'):
            with self.subTest(path=name):
                text = (ROOT / name).read_text()
                self.assertEqual(re.findall(r'^TARGET\s*:=\s*(\S+)', text, re.M),
                                 ['iphone:clang:16.5:16.0'])
                self.assertRegex(text, r'(?m)^ARCHS\s*=\s*arm64 arm64e\s*$')

    def test_local_clean_and_package_use_identical_target(self):
        text = (ROOT / 'build-packages.sh').read_text()
        commands = re.findall(r'^.*\bmake (?:clean|package)\b.*$', text, re.M)
        self.assertEqual(len(commands), 2)
        for command in commands:
            self.assertEqual(re.findall(r'\bTARGET=(\S+)', command), ['iphone:clang:16.5:16.0'])
        self.assertIn('set -- rootless roothide', text)

    def test_control_has_exact_closed_firmware_range_and_existing_dependencies(self):
        fields = dict(line.split(': ', 1) for line in (ROOT / 'control').read_text().splitlines() if ': ' in line)
        dependencies = [item.strip() for item in fields['Depends'].split(',')]
        self.assertEqual([item for item in dependencies if item.startswith('firmware')],
                         ['firmware (>= 16.0)', 'firmware (<= 17.3.1)'])
        for dependency in ('mobilesubstrate', 'preferenceloader'):
            self.assertIn(dependency, dependencies)


class PackageMinimumContracts(unittest.TestCase):
    def inspect(self, slices):
        with tempfile.TemporaryDirectory(prefix='ic-system-macho-') as tmp:
            path = Path(tmp) / 'fixture.dylib'
            path.write_bytes(fat_macho(slices))
            return CHECKER.inspect_macho(path)

    def pair(self, minimum, **kwargs):
        return [(sub, thin_macho(minimum, sub, **kwargs)) for sub in (0, 2)]

    def test_accepts_exact_16_0_in_both_load_command_formats(self):
        for command in (0x32, 0x25):
            with self.subTest(command=command):
                records = self.inspect(self.pair(16 << 16, command=command))
                self.assertEqual([item['minos'] for item in records], ['16.0', '16.0'])
                self.assertEqual([item['arch'] for item in records], ['arm64', 'arm64e'])

    def test_rejects_every_nonexact_minimum_in_either_slice(self):
        for command, minimum, subtype in itertools.product(
                (0x32, 0x25), (0, 15 << 16, (16 << 16) | 1, (16 << 16) | 256,
                                17 << 16, (17 << 16) | 769, 0xffffffff), (0, 2)):
            with self.subTest(command=command, minimum=minimum, subtype=subtype):
                slices = self.pair(16 << 16, command=command)
                slices[subtype // 2] = (subtype, thin_macho(minimum, subtype, command=command))
                with self.assertRaises(ValueError):
                    self.inspect(slices)

    def test_missing_slice_signature_and_wrong_platform_still_rejected(self):
        bad = [self.pair(16 << 16)[:1], self.pair(16 << 16, signed=False),
               self.pair(16 << 16, platform=7)]
        for slices in bad:
            with self.subTest(slices=len(slices)):
                with self.assertRaises(ValueError):
                    self.inspect(slices)


if __name__ == '__main__':
    unittest.main(verbosity=2)
