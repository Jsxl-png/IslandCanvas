#!/usr/bin/env python3
"""Offline beta13 version consistency: source contracts + executed pure C only.

No Objective-C execution, package build/install, git, network, device, or CI.
The checker is parsed as AST, never imported or run against an actual package.
Use python3 [-O] scripts/test-build-version.py; unittest stays active under -O.
"""
import ast
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
EXPECTED = ('0.1.0-beta.13', 13, '0.1.0~beta13')


def read(path):
    return (ROOT / path).read_text(encoding='utf-8')


def uncomment(source):
    return re.sub(r'"(?:\\.|[^"\\])*"|/\*[\s\S]*?\*/|//[^\n]*',
                  lambda m: m[0] if m[0].startswith('"') else '', source)


def function(source, marker):
    """Balanced source extraction, preserving strings while skipping comments."""
    source = uncomment(source)
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for match in re.finditer(r'"(?:\\.|[^"\\])*"|[{}]', source[opening:]):
        if match[0] == '{':
            depth += 1
        elif match[0] == '}':
            depth -= 1
            if not depth:
                return source[start:opening + match.end()]
    raise ValueError('Unclosed ' + marker)


class BuildVersionContracts(unittest.TestCase):
    def test_exact_three_version_macros_and_wire_range(self):
        header = uncomment(read('Shared/ICBuildVersion.h'))
        definitions = re.findall(r'(?m)^#define (IC_\w+)[ \t]+([^\n]+)$', header)
        self.assertEqual(definitions, [('IC_BUILD_VERSION', '"' + EXPECTED[0] + '"'),
                                      ('IC_BUILD_NUMBER', str(EXPECTED[1]) + 'u'),
                                      ('IC_DEBIAN_VERSION', '"' + EXPECTED[2] + '"')])
        # Freeze all executable header content, not just three searchable tokens.
        self.assertEqual(header.split(), (
            '#ifndef IC_BUILD_VERSION_H #define IC_BUILD_VERSION_H '
            '#define IC_BUILD_VERSION "0.1.0-beta.13" '
            '#define IC_BUILD_NUMBER 13u '
            '#define IC_DEBIAN_VERSION "0.1.0~beta13" #endif').split())
        self.assertGreater(EXPECTED[1], 0)
        self.assertLessEqual(EXPECTED[1], 255)

    def test_control_and_preferences_resources_match_compiled_identity(self):
        versions = re.findall(r'(?m)^Version:\s*(\S+)\s*$', read('control'))
        self.assertEqual(versions, [EXPECTED[2]])
        info = plistlib.loads((ROOT / 'prefs/Resources/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleShortVersionString'], EXPECTED[0])
        self.assertEqual(info['CFBundleVersion'], str(EXPECTED[1]))

    def test_package_checker_explicit_version_checks_match(self):
        # Inspect executable require(...) arguments, not comments or dead text.
        tree = ast.parse(read('scripts/check-package.py'))
        check = next(node for node in tree.body
                     if isinstance(node, ast.FunctionDef) and node.name == 'check')
        expected = {'version': EXPECTED[2],
                    "info['CFBundleShortVersionString']": EXPECTED[0],
                    "info['CFBundleVersion']": str(EXPECTED[1])}
        comparisons = {key: [] for key in expected}
        for node in ast.walk(check):
            if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Name)
                    and node.func.id == 'require' and node.args):
                continue
            compare = node.args[0]
            if not (isinstance(compare, ast.Compare) and len(compare.ops) == 1
                    and isinstance(compare.ops[0], ast.Eq)):
                continue
            key = ast.unparse(compare.left)
            if key in comparisons:
                comparisons[key].append(ast.literal_eval(compare.comparators[0]))
        self.assertEqual(comparisons, {key: [value] for key, value in expected.items()})

    def test_diagnostic_build_uses_one_compiled_macro_not_resource_version(self):
        codec = uncomment(read('Shared/ICExpandedDiagnostics.h'))
        self.assertRegex(codec, r'(?m)^#include "ICBuildVersion\.h"$')
        self.assertEqual(re.findall(r'(?m)^#define ICD_BUILD (.+)$', codec), ['IC_BUILD_NUMBER'])
        self.assertNotRegex(codec, r'NSBundle|CFBundle|notify_|Foundation')
        self.assertRegex(codec, r'(?m)^#define ICD_WIRE 1u$')

    def test_both_runtime_snapshots_use_the_compiled_version(self):
        compact = read('src/Tweak.m')
        runtime = read('src/ICExpandedRuntime.m')
        self.assertIn('#import "../Shared/ICBuildVersion.h"', compact)
        self.assertIn('#import "../Shared/ICExpandedDiagnostics.h"', runtime)
        for source, marker in ((compact, 'static void ICWriteRuntimeStatus('),
                               (runtime, 'static void ICXWriteStatus(')):
            with self.subTest(marker=marker):
                body = function(source, marker)
                self.assertEqual(re.findall(r'@"version"\s*:\s*([^,\n]+)', body),
                                 ['@IC_BUILD_VERSION'])
                self.assertNotRegex(body, r'0\.1\.0|CFBundle|NSBundle')

    def test_reporter_declares_compiled_identity_separately_from_metadata(self):
        source = read('prefs/ICExpandedListController.m')
        self.assertIn('#import "../Shared/ICBuildVersion.h"', source)
        reporter = function(source, '- (void)showExpandedRuntimeStatus {')
        self.assertIn('NSString *reporter = @IC_BUILD_VERSION;', reporter)
        self.assertIn('@"reportSchema":@2', reporter)
        self.assertIn('@"reporter":@{@"compiledVersion":reporter, @"compiledBuild":@(IC_BUILD_NUMBER)}', reporter)
        for key in ('loadedPreferencesBundleMetadata', 'diskPreferencesBundleMetadata', 'diskPackage'):
            self.assertIn('@"' + key + '"', reporter)
        self.assertNotRegex(reporter, r'0\.1\.0|@"installedPreferencesVersion"|@"installedBuild"')
        self.assertIn('@"state":@"not-inspected-by-reporter", @"packagePayloadVerified":@NO', reporter)

    def test_root_explanation_matches_version_without_attesting_hosts(self):
        root = plistlib.loads((ROOT / 'prefs/Resources/Root.plist').read_bytes())
        groups = [item for item in root['items'] if item.get('cell') == 'PSGroupCell']
        diagnostic = [item for item in groups if item.get('label', '').startswith('运行诊断')]
        self.assertEqual(len(diagnostic), 1)
        self.assertEqual(diagnostic[0]['label'], '运行诊断 · beta ' + str(EXPECTED[1]))
        footer = diagnostic[0]['footerText']
        for token in ('包和设置版本不证明两个宿主已更新', '旧文件不代表当前状态',
                      '未经认证诊断提示', '不证明进程身份、ack 或实际显示'):
            self.assertIn(token, footer)
        version_footers = [item['footerText'] for item in groups
                           if EXPECTED[0] in item.get('footerText', '')]
        self.assertEqual(len(version_footers), 1)
        self.assertNotRegex(str(root), r'0\.1\.0-beta\.(?!13\b)\d+|运行诊断 · beta (?!13\b)\d+')

    def test_real_c_header_compiles_and_runs_O0_O2(self):
        compiler = shutil.which('cc') or shutil.which('clang') or shutil.which('gcc')
        self.assertIsNotNone(compiler, 'A C compiler is mandatory; never silently skip')
        probe = r'''
#include <stdio.h>
#include <string.h>
#include "Shared/ICBuildVersion.h"
#include "Shared/ICExpandedDiagnostics.h"
int main(void) {
    if (strcmp(IC_BUILD_VERSION, "0.1.0-beta.13") || IC_BUILD_NUMBER != 13u ||
        strcmp(IC_DEBIAN_VERSION, "0.1.0~beta13") || ICD_BUILD != IC_BUILD_NUMBER ||
        ICD_BUILD == 0 || ICD_BUILD > 255) return 1;
    uint64_t p = ICDStagePacket(1000, ICD_BUILD, 0, 0, 0, 0, 0);
    if (!ICDValid(p, 0) || ((p >> 24) & 255u) != IC_BUILD_NUMBER) return 2;
    printf("compiled=%s build=%u debian=%s wire-build=%u\n",
           IC_BUILD_VERSION, IC_BUILD_NUMBER, IC_DEBIAN_VERSION, ICD_BUILD);
    return 0;
}
'''
        with tempfile.TemporaryDirectory(prefix='ic-build-version-') as directory:
            source = Path(directory) / 'probe.c'
            source.write_text(probe)
            for optimization in ('-O0', '-O2'):
                with self.subTest(optimization=optimization):
                    binary = Path(directory) / ('probe' + optimization)
                    built = subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                                            '-pedantic', optimization, '-I', str(ROOT), str(source),
                                            '-o', str(binary)], text=True, capture_output=True, timeout=60)
                    self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
                    result = subprocess.run([str(binary)], text=True, capture_output=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertEqual(result.stdout.strip(),
                                     'compiled=0.1.0-beta.13 build=13 debian=0.1.0~beta13 wire-build=13')
                    print('[' + optimization + '] ' + result.stdout.strip(), flush=True)


if __name__ == '__main__':
    unittest.main(verbosity=2)
