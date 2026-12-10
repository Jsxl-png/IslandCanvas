#!/usr/bin/env python3
"""Static Objective-C source contracts for native layout batching.
These inspect implementation order and guards; NOT UIKit/device execution.
Run alongside test-measured-signature.py for the executable C numeric tests.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
TWEAK = (ROOT / 'src/Tweak.m').read_text()
PREFS = (ROOT / 'prefs/ICRootListController.m').read_text()
SHARED = (ROOT / 'Shared/ICShared.m').read_text()
HEADER = (ROOT / 'Shared/ICShared.h').read_text()
ABANDON = TWEAK.split('static void ICAbandonNativeUpdate(void) {', 1)[1].split('static void ICFinishNativeUpdate(BOOL settle) {', 1)[0]
LAYOUT = TWEAK.split('static void ICPerformLayout(', 1)[1].split('static void ICLayoutSubviews(', 1)[0]
BEGIN = TWEAK.split('static BOOL ICBeginNativeUpdate(void) {', 1)[1].split('\n}', 1)[0]
FINISH = TWEAK.split('static void ICFinishNativeUpdate(BOOL settle) {', 1)[1].split('static void ICPerformLayout(', 1)[0]
APPLY = TWEAK.split('static void ICApplyNative(', 1)[1].split('/* Revalidate only', 1)[0]
REFRESH = TWEAK.split('static void ICRefresh(void) {', 1)[1].split('static void ICQueueRefresh(void) {', 1)[0]
REVALIDATE = TWEAK.split('static void ICRevalidateNativeAfterLayout(', 1)[1].split('#pragma mark', 1)[0]
STATUS = TWEAK.split('static void ICWriteRuntimeStatus(', 1)[1].split('static void ICRefresh(void) {', 1)[0]

class LayoutContracts(unittest.TestCase):
    def test_native_reapply_precedes_transaction_commit(self):
        self.assertIn('[CATransaction begin]', BEGIN)
        steps = ['ICBeginNativeUpdate()', 'ICRestoreSnapshots(state.records.copy)',
                 '((void (*)(id, SEL))original)(object, selector)',
                 'ICFinishNativeUpdate(originalReturned)']
        positions = [LAYOUT.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertLess(FINISH.index('ICRevalidateNativeAfterLayout(ICChosenHost)'), FINISH.index('[CATransaction commit]'))

    def test_layout_and_full_refresh_share_only_one_outer_transaction(self):
        self.assertIn('BOOL ownsBatch = main && ICBeginNativeUpdate();', LAYOUT)
        self.assertIn('BOOL ownsBatch = ICBeginNativeUpdate();', REFRESH)
        self.assertIn('if (ICLayoutBatchActive) return NO;', BEGIN)
        self.assertIn('if (ownsBatch) ICFinishNativeUpdate(YES);', REFRESH)
        self.assertEqual(BEGIN.count('[CATransaction begin]'), 1)
        self.assertEqual(FINISH.count('[CATransaction commit]'), 1)

    def test_nested_hooks_restore_only_held_records_even_during_refresh(self):
        self.assertIn('if (state.records.count) {', LAYOUT)
        self.assertLess(LAYOUT.index('ICLayoutSuspendedHost = state'), LAYOUT.index('ICRestoreSnapshots(state.records.copy)'))
        self.assertIn('[state.records removeAllObjects]', LAYOUT)
        self.assertNotIn('!ICRefreshing', LAYOUT)
        self.assertIn('static ICHostState *ICLayoutSuspendedHost;', TWEAK)

    def test_only_related_current_owner_is_temporarily_restored(self):
        self.assertIn('ICHostState *state = ICChosenHost;', LAYOUT)
        self.assertIn('if (container &&', LAYOUT)
        self.assertIn('[(UIView *)object isDescendantOfView:container]', LAYOUT)
        self.assertIn('[container isDescendantOfView:(UIView *)object]', LAYOUT)
        self.assertNotIn('ICHosts.allObjects', LAYOUT)

    def test_exception_cleans_before_commit_and_preserves_original_throw(self):
        final = LAYOUT.split('} @finally {', 1)[1]
        for token in ('ICLayoutStack = call.previous', 'if (main && !originalReturned) ICLayoutBatchFailed = YES',
                      'ICFinishNativeUpdate(originalReturned)'):
            self.assertIn(token, final)
        self.assertIn('!settle || ICLayoutBatchFailed', FINISH)
        self.assertIn('ICAbandonNativeUpdate();', FINISH)
        self.assertIn('[chosen restore]', ABANDON)
        self.assertLess(FINISH.index('ICAbandonNativeUpdate();'), FINISH.index('[CATransaction commit]'))
        self.assertIn('ICLayoutSuspendedHost = nil', FINISH)
        self.assertIn('ICLayoutBatchActive = NO', FINISH)
        self.assertIn('call->object == identity && call->hook == hook', LAYOUT)

    def test_original_only_tls_allows_legitimate_layout_during_reapply(self):
        self.assertLess(LAYOUT.index('ICLayoutStack = call.previous'), LAYOUT.index('ICFinishNativeUpdate(originalReturned)'))
        self.assertIn('++ICLayoutEpoch;', LAYOUT)
        self.assertIn('ICLayoutNeedsRevalidate = YES;', LAYOUT)

    def test_original_notifications_cannot_refill_snapshots_mid_layout(self):
        self.assertIn('if (ICLayoutStack || ICRefreshing) { ICLayoutDeferredRefresh = YES; return; }', REFRESH)
        self.assertLess(REFRESH.index('if (ICLayoutStack || ICRefreshing)'), REFRESH.index('ICRefreshing = YES;'))
        self.assertIn('if (ICLayoutDeferredRefresh)', FINISH)
        self.assertIn('ICRefresh();', FINISH)

    def test_stale_apply_epoch_never_uses_old_visibility_or_target(self):
        steps = ['if (epoch != ICLayoutEpoch || ICLayoutBatchFailed)', '[state showIn:',
                 'if (epoch != ICLayoutEpoch) {', 'if (!ICPresentationReady(state))']
        positions = [APPLY.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertGreaterEqual(APPLY.count('epoch != ICLayoutEpoch'), 3)
        self.assertIn('ICLayoutNeedsRevalidate = YES', APPLY)

    def test_settling_is_bounded_and_unstable_updates_fail_open(self):
        self.assertIn('pass < 2', FINISH)
        self.assertIn('ICLayoutDeferredRefresh || ICLayoutNeedsRevalidate', FINISH)
        self.assertIn('ICAbandonNativeUpdate();', FINISH)
        self.assertIn('ICChosenHost = nil', ABANDON)
        self.assertIn('ICQueueRefresh()', ABANDON)
        self.assertNotIn('while (', FINISH)

    def test_system_implicit_animations_not_globally_disabled(self):
        self.assertNotIn('setDisableActions:', LAYOUT + BEGIN + FINISH)
        self.assertNotIn('setAnimationsEnabled:', LAYOUT + BEGIN + FINISH)
        self.assertNotIn('CATransaction flush', TWEAK)

    def test_revalidation_reuses_every_native_gate(self):
        for token in ('state != ICChosenHost', 'ICRefreshing', '!ICLocked',
                      '[ICSettings[@"enabled"] boolValue]', 'ICAsset',
                      '[ICSettings[@"opacity"] doubleValue] > 0', 'ICPlaybackAllowed()',
                      '[ICSettings[@"mode"] integerValue] != 2', 'ICIsObservedHost(element)',
                      'ICCompactContainer(element)', 'container == state.container',
                      'ICFindAttachments(state)', 'ICHostSaysMusic(state, attachments)',
                      'ICNativeFrame(container, attachments)', 'ICFiniteRect(frame)',
                      'ICApplyNative(state, attachments, frame, scanEpoch)', 'ICNativeHidden(state)'):
            self.assertIn(token, REVALIDATE)

    def test_targeted_revalidation_is_not_full_refresh_or_discovery(self):
        for token in ('ICScanExistingHosts(', 'ICRefresh();', 'ICShowFloating(',
                      'ICHosts.allObjects', 'ICInstallHook(', 'ICPollPlayback('):
            self.assertNotIn(token, REVALIDATE)
        self.assertIn('ICRefreshing = YES', REVALIDATE)
        self.assertIn('@finally { ICRefreshing = NO; }', REVALIDATE)
        self.assertIn('[state restore]', REVALIDATE)
        self.assertIn('if (ICChosenHost == state) ICChosenHost = nil', REVALIDATE)

    def test_no_global_hidden_setter_hook_or_black_mask(self):
        self.assertNotIn('@selector(setHidden:)', TWEAK)
        self.assertNotIn('NSSelectorFromString(@"setHidden:")', TWEAK)
        self.assertNotIn('UIColor.blackColor', TWEAK)
        self.assertNotIn('setFrame:', TWEAK)
        self.assertNotIn('layer.hidden = NO', TWEAK)

    def test_failed_batch_cannot_spin_at_main_queue_speed(self):
        self.assertIn('ICNativeRetryAfter = CACurrentMediaTime() + 1;', ABANDON)
        self.assertLess(ABANDON.index('ICChosenHost = nil'), ABANDON.index('[chosen restore]'))
        self.assertIn('BOOL nativeCoolingDown = CACurrentMediaTime() < ICNativeRetryAfter;', REFRESH)
        self.assertIn('if (enabled && mode != 2 && !nativeCoolingDown)', REFRESH)
        self.assertIn('(!nativeCoolingDown || mode == 2)', REFRESH)
        self.assertIn('@"native-layout-unstable"', PREFS)

    def test_freshness_epoch_covers_not_yet_selected_observed_hosts(self):
        self.assertLess(LAYOUT.index('++ICLayoutEpoch'), LAYOUT.index('ICHostState *state = ICChosenHost'))
        self.assertLess(REFRESH.index('NSUInteger scanEpoch = ICLayoutEpoch'), REFRESH.index('for (ICHostState *state in states)'))
        self.assertIn('ICApplyNative(selected, selectedAttachments, selectedFrame, scanEpoch)', REFRESH)
        self.assertLess(REVALIDATE.index('NSUInteger scanEpoch = ICLayoutEpoch'), REVALIDATE.index('ICFindAttachments(state)'))

    def test_native_first_frame_is_suppressed_until_original_hidden(self):
        self.assertIn('self.nativeOutput = YES;', TWEAK)
        self.assertIn('self.media.contentVisible = NO;', TWEAK)
        self.assertIn('self.media.contentReadyChanged = ^', TWEAK)
        self.assertIn('owner.media == weakMedia && owner.loadedAsset &&', TWEAK)
        self.assertIn('weakMedia.isActive && weakMedia.window && !weakMedia.hidden) ICRefresh();', TWEAK)
        self.assertLess(APPLY.index('state.media.contentVisible = NO'), APPLY.index('ICRestoreSnapshots(state.records.copy)'))
        self.assertLess(APPLY.index('a.layer.hidden = YES'), APPLY.index('state.media.contentVisible = hidden'))
        self.assertIn('if (!record.layer.hidden) hidden = NO;', APPLY)

    def test_output_suppression_does_not_deadlock_video_decode(self):
        setter = SHARED.split('- (void)setContentVisible:', 1)[1].split('- (void)notifyContentReadyChanged', 1)[0]
        for token in ('imageView.layer.opacity', 'videoLayer.opacity', 'setDisableActions:YES'):
            self.assertIn(token, setter)
        for token in ('self.hidden =', 'self.active =', '[self.player pause]', '[self updatePlayback]'):
            self.assertNotIn(token, setter)
        self.assertIn('_contentVisible = YES', SHARED)
        self.assertIn('return view.readyToPresent;', TWEAK)
        self.assertIn('self.videoLayer.readyForDisplay : self.imageView.image != nil', SHARED)

    def test_ready_notification_is_synchronous_on_main_and_generation_scoped(self):
        observe = SHARED.split('- (void)observeValueForKeyPath:', 1)[1].split('- (void)setHidden:', 1)[0]
        self.assertIn('generation == view.generation && object == view.videoLayer', observe)
        self.assertIn('if (NSThread.isMainThread) commit(); else dispatch_async', observe)
        self.assertIn('[view notifyContentReadyChanged];', SHARED)
        self.assertIn('contentReadyChanged', HEADER)
        self.assertIn('view.videoLayer.opacity = view.contentVisible ? 1 : 0;', SHARED)

    def test_video_observer_removed_before_teardown_and_on_dealloc(self):
        load = SHARED.split('- (void)loadAsset:', 1)[1].split('- (void)tick:', 1)[0]
        self.assertLess(load.index('removeObserver:self forKeyPath:@"readyForDisplay"'), load.index('[self.player pause]'))
        dealloc = SHARED.split('@implementation ICMediaView', 1)[1].split('- (void)dealloc', 1)[1].split('- (void)applicationBecameActive', 1)[0]
        self.assertIn('[_videoLayer removeObserver:self', dealloc)
        self.assertIn('options:NSKeyValueObservingOptionNew context:&ICVideoReadyContext', load)

    def test_layout_counters_do_not_defeat_unchanged_state_disk_throttle(self):
        before = STATUS.split('lastState = state;', 1)[0]
        after = STATUS.split('lastState = state;', 1)[1]
        for key in ('layoutRestoreCount', 'layoutReapplyCount', 'layoutRejectCount', 'nativeExitCount'):
            self.assertNotIn('@"' + key + '"', before)
            self.assertIn('@"' + key + '"', after)
        self.assertIn('now - lastWrite < 30 && [lastState isEqualToDictionary:state]', STATUS)

    def test_diagnostics_measure_native_hidden_state_and_exit(self):
        for token in ('nativeVisibility', 'ownedCount', 'hiddenCount', 'layoutRestoreCount',
                      'layoutReapplyCount', 'layoutRejectCount', 'lastNativeExitReason', 'nativeExitCount'):
            self.assertIn('@"' + token + '"', STATUS)
        self.assertIn('if (record.layer.hidden) ++hiddenCount;', STATUS)
        self.assertIn('data.length <= 16384', STATUS)
        self.assertIn('@"nativeVisibility"', PREFS)

if __name__ == '__main__':
    print('STATIC LAYOUT CONTRACTS ONLY - not Objective-C execution or device tests.', flush=True)
    unittest.main(verbosity=2)
