#!/usr/bin/env python3
"""Upgrade contracts + POSIX shell with a FAKE killall only; no device signals.
The production resolver is replaced in an isolated harness, not via an install
script backdoor. Static tests cover resolver constraints separately. Run -O too.
"""
import importlib.util
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
POSTINST = ROOT / 'layout/DEBIAN/postinst'
TEXT = POSTINST.read_text()
spec = importlib.util.spec_from_file_location('package_checker', ROOT / 'scripts/check-package.py')
CHECKER = importlib.util.module_from_spec(spec)
spec.loader.exec_module(CHECKER)


class UpgradeContracts(unittest.TestCase):
    def test_source_script_is_regular_executable_and_audited(self):
        # iOS shared-file bridge may expose source files as 0644. The package
        # staging hook and packaged control-archive check enforce executable mode.
        self.assertTrue(POSTINST.is_file() and not POSTINST.is_symlink())
        with tempfile.TemporaryDirectory() as tmp:
            staged = Path(tmp) / 'postinst'
            staged.write_text(TEXT)
            staged.chmod(0o755)
            self.assertRegex(CHECKER.check_postinst(staged, POSTINST), r'^[0-9a-f]{64}$')
        self.assertIn('chmod 0755 "$(THEOS_STAGING_DIR)/DEBIAN/postinst"', (ROOT / 'Makefile').read_text())
        subprocess.run(['sh', '-n', str(POSTINST)], check=True)

    def test_development_install_is_not_package_refresh(self):
        makefile = (ROOT / 'Makefile').read_text()
        self.assertEqual(re.findall(r'^INSTALL_TARGET_PROCESSES\s*=\s*(.*)$', makefile, re.M),
                         ['Preferences MediaRemoteUI SpringBoard'])
        self.assertIn('layout/DEBIAN/postinst', makefile)

    def test_resolver_does_not_use_inherited_path_or_test_backdoor(self):
        self.assertIn('PATH=/var/jb/usr/bin:/var/jb/bin:/usr/bin:/bin:', TEXT)
        self.assertNotIn('$PATH', TEXT)
        self.assertNotRegex(TEXT, r'(?i)test[_-](?:kill|path)|\$@')
        self.assertNotIn('KILLALL_PATH', TEXT)
        self.assertIn('jbroot_path=/usr/bin/jbroot', TEXT)
        self.assertIn('jbroot_path=/var/jb/usr/bin/jbroot', TEXT)
        self.assertIn('"$jbroot_path" /usr/bin/killall', TEXT)
        self.assertIn('/var/containers/Bundle/Application/.jbroot-*/usr/bin/killall', TEXT)
        self.assertIn('/private/var/containers/Bundle/Application/.jbroot-*/usr/bin/killall', TEXT)

    def test_fixed_targets_and_no_dangerous_or_unbounded_action(self):
        calls = re.findall(r'^refresh_host (.*)$', TEXT, re.M)
        self.assertEqual(calls, ['Preferences', 'MediaRemoteUI', 'SpringBoard'])
        active = '\n'.join(line for line in TEXT.splitlines() if not line.startswith('#'))
        self.assertNotRegex(active, r'(?i)\b(?:kill|pkill|killall5|reboot|ldrestart|launchctl|sbreload|while|until|for|eval|exec)\b|-(?:9|KILL)\b')
        self.assertEqual(TEXT.count('"$killall_path" -TERM "$1"'), 1)
        for player in ('Music', 'Spotify', 'QQMusic', 'KuGou', 'CloudMusic'):
            self.assertNotIn('refresh_host ' + player, TEXT)

    def test_checker_extracts_control_not_just_payload(self):
        source = (ROOT / 'scripts/check-package.py').read_text()
        self.assertIn("['dpkg-deb', '-e', str(deb), str(control_root)]", source)
        self.assertIn("check_postinst(control_root / 'postinst', source_root / 'layout/DEBIAN/postinst')", source)
        self.assertNotRegex(source, r'(?m)^\s*assert ')

    def test_checker_rejects_missing_nonexec_symlink_and_writable(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'postinst'
            with self.assertRaises(ValueError): CHECKER.check_postinst(path)
            path.write_text(TEXT)
            for mode in (0o644, 0o777, 0o775):
                path.chmod(mode)
                with self.subTest(mode=mode), self.assertRaises(ValueError): CHECKER.check_postinst(path)
            path.chmod(0o755)
            link = Path(tmp) / 'link'
            link.symlink_to(path)
            with self.assertRaises(ValueError): CHECKER.check_postinst(link)

    def test_checker_rejects_target_signal_or_guard_mutation(self):
        mutations = [TEXT.replace('refresh_host SpringBoard', 'refresh_host Music'),
                     TEXT.replace('-TERM "$1"', '-9 "$1"'),
                     TEXT.replace('configure) ;;', 'configure|abort-upgrade) ;;'),
                     TEXT + '\nkill -9 -1\n', TEXT.replace('exit 0\n', 'exit 1\n')]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'postinst'
            for text in mutations:
                path.write_text(text)
                path.chmod(0o755)
                with self.subTest(text=text[-60:]), self.assertRaises(ValueError): CHECKER.check_postinst(path)

    def test_checker_binds_packaged_script_to_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'postinst'
            path.write_text(TEXT.replace('exit 0\n', '# unexpected package edit\nexit 0\n', 1))
            path.chmod(0o755)
            CHECKER.check_postinst(path)
            with self.assertRaises(ValueError): CHECKER.check_postinst(path, POSTINST)

    def run_harness(self, args, statuses=(0, 0, 0), missing=False):
        with tempfile.TemporaryDirectory(prefix='islandcanvas-fake-upgrade-') as tmp:
            root = Path(tmp)
            fake = root / 'fake-killall'
            log = root / 'calls'
            fake.write_text('#!/bin/sh\n'
                            'printf "%s\\n" "$*" >> "$IC_FAKE_LOG"\n'
                            'case "$2" in\n'
                            ' Preferences) exit "$IC_FAKE_PREFS" ;;\n'
                            ' MediaRemoteUI) exit "$IC_FAKE_MRUI" ;;\n'
                            ' SpringBoard) exit "$IC_FAKE_SB" ;;\n'
                            ' *) exit 99 ;;\nesac\n')
            fake.chmod(0o755)
            start = TEXT.index('# Do not trust inherited PATH.')
            end = TEXT.index('if [ -z "$killall_path" ]; then\n    printf')
            value = '' if missing else str(fake)
            harness = TEXT[:start] + 'killall_path=' + shlex.quote(value) + '\n' + TEXT[end:]
            # Assert no production resolver or executable path remains reachable.
            self.assertNotIn('command -v', harness)
            self.assertNotIn('/usr/bin/killall', harness)
            script = root / 'harness.sh'
            script.write_text(harness)
            env = dict(os.environ, IC_FAKE_LOG=str(log), IC_FAKE_PREFS=str(statuses[0]),
                       IC_FAKE_MRUI=str(statuses[1]), IC_FAKE_SB=str(statuses[2]))
            # iSH subprocess startup can cost multiple seconds per exec. This
            # is only a harness wall-clock budget, not a production retry/lease.
            # Exact three-call and no-loop contracts remain enforced above.
            result = subprocess.run(['sh', str(script), *args], env=env, capture_output=True, text=True, timeout=30)
            calls = log.read_text().splitlines() if log.exists() else []
            return result, calls

    def test_fake_configure_refreshes_exact_targets_once(self):
        result, calls = self.run_harness(['configure', '0.1.0~beta10', 'Music'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, ['-TERM Preferences', '-TERM MediaRemoteUI', '-TERM SpringBoard'])
        self.assertIn('Not a live-version or visual-success check', result.stdout)

    def test_fake_nonconfigure_no_process_action(self):
        for args in ([], ['triggered'], ['abort-upgrade'], ['remove'], ['purge'], ['configure-other']):
            with self.subTest(args=args):
                result, calls = self.run_harness(args)
                self.assertEqual((result.returncode, calls, result.stdout, result.stderr), (0, [], '', ''))

    def test_fake_missing_host_or_denied_error_is_clear_bounded_and_nonfatal(self):
        for statuses in ((1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1), (77, 126, 127)):
            with self.subTest(statuses=statuses):
                result, calls = self.run_harness(['configure'], statuses)
                self.assertEqual(result.returncode, 0)
                self.assertEqual(calls, ['-TERM Preferences', '-TERM MediaRemoteUI', '-TERM SpringBoard'])
                for host, code in zip(('Preferences', 'MediaRemoteUI', 'SpringBoard'), statuses):
                    if code:
                        self.assertIn(f'{host} TERM failed (killall status {code})', result.stderr)
                self.assertIn('No retry/force; installation continues', result.stderr)

    def test_fake_missing_tool_reports_three_hosts_without_failing_install(self):
        result, calls = self.run_harness(['configure'], missing=True)
        self.assertEqual((result.returncode, calls), (0, []))
        self.assertIn('Preferences, MediaRemoteUI and SpringBoard were not refreshed', result.stderr)
        self.assertIn('reopen Settings and verify each version source', result.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
