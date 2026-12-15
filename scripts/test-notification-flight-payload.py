#!/usr/bin/env python3
"""Production payload-checker negatives; staging fixtures, NOT DEB/device tests."""
from pathlib import Path
import importlib.util
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('ic_check',ROOT/'scripts/check-package.py')
C=importlib.util.module_from_spec(spec); spec.loader.exec_module(C)
class Payload(unittest.TestCase):
 def test_runtime_image_both_scheme_paths_and_mutation(self):
  data=(ROOT/'layout/Library/MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png').read_bytes()
  with tempfile.TemporaryDirectory() as d:
   for prefix in ('rootless/var/jb','roothide'):
    library=Path(d)/prefix/'Library'
    image=library/'MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png'
    image.parent.mkdir(parents=True); image.write_bytes(data)
    C.check_notification_runtime_asset(library,ROOT)
    image.write_bytes(data+b'bad')
    with self.assertRaises(ValueError): C.check_notification_runtime_asset(library,ROOT)
    image.unlink()
    with self.assertRaises(ValueError): C.check_notification_runtime_asset(library,ROOT)
    image.symlink_to(ROOT/'layout/Library/MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png')
    with self.assertRaises(ValueError): C.check_notification_runtime_asset(library,ROOT)
 def test_each_missing_marker_is_rejected_by_real_slice_checker(self):
  markers=[b'com.jsxl.islandcanvas.notificationflight/changed',b'IslandCanvasNotificationFlight.bundle',b'postNotificationWithRequest:']
  good=b'\0'.join(markers); C.check_notification_runtime_slice(good)
  for marker in markers:
   with self.assertRaises(ValueError): C.check_notification_runtime_slice(good.replace(marker,b''))
  # Every slice is checked separately: a complete arm64 cannot mask arm64e absence.
  with self.assertRaises(ValueError):
   for binary in (good,b'no notification module'): C.check_notification_runtime_slice(binary)
if __name__=='__main__': unittest.main(verbosity=2)
