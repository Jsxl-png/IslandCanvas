#!/usr/bin/env python3
"""Executable regressions for the prefs library-loading state machine.

The C decisions exercised here are the exact production inline helpers in
prefs/ICLibraryLoadingLogic.h. UIKit/ImageIO remain device-only; source wiring
checks ensure both controllers consume those decisions in their queue/cell paths.
"""
from pathlib import Path
import ctypes
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = ROOT / "prefs/ICLibraryLoadingLogic.h"
LIB = (ROOT / "prefs/ICLibraryController.m").read_text()
DEC = (ROOT / "prefs/ICDecorationMaterialController.m").read_text()

WRAPPER = r'''
#include "ICLibraryLoadingLogic.h"
int can_schedule(int visible, size_t outstanding, size_t limit) {
    return ICLLCanScheduleThumbnail(visible, outstanding, limit);
}
int ticket_current(uint64_t req, uint64_t cur, uintptr_t rt, uintptr_t ct, int visible) {
    return ICLLThumbnailTicketIsCurrent(req, cur, (const void *)rt, (const void *)ct, visible);
}
int cell_matches(int row, int cell, int visible) {
    return ICLLVisibleCellIdentityMatches(row, cell, visible);
}
int retry_due(double now, double retry) { return ICLLThumbnailRetryDue(now, retry); }
int reload_assets(size_t old_n, size_t new_n, int equal) {
    return ICLLAssetsNeedReload(old_n, new_n, equal);
}
int preview_decision(int clear, int ready, int valid) {
    return (int)ICLLPreviewUpdateDecision(clear, ready, valid);
}
'''

class ProductionLogic(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cc = shutil.which("clang") or shutil.which("cc")
        if not cc:
            raise RuntimeError("C compiler required for production helper regression")
        cls.tmp = tempfile.TemporaryDirectory(prefix="ic-library-loading-")
        src = Path(cls.tmp.name) / "wrapper.c"
        so = Path(cls.tmp.name) / "logic.so"
        src.write_text(WRAPPER)
        subprocess.run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-shared", "-fPIC",
                        "-I", str(HEADER.parent), str(src), "-o", str(so)], check=True)
        cls.lib = ctypes.CDLL(str(so))
        cls.lib.can_schedule.argtypes = [ctypes.c_int, ctypes.c_size_t, ctypes.c_size_t]
        cls.lib.ticket_current.argtypes = [ctypes.c_uint64, ctypes.c_uint64, ctypes.c_size_t,
                                           ctypes.c_size_t, ctypes.c_int]
        cls.lib.cell_matches.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int]
        cls.lib.retry_due.argtypes = [ctypes.c_double, ctypes.c_double]
        cls.lib.reload_assets.argtypes = [ctypes.c_size_t, ctypes.c_size_t, ctypes.c_int]
        cls.lib.preview_decision.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int]

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_visible_work_is_bounded_and_hidden_rows_never_submit(self):
        f = self.lib.can_schedule
        self.assertEqual(f(0, 0, 16), 0)
        self.assertEqual(f(1, 0, 16), 1)
        self.assertEqual(f(1, 15, 16), 1)
        self.assertEqual(f(1, 16, 16), 0)
        self.assertEqual(f(1, 1, 0), 0)

    def test_generation_ticket_and_cell_identity_reject_races(self):
        f = self.lib.ticket_current
        self.assertEqual(f(7, 7, 100, 100, 1), 1)
        self.assertEqual(f(6, 7, 100, 100, 1), 0)  # stale generation
        self.assertEqual(f(7, 7, 100, 101, 1), 0)  # superseded ticket
        self.assertEqual(f(7, 7, 100, 100, 0), 0)  # controller no longer visible
        self.assertEqual(self.lib.cell_matches(1, 1, 1), 1)
        self.assertEqual(self.lib.cell_matches(1, 0, 1), 0)  # reused cell
        self.assertEqual(self.lib.cell_matches(0, 1, 1), 0)  # row now another ID
        self.assertEqual(self.lib.cell_matches(1, 1, 0), 0)  # no longer visible

    def test_failed_placeholder_is_retryable_not_permanently_blacklisted(self):
        f = self.lib.retry_due
        self.assertEqual(f(9.9, 10.0), 0)
        self.assertEqual(f(10.0, 10.0), 1)
        self.assertEqual(f(15.0, 10.0), 1)
        self.assertEqual(f(1.0, 0.0), 1)  # no retry delay means eligible

    def test_metadata_refresh_only_reloads_changed_asset_array(self):
        f = self.lib.reload_assets
        self.assertEqual(f(10, 10, 1), 0)
        self.assertEqual(f(10, 10, 0), 1)
        self.assertEqual(f(10, 11, 1), 1)

    def test_preview_keeps_old_frame_pending_but_clears_invalid_or_explicit(self):
        f = self.lib.preview_decision
        self.assertEqual(f(0, 0, 0), 0)  # pending request: keep displayed animation
        self.assertEqual(f(0, 1, 1), 1)  # valid new frames: replace
        self.assertEqual(f(0, 1, 0), 2)  # invalid result: clear
        self.assertEqual(f(1, 0, 0), 2)  # explicit clear: clear immediately

    def test_production_controllers_are_wired_to_exercised_decisions(self):
        self.assertIn('#import "ICLibraryLoadingLogic.h"', LIB)
        self.assertIn('#import "ICLibraryLoadingLogic.h"', DEC)
        for source in (LIB, DEC):
            self.assertIn("ICLLThumbnailTicketIsCurrent(", source)
            self.assertIn("ICLLVisibleCellIdentityMatches(", source)
            self.assertIn("ICLLCanScheduleThumbnail(", source)
            self.assertIn("ICLLAssetsNeedReload(", source)
        self.assertIn("ICLLPreviewUpdateDecision(0, 0, 0)", DEC)
        self.assertIn("ICLLPreviewUpdateDecision(0, 1, frames != nil)", DEC)
        self.assertIn("ICLLThumbnailRetryDue(now, retry.doubleValue)", LIB)
        self.assertIn("ICLLThumbnailRetryDue(now, retry.doubleValue)", DEC)
        self.assertIn("self.listPreview loadAsset:asset", LIB)
        self.assertIn("ICMediaView *listPreview", LIB)
        self.assertIn("albumExpandedSelectedID", DEC)
        self.assertIn('expandedAlbum ? @"albumExpandedPlaybackSpeed" :', DEC)
        self.assertIn('(compactAlbum ? @"albumPlaybackSpeed" : @"recordingPlaybackSpeed")', DEC)
        self.assertIn('self.preview.playbackSpeed = [(self.syncedPreviewSpeed ?: self.snapshot[playbackKey]) doubleValue];', DEC)
        self.assertIn('rightProfile ? @"recordingRightPlaybackSpeed"', DEC)
        self.assertIn("validatedPreviewDigest", DEC)
        self.assertNotIn("[owner.tableView reloadData]", DEC.split("- (void)refreshSelection {", 1)[1].split("- (void)loadPreview:", 1)[0])

if __name__ == "__main__":
    unittest.main(verbosity=2)
