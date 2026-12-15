#!/usr/bin/env python3
"""Portable CI never requires an iOS SDK; native checks must be explicit.
This exercises the real runtime test entrypoint, not UIKit or compiled iOS code.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TEST = ROOT / 'scripts/test-notification-flight-runtime.py'
with tempfile.TemporaryDirectory(prefix='ic-native-not-available-') as d:
    absent = str(Path(d) / 'does-not-exist')
    base = [sys.executable, '-B', str(TEST), '--clang', absent, '--llvm-mc', absent]
    result = subprocess.run(base, cwd=ROOT, capture_output=True, text=True, timeout=60)
    if result.returncode or 'NOT RUN: native assembly/Objective-C checks' not in result.stdout:
        raise SystemExit('FAIL portable source checks depend on unavailable native tools:\n' + result.stdout + result.stderr)
    if 'generated assembly syntax' in result.stdout or 'Objective-C syntax (4 files' in result.stdout:
        raise SystemExit('FAIL source-only run falsely claims native validation')
    explicit = subprocess.run(base + ['--sdk', absent], cwd=ROOT,
                              capture_output=True, text=True, timeout=60)
    if explicit.returncode == 0 or 'FAIL: SDK exists:' not in explicit.stdout + explicit.stderr:
        raise SystemExit('FAIL explicitly requested missing SDK was not rejected')
print('PASS CI portable source-only entrypoint without SDK, clang or llvm-mc')
print('PASS native validation is explicit; missing requested SDK fails closed')
