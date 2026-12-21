#!/usr/bin/env python3
"""Run the production source archiver in isolated Git fixtures, normal and -O.

Fixture commits are temporary local test data, never commits in the candidate
repository. No network, package build, installation or device execution.
"""
import ast
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ARCHIVER = ROOT / 'scripts/source-archive.py'


class SourceArchiveTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(shutil.which('git'), 'git is mandatory; do not skip')
        self.temp = tempfile.TemporaryDirectory(prefix='ic-archive-', dir='/tmp')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.repo = self.base / 'repo'
        (self.repo / 'scripts').mkdir(parents=True)
        shutil.copyfile(ARCHIVER, self.repo / 'scripts/source-archive.py')
        (self.repo / '.gitignore').write_text('*.zip\n__pycache__/\n')
        (self.repo / 'input.txt').write_bytes(b'fixture source\n')
        self.git('init', '-q')
        self.git('add', '.')
        self.commit()
        self.out = self.base / 'output.zip'

    def git(self, *args):
        return subprocess.run(['git', '-C', str(self.repo), '-c', 'commit.gpgsign=false',
                               '-c', 'core.hooksPath=/dev/null', '-c', 'user.name=Archive Fixture',
                               '-c', 'user.email=fixture@example.invalid', *args],
                              text=True, capture_output=True, check=True)

    def commit(self):
        self.git('commit', '-qm', 'local archive fixture only')

    def run_archive(self, optimized, output=None):
        command = [sys.executable, '-B'] + (['-O'] if optimized else [])
        return subprocess.run(command + [str(self.repo / 'scripts/source-archive.py'),
                                         str(output or self.out)],
                              text=True, capture_output=True, timeout=120)

    def test_clean_roundtrip_manifest_and_exact_names(self):
        for optimized in (False, True):
            with self.subTest(optimized=optimized):
                result = self.run_archive(optimized)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                summary = json.loads(result.stdout)
                self.assertEqual(summary['sha256'], hashlib.sha256(self.out.read_bytes()).hexdigest())
                tracked = self.git('ls-files', '-z').stdout.rstrip('\0').split('\0')
                with zipfile.ZipFile(self.out) as archive:
                    manifest = json.loads(archive.read('IslandCanvas/SOURCE-MANIFEST.json'))
                    self.assertEqual(manifest['format'], 1)
                    self.assertEqual(set(manifest['files']), set(tracked))
                    names = archive.namelist()
                    self.assertEqual(len(names), len(tracked) + 1)
                    self.assertEqual(set(names), {'IslandCanvas/' + p for p in tracked} |
                                     {'IslandCanvas/SOURCE-MANIFEST.json'})
                    for rel, record in manifest['files'].items():
                        expected = (self.repo / rel).read_bytes()
                        self.assertEqual(archive.read('IslandCanvas/' + rel), expected)
                        self.assertEqual(record, {'size': len(expected),
                                                'sha256': hashlib.sha256(expected).hexdigest()})
                self.assertEqual(summary['verified_files'], len(tracked))

    def test_dirty_states_refused_without_touching_output(self):
        sentinel = b'leave previous artifact untouched'
        for kind in ('untracked', 'tracked', 'staged'):
            with self.subTest(kind=kind):
                if kind == 'untracked':
                    (self.repo / 'new-required.h').write_text('new source dependency\n')
                else:
                    (self.repo / 'input.txt').write_text('edited source\n')
                    if kind == 'staged':
                        self.git('add', 'input.txt')
                self.out.write_bytes(sentinel)
                for optimized in (False, True):
                    result = self.run_archive(optimized)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn('dirty worktree', result.stderr)
                    self.assertEqual(self.out.read_bytes(), sentinel)
                if kind == 'untracked':
                    (self.repo / 'new-required.h').unlink()
                else:
                    self.git('reset', '-q', 'HEAD', '--', 'input.txt')
                    self.git('checkout', '--', 'input.txt')

    def test_clean_source_symlink_refused_even_under_optimization(self):
        (self.repo / 'alias.txt').symlink_to('input.txt')
        self.git('add', 'alias.txt')
        self.commit()
        for optimized in (False, True):
            result = self.run_archive(optimized)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('Source symlink not expected: alias.txt', result.stderr)
            self.assertFalse(self.out.exists())

    def test_output_cannot_replace_a_tracked_source(self):
        source = self.repo / 'input.txt'
        original = source.read_bytes()
        for optimized in (False, True):
            result = self.run_archive(optimized, source)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('Output must not overwrite source: input.txt', result.stderr)
            self.assertEqual(source.read_bytes(), original)

    def test_archiver_validation_is_not_python_assert(self):
        tree = ast.parse(ARCHIVER.read_text())
        self.assertFalse(any(isinstance(node, ast.Assert) for node in ast.walk(tree)))


if __name__ == '__main__':
    unittest.main(verbosity=2)
