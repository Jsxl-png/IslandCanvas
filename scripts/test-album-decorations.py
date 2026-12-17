#!/usr/bin/env python3
"""Album runtime contracts + extracted, compiled production C (-O0 and -O2).

Run normally AND with python3 -O. unittest checks survive optimization. No iOS
runtime simulation, preferences access, network, device or UIKit execution.
"""
import ctypes
import math
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'src/ICAlbumDecorations.m').read_text()
MEDIA = (ROOT / 'Shared/ICDecorationMedia.m').read_text()


def region(start, end):
    return SOURCE.split(start, 1)[1].split(end, 1)[0]


class LeaseHistory(ctypes.Structure):
    _fields_ = [('publishedAt', ctypes.c_double), ('deadline', ctypes.c_double),
                ('exhausted', ctypes.c_int)]


class TransitionLease(ctypes.Structure):
    _fields_ = [('root', ctypes.c_ulong), ('package', ctypes.c_ulong),
                ('window', ctypes.c_ulong), ('roleLayer', ctypes.c_ulong),
                ('roleParent', ctypes.c_ulong), ('roleName', ctypes.c_char_p),
                ('requestID', ctypes.c_ulong), ('installedRequestID', ctypes.c_ulong),
                ('publishedAt', ctypes.c_double), ('deadline', ctypes.c_double),
                ('role', ctypes.c_int), ('compact', ctypes.c_int),
                ('expanded', ctypes.c_int), ('left', ctypes.c_int),
                ('pending', ctypes.c_int)]


class AlbumContracts(unittest.TestCase):
    def test_independent_imports_and_no_source_or_player_access(self):
        for header in ('ICShared.h', 'ICDecorations.h', 'ICDecorationMedia.h', 'ICDecorationBridge.h'):
            self.assertIn(header, SOURCE)
        for forbidden in ('CFPreferences', 'ICReadDecorations(', 'ICReadSettings(',
                          'ICWriteSettings(', 'ICSelectedAsset(', 'ICAssetPath(',
                          'ICDecorationReadMaterial(', 'NSUserDefaults', 'NSHomeDirectory',
                          'NSFileManager', 'ICSettingsNotification', 'AVAudio', 'MediaRemoteNowPlaying',
                          'waveform', 'UDID', 'identifierForVendor', 'removeAllAnimations',
                          'ICExpandedReadMirror(', 'ICExpandedRequestMirror('):
            self.assertNotIn(forbidden, SOURCE)
        self.assertNotIn('ICDecorationBridgeStart(', SOURCE)  # Publisher owns its constructor.

    def test_capability_precedes_request_and_exact_constructor_gate(self):
        start = region('static void ICADStart(void) {', '__attribute__((constructor))')
        self.assertLess(start.index('if (!ICUseExpandedRemoteStore()) return'),
                        start.index('ICADReady = YES'))
        self.assertLess(start.index('ICUseExpandedRemoteStore()'), start.index('ICADChanged()'))
        constructor = SOURCE.split('static void ICADInitialize(void)', 1)[1]
        self.assertIn('#import "../Shared/ICDeviceSupport.h"', SOURCE)
        self.assertIn('if (!ICStartupTargetSupported()) return;', constructor)
        self.assertLess(constructor.index('ICStartupTargetSupported()'),
                        constructor.index('_NSGetExecutablePath'))
        self.assertLess(constructor.index('ICADActor('), constructor.index('dispatch_async('))
        # The portable actor helper is identity evidence, not the full target policy.
        for item in ('_NSGetExecutablePath', 'ICADActor(', 'getuid(), geteuid()',
                     'operatingSystemVersion.majorVersion', 'dispatch_get_main_queue()', 'ICADStart()'):
            self.assertIn(item, constructor)
        self.assertIn('"com.apple.MediaRemoteUI"', SOURCE)
        self.assertNotIn('version >', constructor)

    def test_notifications_never_authorize_and_change_only_retires_inflight(self):
        change = region('static void ICADChanged(void) {', 'static void ICADStart(void)')
        self.assertLess(change.index('++ICADGeneration'), change.index('ICADRequestID ='))
        self.assertRegex(change, r'ICADRequestID\s*=\s*NSUUID\.UUID\.UUIDString\s*;')
        self.assertNotIn('lowercaseString', change)
        self.assertLess(change.index('ICADRequestID ='), change.index('ICADRead()'))
        self.assertIn('40 * NSEC_PER_MSEC', change)
        # Notification changes no installed authority or lease. The former
        # eager revoke/reset expectation contradicted continuity's ACK boundary.
        for forbidden in ('ICADRevoke()', 'ICADHistoryReset(', 'ICADArmLease()',
                          'ICADConfiguration =', 'ICADFrames =', 'ICADInstalledRequestID ='):
            self.assertNotIn(forbidden, change)
        bridge = region('(void)notify_register_dispatch(ICDecorationBridgeChangedNotification',
                        '(void)ICADInstall(); ICADChanged();')
        self.assertIn('ICADRead();', bridge)
        for forbidden in ('ICADConfiguration =', 'ICADFrames =', 'ICADApply(', 'ICADChanged()'):
            self.assertNotIn(forbidden, bridge)
        self.assertIn('notify_register_dispatch(ICDecorationsChangedNotification', SOURCE)

    def test_background_request_read_decode_and_stale_ticket_check(self):
        read = region('static void ICADRead(void) {', 'static void ICADChanged(void)')
        self.assertLess(read.index('dispatch_async(ICADQueue'), read.index('ICDecorationRequest(requestID)'))
        self.assertLess(read.index('ICDecorationRequest(requestID)'),
                        read.index('ICDecorationReadEnvelopeStatus(requestID, &awaiting)'))
        self.assertLess(read.index('ICDecorationReadEnvelopeStatus(requestID, &awaiting)'),
                        read.index('ICDecorationPrepareAsset('))
        self.assertLess(read.index('ICDecorationPrepareAsset('),
                        read.index('ICDecorationFrames *frames'))
        # Decode moved into the shared immutable asset. Do not require a local
        # decode or assume the preflight main-queue revoke occurs after decode.
        self.assertNotIn('ICDecorationDecode(', SOURCE)
        self.assertIn('_material.length ? ICDecorationDecode(_material) : nil', MEDIA)
        completion = read.split('ICDecorationFrames *frames', 1)[1]
        self.assertLess(completion.index('dispatch_async(dispatch_get_main_queue()'),
                        completion.index('ICADTicket(generation, ICADGeneration'))
        self.assertLess(completion.index('ICADTicket(generation, ICADGeneration'),
                        completion.index('ICADConfiguration ='))
        self.assertIn('[requestID isEqualToString:ICADRequestID]', completion)
        self.assertLess(completion.index('ICADTicket(generation, ICADGeneration'),
                        completion.index('ICADHistoryReset(&ICADHistory)'))
        self.assertLess(completion.index('ICADHistoryAdmit(&ICADHistory'),
                        completion.index('ICADConfiguration ='))
        self.assertIn('monotonic, verifiedDeadline)) ICADRevoke();', completion)
        self.assertIn('if (ICADReading) { ICADReadAgain = YES; return; }', read)
        self.assertIn('DISPATCH_QUEUE_SERIAL', SOURCE)

    def test_strict_envelope_and_byte_change_decode_cache(self):
        checked = region('static NSDictionary *ICADCheckedEnvelope(', 'static void ICADRead(void) {')
        for item in ('envelope.count != 5', '[envelope[@"schema"] isEqual:@1]', '30u * 1024u * 1024u',
                     'ICNormalizeDecorations(envelope[@"configuration"])',
                     '[normalized isEqual:envelope[@"configuration"]]',
                     'isEqualToString:requestID', 'ICADLease(now, published, 0, 1)'):
            self.assertIn(item, checked)
        read = region('static void ICADRead(void) {', 'static void ICADChanged(void)')
        self.assertIn('ICDecorationPrepareAsset(config[@"albumSelectedID"], material, ICADCachedAsset)', read)
        self.assertIn('ICADCachedAsset = asset;', read)
        self.assertIn('ICADUsableFrames(asset.frames) ? asset.frames : nil', read)
        self.assertIn('[config[@"albumSelectedID"] isEqual:installedAsset.identifier] &&', read)
        self.assertIn('[material isEqualToData:installedAsset.material]', read)
        prepare = MEDIA.split('ICDecorationAsset *ICDecorationPrepareAsset(', 1)[1].split('@interface ICDecorationFrames', 1)[0]
        for item in ('NSThread.isMainThread', 'material.length > IC_DM_BYTES',
                     '[canonical isEqualToString:previous.identifier]',
                     '[snapshot isEqualToData:previous.material]', 'return previous;',
                     'initWithIdentifier:canonical material:snapshot'):
            self.assertIn(item, prepare)
        self.assertEqual(MEDIA.count('ICDecorationDecode(_material)'), 1)
        self.assertEqual(SOURCE.count('static ICDecorationAsset *ICADCachedAsset;'), 1)

    def test_expiry_uses_own_main_timer_and_no_identical_publication_renewal(self):
        lease = region('static void ICADArmLease(void) {', 'static NSDictionary *ICADCheckedEnvelope')
        for item in ('++ICADLeaseToken', 'ICADHistory.deadline - CACurrentMediaTime()',
                     'dispatch_after', 'dispatch_get_main_queue()', 'ICADRevoke()'):
            self.assertIn(item, lease)
        self.assertIn('verifiedDeadline', SOURCE)
        self.assertIn('fmin(verifiedDeadline,', SOURCE)
        self.assertIn('timerWithTimeInterval:2 repeats:YES', SOURCE)
        self.assertIn('if (!ICADFresh()) ICADRevoke()', SOURCE)

    def test_presentation_revocation_preserves_epoch_history_and_fresh_requires_config(self):
        revoke = region('static void ICADRevoke(void) {', 'static BOOL ICADFresh(void)')
        for item in ('ICADRestoreAll()', 'ICADConfiguration = nil', 'ICADFrames = nil',
                     'ICADHistoryRevoke(&ICADHistory', '++ICADLeaseToken'):
            self.assertIn(item, revoke)
        self.assertNotIn('ICADHistoryReset(', revoke)
        self.assertNotIn('ICADHistory =', revoke)
        fresh = region('static BOOL ICADFresh(void) {', 'static BOOL ICADFiniteRect(')
        self.assertIn('ICADHistoryFresh(&ICADHistory, ICADConfiguration != nil', fresh)
        self.assertEqual(SOURCE.count('ICADHistoryReset(&ICADHistory)'), 1)

    def test_exact_host_and_unique_direct_package(self):
        match = region('static UIView *ICADMatch(', 'static void ICADGeometry(')
        for item in ('object_getClass(root) != ICADArtworkClass',
                     'object_getClass(root.window) != ICADWindowClass',
                     'object_getClass(root.superview) != NSClassFromString(@"MRUActivityAccessoryView")',
                     'for (UIView *child in root.subviews)', 'object_getClass(child) != ICADPackageClass',
                     'if (package) return nil', 'ICADFiniteRect(root.bounds)',
                     'ICADFiniteRect(package.bounds)'):
            self.assertIn(item, match)
        for name in ('MRUActivityArtworkView', 'CCUICAPackageView', 'SBUISystemApertureSecureWindow'):
            self.assertIn('@"' + name + '"', SOURCE)

    def test_compact_only_geometry_sides_and_gate_independence(self):
        geometry = region('static void ICADGeometry(', 'static BOOL ICADUsableFrames(')
        for item in ('config[@"albumEnabled"]', 'ICADCompact(root.bounds.size.width',
                     '[package convertPoint:', 'toView:window', 'ICADSide(center.x',
                     '@"albumLeftScale"', '@"albumRightScale"', '@"albumLeftOffset"',
                     'side < 0 ?', 'CATransform3DConcat', 'originalClips = package.clipsToBounds'):
            self.assertIn(item, geometry)
        effects = region('static void ICADDecorateLayer(', 'static void ICADApply(')
        replacement = effects.split('// Replacement has its own switch;', 1)[1]
        self.assertIn('albumReplacementEnabled', replacement)
        self.assertNotIn('albumEnabled', replacement)
        self.assertIn('albumCircle', effects)
        self.assertIn('ICADSpin(', effects)
        self.assertIn('if (role != 2 && role != -2) return', effects)
        self.assertIn('ICADFresh() || ![ICADConfiguration[@"enabled"] boolValue]', SOURCE)

    def test_precise_layer_roles_square_depth_and_independent_restore_registry(self):
        self.assertIn('ICADSquare(layer.bounds.size.width, layer.bounds.size.height)', SOURCE)
        self.assertIn('ICADRole(layer.name.UTF8String, layer.superlayer.name.UTF8String)', SOURCE)
        self.assertIn('for (unsigned depth = 0; depth <= 7', SOURCE)
        self.assertIn('NSUInteger remaining = 20 - next.count', SOURCE)
        self.assertIn('ICADVisit(depth, atDepth, total)', SOURCE)
        restore = region('static void ICADRestoreAll(void) {', 'static void ICADRevoke(void)')
        self.assertIn('ICADOwnedLayers.allObjects', restore)
        self.assertNotIn('ICADRole(', restore)
        self.assertNotIn('ICADSquare(', restore)
        self.assertNotIn('ICADVisit(', restore)
        self.assertGreaterEqual(SOURCE.count('[NSHashTable weakObjectsHashTable]'), 2)

    def test_owned_compare_restore_and_no_global_animation_removal(self):
        # Restoration was factored, not relaxed: every per-property helper must
        # independently reject an ownership mismatch, and the dispatcher must
        # actually invoke all four helpers before dropping its registry entry.
        restore = region('- (void)restore {', '@end')
        self.assertIn('objc_getAssociatedObject(layer, &ICADLayerKey) != self', restore)
        for helper in ('Geometry', 'Shape', 'Rotation', 'Contents'):
            self.assertIn('[self restore' + helper + ']', restore)
            method = region('- (void)restore' + helper + ' {', '\n}')
            self.assertIn('objc_getAssociatedObject(layer, &ICADLayerKey) != self', method)
        geometry = region('- (void)restoreGeometry {', '- (void)restoreShape {')
        for item in ('CATransform3DEqualToTransform(layer.transform, self.appliedTransform)',
                     'view.layer == layer', 'view.clipsToBounds == self.appliedClips',
                     'layer.transform = self.originalTransform', 'view.clipsToBounds = self.originalClips'):
            self.assertIn(item, geometry)
        shape = region('- (void)restoreShape {', '- (void)restoreRotation {')
        for item in ('layer.cornerRadius == self.appliedRadius', 'layer.masksToBounds == self.appliedMasks',
                     'layer.cornerRadius = self.originalRadius', 'layer.masksToBounds = self.originalMasks'):
            self.assertIn(item, shape)
        for helper, key in (('Rotation', 'ICADRotationKey'), ('Contents', 'ICADContentsKey')):
            method = region('- (void)restore' + helper + ' {', '\n}')
            self.assertIn('[[animation valueForKey:ICADAnimationOwnerKey] isEqual:self.token]', method)
            self.assertIn('[layer removeAnimationForKey:' + key + ']', method)
        contents = region('- (void)restoreContents {', '- (void)restore {')
        self.assertIn('layer.contents == self.appliedContents', contents)
        self.assertIn('layer.contents = self.originalContents', contents)
        self.assertIn('- (void)dealloc {', SOURCE)
        self.assertIn('dispatch_async(dispatch_get_main_queue(), cleanup)', SOURCE)
        self.assertNotIn('active', restore.lower())
        self.assertNotIn('removeAllAnimations', SOURCE)

    def test_restore_before_orig_nested_hooks_and_preserve_bool(self):
        before = region('static ICADState *ICADBefore(', 'static void ICADAfter(')
        self.assertIn('ICADStateFor(object, object_getClass(object) == ICADArtworkClass)', before)
        self.assertIn('state.hookDepth++ == 0', before)
        self.assertIn('if (outermost || structural)', before)
        self.assertIn('[state restore]', before)
        self.assertIn('ICADOwnedLayers.allObjects', before)
        self.assertIn('if (!state || --state.hookDepth != 0) return;', SOURCE)
        self.assertIn('if (ICADFresh() && ICADMatch(root))', before)
        self.assertIn('ICADPrepareNativeLayout(state)', before)
        self.assertIn('if (ICADBeginDetachedTransition(state, root)) return state;', before)
        self.assertIn('ICADTransitionDetachedAuthorized(state)', before)
        prepare = region('static void ICADPrepareNativeLayout(', 'static ICADState *ICADBefore(')
        self.assertIn('[snapshot restoreGeometry]', prepare)
        self.assertIn('[snapshot restoreShape]', prepare)
        self.assertIn('layer.contents = snapshot.originalContents', prepare)
        for forbidden in ('removeAnimation', 'restoreContents]', 'restoreRotation]'):
            self.assertNotIn(forbidden, prepare)
        for name in ('Layout', 'Package', 'Image', 'Move', 'Superview'):
            hook = region('static void ICAD' + name + '(', '\n}')
            structural = 'NO' if name == 'Layout' else 'YES'
            self.assertIn('ICADBefore(object, ' + structural + ')', hook)
            self.assertLess(hook.index('ICADBefore(object, ' + structural + ')'),
                            hook.index('ICAD' + name + 'Original)'))
            self.assertIn('@finally { ICADAfter(state);', hook)
        self.assertIn('void (*)(id, SEL, id, BOOL)', SOURCE)
        self.assertIn('(object, command, image, animated)', SOURCE)
        self.assertIn('@selector(didMoveToWindow)', SOURCE)
        self.assertIn('@selector(didMoveToSuperview)', SOURCE)
        install = region('static BOOL ICADInstall(void) {', '#pragma mark - Independent')
        self.assertIn('Method methods[5];', install)
        self.assertIn('for (unsigned i = 0; i < 5; ++i)', install)

    def test_abi_checked_before_all_class_local_hooks(self):
        signature = region('static BOOL ICADSignature(', 'static BOOL ICADSubclass(')
        for item in ('method_getNumberOfArguments', '"v", YES', '"@", NO', '":", NO',
                     '3, "B", NO', '3, "c", NO'):
            self.assertIn(item, signature)
        install = region('static BOOL ICADInstall(void) {', '#pragma mark - Independent')
        self.assertLess(install.index('ICADSignature(methods[i], i == 2)'), install.index('class_addMethod'))
        self.assertIn('method_getTypeEncoding(methods[i])', install)
        self.assertIn('class_getInstanceMethod(artwork, selectors[i])', install)

    def test_gif_terminal_boundary_and_animation_phase(self):
        self.assertIn('frames.keyTimes.count != frames.images.count + 1', SOURCE)
        self.assertIn('i == frames.images.count && time != 1', SOURCE)
        self.assertIn('[values addObject:values.lastObject]', SOURCE)
        self.assertIn('animation.keyTimes = ICADFrames.keyTimes', SOURCE)
        self.assertIn('animation.calculationMode = kCAAnimationDiscrete', SOURCE)
        self.assertEqual(SOURCE.count('animation.beginTime = [layer convertTime:ICADAnimationEpoch fromLayer:nil]'), 1)
        effects = region('static void ICADDecorateLayer(', 'static void ICADApply(')
        self.assertIn('snapshot.phase = ICDecorationAdvancePhase(snapshot.phase, snapshot.spin, now - snapshot.phaseTime)', effects)
        self.assertIn('animation.fromValue = @(snapshot.phase * 2 * M_PI)', effects)
        self.assertIn('animation.beginTime = now', effects)
        self.assertIn('snapshot.spin != spin || !existing', effects)
        self.assertIn('sameFrames && (ICADFrames.images.count < 2 || owned)', effects)
        self.assertIn('animation.additive = YES', SOURCE)
        self.assertIn('animation.duration = 1 / fabs(spin)', SOURCE)
        for name in ('com.jsxl.islandcanvas.album.rotation', 'com.jsxl.islandcanvas.album.contents'):
            self.assertIn(name, SOURCE)

    def test_pending_ack_retains_only_installed_budget(self):
        read = region('static void ICADRead(void) {', 'static void ICADChanged(void)')
        waiting = read.split('if (!envelope) {', 1)[1].split('} else {', 1)[0]
        self.assertIn('if (!ICADWaitAllowed(awaiting, ![requestID isEqual:ICADInstalledRequestID], ICADFresh())) ICADRevoke();', waiting)
        self.assertIn('ICADPendingRetries++ < 12', waiting)
        self.assertIn('ICADTicket(generation, ICADGeneration', waiting)
        for forbidden in ('ICADHistoryReset(', 'ICADHistoryAdmit(', 'ICADConfiguration =',
                          'ICADFrames =', 'ICADInstalledRequestID =', 'ICADArmLease('):
            self.assertNotIn(forbidden, waiting)
        adoption = read.split('NSTimeInterval wall =', 1)[1]
        self.assertLess(adoption.index('if (![requestID isEqual:ICADInstalledRequestID])'),
                        adoption.index('ICADHistoryReset(&ICADHistory)'))
        self.assertLess(adoption.index('ICADHistoryReset(&ICADHistory)'),
                        adoption.index('ICADHistoryAdmit(&ICADHistory'))
        preflight = read.split('if (!enabled || !sameAsset)', 1)[1].split('asset = ICDecorationPrepareAsset', 1)[0]
        self.assertIn('ICADTicket(generation, ICADGeneration', preflight)
        self.assertIn('restoreContents]', preflight)
        self.assertIn('if (!enabled || !ICADFresh()) ICADRevoke()', preflight)
        self.assertNotIn('ICADHistoryReset(', preflight)

    def test_owned_registry_restores_outside_discovery_budget(self):
        apply = region('static void ICADApply(', 'static void ICADRefresh(void) {')
        self.assertIn('if (!package) { [state restore]; return; }', apply)
        self.assertIn('if (!snapshot.seen || objc_getAssociatedObject(snapshot.layer, &ICADLayerKey) != snapshot)', apply)
        self.assertIn('[snapshot restore]; [state.snapshots removeObject:snapshot]', apply)
        own = region('static ICADLayerSnapshot *ICADOwn(', 'static void ICADRestoreAll(void) {')
        self.assertIn('snapshot.state != state', own)
        self.assertIn('[snapshot restore]; snapshot = nil', own)

    def test_bounded_same_root_transition_wiring_and_revocation(self):
        self.assertIn('// BEGIN PORTABLE ALBUM TRANSITION HELPERS', SOURCE)
        before = region('static ICADState *ICADBefore(', 'static void ICADAfter(')
        apply = region('static void ICADApply(', 'static void ICADRefresh(void)')
        self.assertIn('if (ICADBeginDetachedTransition(state, root)) return state;', before)
        self.assertIn('ICADTransitionDetachedAuthorized(state)', before)
        self.assertIn('ICADResumeAttachedTransition(state, root)', before)
        self.assertIn('if (!root.window && ICADTransitionDetachedAuthorized(state)) return;', apply)
        self.assertIn('if (root.window) { if (!ICADResumeAttachedTransition(state, root)) return; }', apply)
        begin = region('static BOOL ICADBeginDetachedTransition(', 'static BOOL ICADResumeAttachedTransition(')
        self.assertIn('root != state.root', begin)
        self.assertIn('objc_getAssociatedObject(root, &ICADStateKey) != state', begin)
        self.assertIn('ICADHistory.deadline', begin)
        self.assertIn('ICADStateTransitionBegin', begin)
        self.assertIn('state.transition.pending ||', begin)
        self.assertIn('dispatch_after(', begin)
        self.assertIn('[current restore]', begin)
        self.assertNotIn('ICADArmLease', begin)
        self.assertNotIn('ICADHistoryReset', begin)
        self.assertIn('root.window == state.savedWindow', region('static BOOL ICADResumeAttachedTransition(', 'static void ICADApply('))
        self.assertIn('package == state.savedPackage', region('static BOOL ICADResumeAttachedTransition(', 'static void ICADApply('))
        detached = region('static BOOL ICADTransitionDetachedAuthorized(', 'static void ICADForgetTransitionEvidence(')
        self.assertIn('!ICADStateTransitionExpired(state, CACurrentMediaTime()) &&', detached)
        self.assertIn('state.savedPublishedAt == ICADHistory.publishedAt', detached)
        opacity = region('static BOOL ICADTransitionOpacityOwned(', 'static BOOL ICADTransitionAuthorized(')
        self.assertIn('base.state == state && package.layer.opacity == 0 && state.clearArt &&', opacity)
        self.assertIn('state.clearArt.superlayer == state.root.layer', opacity)
        self.assertIn('ICADTransitionClear', region('- (void)restore {', '- (void)detachArt {'))
        self.assertIn('snapshot.frames != ICADFrames || layer.contents != snapshot.appliedContents', region('static void ICADCaptureTransitionEvidence(', 'static BOOL ICADBeginDetachedTransition('))
        transition = region('// BEGIN PORTABLE ALBUM TRANSITION HELPERS', '// END PORTABLE ALBUM TRANSITION HELPERS')
        for helper in ('ICADTransitionDeadline', 'ICADTransitionBegin', 'ICADTransitionMatch',
                       'ICADTransitionExpired', 'ICADTransitionClear'):
            self.assertIn('static ' + ('double' if helper == 'ICADTransitionDeadline' else ('void' if helper == 'ICADTransitionClear' else 'int')) + ' ' + helper, transition)
        self.assertIn('double deadline = now + .4;', transition)
        self.assertIn('lease->pending ||', transition)
        begin_helper = transition.split('static int ICADTransitionBegin(', 1)[1].split('static int ICADTransitionMatch(', 1)[0]
        self.assertIn('lease->pending ||', begin_helper)
        self.assertIn('return deadline < leaseDeadline ? deadline : leaseDeadline;', transition.split('static double ICADTransitionDeadline(', 1)[1].split('static int ICADTransitionBegin(', 1)[0])
        match_helper = transition.split('static int ICADTransitionMatch(', 1)[1].split('static int ICADTransitionExpired(', 1)[0]
        self.assertIn('lease->publishedAt == publishedAt', match_helper)
        self.assertIn('lease->requestID == requestID && lease->installedRequestID == installedRequestID', match_helper)
        expired_helper = transition.split('static int ICADTransitionExpired(', 1)[1].split('static void ICADTransitionClear(', 1)[0]
        self.assertIn('now >= lease->deadline', expired_helper)
        self.assertIn('state.savedRequestID && [state.savedRequestID isEqualToString:ICADRequestID]', region('static BOOL ICADTransitionDetachedAuthorized(', 'static void ICADForgetTransitionEvidence('))
        self.assertIn('ICADCaptureTransitionEvidence(state, root, package, presentation, left);', apply)

    def test_contract_mutations_cannot_weaken_continuity_safety(self):
        # Mutates in-memory source fixtures ONLY, never production files. These
        # demonstrate that moving assertions to helpers did not lose the guards.
        from unittest.mock import patch
        mutations = (
            ('test_owned_compare_restore_and_no_global_animation_removal',
             '- (void)restoreGeometry {\n    CALayer *layer = self.layer;\n    if (!layer || objc_getAssociatedObject(layer, &ICADLayerKey) != self) return;',
             '- (void)restoreGeometry {\n    CALayer *layer = self.layer;\n    if (!layer) return;'),
            ('test_restore_before_orig_nested_hooks_and_preserve_bool',
             'if (ICADFresh() && ICADMatch(root)) {\n            ICADPrepareNativeLayout(state);',
             'if (NO && ICADMatch(root)) {\n            ICADPrepareNativeLayout(state);'),
            ('test_pending_ack_retains_only_installed_budget',
             'if (!ICADWaitAllowed(awaiting, ![requestID isEqual:ICADInstalledRequestID], ICADFresh())) ICADRevoke();',
             'if (!awaiting) ICADRevoke();'),
            ('test_notifications_never_authorize_and_change_only_retires_inflight',
             '++ICADGeneration; ICADPendingRetries = 0;',
             '++ICADGeneration; ICADHistoryReset(&ICADHistory); ICADPendingRetries = 0;'),
            ('test_owned_registry_restores_outside_discovery_budget',
             'if (!snapshot.seen || objc_getAssociatedObject(snapshot.layer, &ICADLayerKey) != snapshot)',
             'if (!snapshot.seen)'),
            ('test_bounded_same_root_transition_wiring_and_revocation',
             'return deadline < leaseDeadline ? deadline : leaseDeadline;',
             'return deadline;'),
            ('test_bounded_same_root_transition_wiring_and_revocation',
             'lease->pending || !root ||',
             '0 || !root ||'),
            ('test_bounded_same_root_transition_wiring_and_revocation',
             'now >= lease->deadline;',
             'now < lease->deadline;'),
            ('test_bounded_same_root_transition_wiring_and_revocation',
             'lease->publishedAt == publishedAt && lease->role == role',
             'lease->role == role'),
            ('test_bounded_same_root_transition_wiring_and_revocation',
             'lease->requestID == requestID && lease->installedRequestID == installedRequestID &&',
             'lease->installedRequestID == installedRequestID &&'),
            ('test_bounded_same_root_transition_wiring_and_revocation',
             'base.state == state && package.layer.opacity == 0 && state.clearArt &&',
             'package.layer.opacity == 0 && state.clearArt &&'),
        )
        for test, old, new in mutations:
            with self.subTest(contract=test):
                self.assertIn(old, SOURCE)
                with patch.dict(globals(), SOURCE=SOURCE.replace(old, new, 1)):
                    with self.assertRaises(AssertionError):
                        getattr(self, test)()


class ProductionC(unittest.TestCase):
    """Executes verbatim compiled helpers, not a reimplemented Python lease.

    Multi-helper sequences are explicit protocol compositions, not execution of
    Objective-C callers/queues/UIKit; source contracts above check that wiring.
    """
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('A local C compiler is required; do not count skipped production tests as PASS')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-album-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = pathlib.Path(cls.temp.name)
        helpers = region('// BEGIN PORTABLE ALBUM HELPERS', '// END PORTABLE ALBUM HELPERS').split('\n', 1)[1]
        helpers = re.sub(r'\bstatic (?=(?:int|double|void) ICAD)', '', helpers)
        path = directory / 'production.c'
        path.write_text('#include <math.h>\n#include <string.h>\n' + helpers)
        cls.libs = []
        for optimization in ('-O0', '-O2'):
            output = directory / (optimization + '.so')
            subprocess.run([compiler, '-std=c11', '-shared', '-fPIC', optimization,
                            '-Wall', '-Wextra', '-Werror', str(path), '-lm', '-o', str(output)],
                           check=True, capture_output=True, text=True)
            lib = ctypes.CDLL(str(output))
            signatures = {
                'ICADActor': ([ctypes.c_char_p] * 3 + [ctypes.c_uint] * 2 + [ctypes.c_long], ctypes.c_int),
                'ICADRect': ([ctypes.c_double] * 4, ctypes.c_int),
                'ICADSquare': ([ctypes.c_double] * 2, ctypes.c_int),
                'ICADCompact': ([ctypes.c_double] * 2, ctypes.c_int),
                'ICADSide': ([ctypes.c_double] * 3, ctypes.c_int),
                'ICADRole': ([ctypes.c_char_p] * 2, ctypes.c_int),
                'ICADVisit': ([ctypes.c_uint] * 3, ctypes.c_int),
                'ICADSpin': ([ctypes.c_int] * 4 + [ctypes.c_double, ctypes.c_int], ctypes.c_double),
                'ICADLease': ([ctypes.c_double] * 4, ctypes.c_int),
                'ICADTicket': ([ctypes.c_ulong] * 2 + [ctypes.c_int], ctypes.c_int),
                'ICADWaitAllowed': ([ctypes.c_int] * 3, ctypes.c_int),
                'ICADHistoryReset': ([ctypes.POINTER(LeaseHistory)], None),
                'ICADHistoryRevoke': ([ctypes.POINTER(LeaseHistory)] + [ctypes.c_double] * 2, None),
                'ICADHistoryFresh': ([ctypes.POINTER(LeaseHistory), ctypes.c_int] +
                                     [ctypes.c_double] * 2, ctypes.c_int),
                'ICADHistoryAdmit': ([ctypes.POINTER(LeaseHistory)] + [ctypes.c_double] * 4, ctypes.c_int),
                'ICADTransitionDeadline': ([ctypes.c_double] * 2, ctypes.c_double),
                'ICADTransitionBegin': ([ctypes.POINTER(TransitionLease)] + [ctypes.c_ulong] * 5 +
                    [ctypes.c_char_p] + [ctypes.c_ulong] * 2 + [ctypes.c_double] +
                    [ctypes.c_int] * 6 + [ctypes.c_double] * 2, ctypes.c_int),
                'ICADTransitionMatch': ([ctypes.POINTER(TransitionLease)] + [ctypes.c_ulong] * 5 +
                    [ctypes.c_char_p] + [ctypes.c_ulong] * 2 + [ctypes.c_double] +
                    [ctypes.c_int] * 6, ctypes.c_int),
                'ICADTransitionExpired': ([ctypes.POINTER(TransitionLease), ctypes.c_double], ctypes.c_int),
                'ICADTransitionClear': ([ctypes.POINTER(TransitionLease)], None),
            }
            for name, (arguments, result) in signatures.items():
                getattr(lib, name).argtypes = arguments
                getattr(lib, name).restype = result
            cls.libs.append(lib)

    def test_exact_actor_all_credentials_and_versions(self):
        good = [b'com.apple.MediaRemoteUI', b'MediaRemoteUI',
                b'/System/Library/PrivateFrameworks/MediaRemoteUI.framework/Support/MediaRemoteUI', 501, 501, 16]
        for lib in self.libs:
            self.assertEqual(lib.ICADActor(*good), 1)
            for version in (17, 18, 26):
                changed = list(good); changed[-1] = version
                self.assertEqual(lib.ICADActor(*changed), 1)
            for position in range(3):
                for bad in (None, b'', b'wrong', good[position] + b'/suffix', good[position].lower()):
                    if bad == good[position]:
                        continue
                    changed = list(good); changed[position] = bad
                    self.assertEqual(lib.ICADActor(*changed), 0)
            for uid, euid in ((0, 0), (0, 501), (501, 0), (502, 501), (501, 502)):
                changed = list(good); changed[3:5] = [uid, euid]
                self.assertEqual(lib.ICADActor(*changed), 0)
            for version in (-1, 0, 15):
                changed = list(good); changed[-1] = version
                self.assertEqual(lib.ICADActor(*changed), 0)

    def test_finite_rect_compact_square_boundaries(self):
        for lib in self.libs:
            for value in (math.nan, math.inf, -math.inf):
                for position in range(4):
                    values = [0, 0, 24, 24]; values[position] = value
                    self.assertEqual(lib.ICADRect(*values), 0)
            for width, height, compact, square in (
                    (24, 24, 1, 1), (50, 30, 1, 0), (50.001, 30, 0, 0),
                    (30, 30.001, 0, 1), (100, 100, 0, 1), (24, 24.499, 1, 1),
                    (24, 24.5, 1, 0), (0, 0, 0, 0), (-1, -1, 0, 0),
                    (math.nan, 24, 0, 0), (24, math.inf, 0, 0)):
                self.assertEqual(lib.ICADCompact(width, height), compact)
                self.assertEqual(lib.ICADSquare(width, height), square)

    def test_package_center_side_is_window_relative_and_midpoint_fails_closed(self):
        for lib in self.libs:
            for center, origin, width, expected in (
                    (10, 0, 100, -1), (90, 0, 100, 1), (50, 0, 100, 0),
                    (110, 100, 100, -1), (190, 100, 100, 1), (150, 100, 100, 0),
                    (-1, 0, 100, 0), (101, 0, 100, 0), (1, 0, 0, 0),
                    (math.nan, 0, 100, 0), (1, math.inf, 100, 0), (1, 0, math.inf, 0)):
                self.assertEqual(lib.ICADSide(center, origin, width), expected)

    def test_roles_require_both_names_and_exact_parent(self):
        expected = {(b'front', b'rotater'): 1, (b'back', b'rotater'): 1,
                    (b'albumart-front', b'front'): 2, (b'albumart-back', b'back'): -2}
        names = [None, b'', b'front', b'back', b'rotater', b'albumart-front',
                 b'albumart-back', b'albumart-front-extra', b'Front']
        for lib in self.libs:
            for name in names:
                for parent in names:
                    self.assertEqual(lib.ICADRole(name, parent), expected.get((name, parent), 0))

    def test_transition_deadline_is_capped_by_source_lease_and_never_renewed(self):
        for lib in self.libs:
            self.assertAlmostEqual(lib.ICADTransitionDeadline(10.0, 16.0), 10.4)
            self.assertAlmostEqual(lib.ICADTransitionDeadline(10.0, 10.2), 10.2)
            self.assertEqual(lib.ICADTransitionDeadline(10.0, 10.0), 0)
            self.assertEqual(lib.ICADTransitionDeadline(math.nan, 16.0), 0)
            lease = TransitionLease()
            args = (ctypes.byref(lease), 101, 202, 303, 404, 505, b'albumart-front',
                    606, 707, 100.0, 2, 1, 1, 1, 1, 1, 10.0, 16.0)
            self.assertEqual(lib.ICADTransitionBegin(*args), 1)
            self.assertAlmostEqual(lease.deadline, 10.4)
            original_deadline = lease.deadline
            # Repeated lifecycle notifications cannot renew the transition.
            self.assertEqual(lib.ICADTransitionBegin(*args), 0)
            self.assertEqual(lease.deadline, original_deadline)
            match = (ctypes.byref(lease), 101, 202, 303, 404, 505, b'albumart-front',
                     606, 707, 100.0, 2, 1, 1, 1, 1, 1)
            self.assertEqual(lib.ICADTransitionMatch(*match), 1)
            self.assertEqual(lib.ICADTransitionExpired(ctypes.byref(lease), 10.399), 0)
            self.assertEqual(lib.ICADTransitionExpired(ctypes.byref(lease), 10.4), 1)
            # Same-class but changed root/window/package/role/source is not same host.
            for index, value in ((1,999),(2,999),(3,999),(4,999),(5,999),(6,b'albumart-back'),
                                 (7,999),(8,999),(9,101.0)):
                changed = list(match); changed[index] = value
                self.assertEqual(lib.ICADTransitionMatch(*changed), 0)
            lib.ICADTransitionClear(ctypes.byref(lease))
            self.assertEqual(lease.pending, 0)
            # Invalid ownership/authority or a missing pinned identity fails closed.
            for index in (1,2,3,4,5,7,8,14,15):
                bad = TransitionLease()
                values = list(args); values[0] = ctypes.byref(bad); values[index] = 0
                self.assertEqual(lib.ICADTransitionBegin(*values), 0)

    def test_discovery_bound_is_depth_0_to_7_twenty_per_depth_160_total(self):
        for lib in self.libs:
            count = 0
            for depth in range(10):
                for at_depth in range(25):
                    permitted = depth <= 7 and at_depth < 20 and count < 160
                    actual = lib.ICADVisit(depth, at_depth, count)
                    self.assertEqual(bool(actual), permitted)
                    if actual:
                        count += 1
            self.assertEqual(count, 160)
            self.assertEqual(lib.ICADVisit(7, 19, 159), 1)
            self.assertEqual(lib.ICADVisit(8, 0, 0), 0)
            self.assertEqual(lib.ICADVisit(0, 20, 0), 0)
            self.assertEqual(lib.ICADVisit(0, 0, 160), 0)

    def test_spin_gates_speed_and_opposite_backface(self):
        for lib in self.libs:
            for enabled in (0, 1):
                for album in (0, 1):
                    for rotation in (0, 1):
                        for direction in (-2, -1, 0, 1, 2):
                            for speed in (.09, .1, .25, 1, 3, 3.01, math.nan, math.inf):
                                valid = enabled and album and rotation and direction in (-1, 1) and .1 <= speed <= 3
                                front = direction * speed if valid else 0
                                self.assertEqual(lib.ICADSpin(enabled, album, rotation, direction, speed, 0), front)
                                self.assertEqual(lib.ICADSpin(enabled, album, rotation, direction, speed, 1), -front)

    def test_six_second_lease_future_stale_deadline_and_bad_clocks(self):
        for lib in self.libs:
            for values, expected in (
                    ((100, 100, 10, 16), 1), ((106, 100, 15.9, 16), 1),
                    ((106.00001, 100, 15, 16), 0), ((99.9, 100, 10, 16), 0),
                    ((100, 100, 16, 16), 0), ((100, 100, 16.01, 16), 0),
                    ((100, 0, 10, 16), 0), ((100, 100, 0, 0), 0)):
                self.assertEqual(lib.ICADLease(*values), expected)
            for position in range(4):
                for bad in (math.nan, math.inf, -math.inf):
                    values = [100, 100, 10, 16]; values[position] = bad
                    self.assertEqual(lib.ICADLease(*values), 0)

    def test_expiry_revoke_wall_rollback_equal_and_older_replay_then_new_publication(self):
        for lib in self.libs:
            with self.subTest(optimization=lib._name):
                history = LeaseHistory(); ref = ctypes.byref(history)
                self.assertEqual(lib.ICADHistoryFresh(ref, 1, 100, 10), 0)
                self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
                # Monotonic budget is spent, but the wall clock says only .5s old.
                self.assertEqual(lib.ICADHistoryFresh(ref, 1, 100.5, 16.25), 0)
                lib.ICADHistoryRevoke(ref, 100.5, 16.25)
                self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (100, 16, 1))
                self.assertEqual(lib.ICADHistoryAdmit(ref, 100.5, 100, 16.25, 21.75), 0)
                self.assertEqual(lib.ICADHistoryAdmit(ref, 100.5, 99.75, 16.25, 21.5), 0)
                self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (100, 16, 1))
                # Only a strictly newer, valid publication receives a new budget.
                self.assertEqual(lib.ICADHistoryAdmit(ref, 100.5, 100.25, 16.5, 22.25), 1)
                self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (100.25, 22.25, 0))
                self.assertEqual(lib.ICADHistoryFresh(ref, 1, 100.5, 16.5), 1)
                self.assertEqual(lib.ICADHistoryFresh(ref, 0, 100.5, 16.5), 0)

    def test_same_publication_only_shortens_and_expiry_without_timer_cannot_renew(self):
        for lib in self.libs:
            history = LeaseHistory(); ref = ctypes.byref(history)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 101, 100, 11, 15), 1)
            self.assertEqual(history.deadline, 15)  # Earlier verified budget wins.
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100.1, 100, 12, 17.9), 1)
            self.assertEqual(history.deadline, 15)  # Rollback cannot undo shortening.
            # Even when main's expiry callback has not yet run, adoption spends
            # the retained deadline rather than replacing it with 20.5.
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100.5, 100, 15, 20.5), 0)
            self.assertEqual((history.deadline, history.exhausted), (15, 1))
            lib.ICADHistoryRevoke(ref, 100, 15.5)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 15.5, 21.5), 0)
            self.assertEqual(history.deadline, 15)

    def test_transient_revoke_keeps_budget_but_no_config_is_never_fresh(self):
        for lib in self.libs:
            history = LeaseHistory(); ref = ctypes.byref(history)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
            lib.ICADHistoryRevoke(ref, 101, 11)
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (100, 16, 0))
            self.assertEqual(lib.ICADHistoryFresh(ref, 0, 101, 11), 0)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100.5, 100, 12, 17.5), 1)
            self.assertEqual(history.deadline, 16)
            lib.ICADHistoryRevoke(ref, 106.1, 12.1)  # Wall expiry is sticky too.
            self.assertEqual(history.exhausted, 1)
            self.assertEqual(lib.ICADHistoryFresh(ref, 1, 100.5, 12.2), 0)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100.5, 100, 12.2, 17.7), 0)

    def test_older_replay_cannot_replace_live_high_water_or_rearm_prior_publication(self):
        for lib in self.libs:
            history = LeaseHistory(); ref = ctypes.byref(history)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 102, 102, 12, 18), 1)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 102.25, 100, 12.25, 18), 0)
            lib.ICADHistoryRevoke(ref, 102.25, 12.25)  # Main revokes rejected results.
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (102, 18, 0))
            self.assertEqual(lib.ICADHistoryFresh(ref, 0, 102.25, 12.25), 0)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 102.25, 102, 12.5, 18.25), 1)
            self.assertEqual(history.deadline, 18)  # Not 18.25 after the older replay.
            lib.ICADHistoryRevoke(ref, 102.5, 18)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 102.5, 100, 18, 21.5), 0)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 102.5, 102, 18, 23.5), 0)
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (102, 18, 1))

    def test_newer_publication_expired_in_flight_retains_its_own_tombstone(self):
        for lib in self.libs:
            history = LeaseHistory(); ref = ctypes.byref(history)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
            # New envelope verified on the reader, then decoding consumed its lease.
            self.assertEqual(lib.ICADHistoryAdmit(ref, 101.5, 101, 18, 17), 0)
            lib.ICADHistoryRevoke(ref, 101.5, 18)
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (101, 17, 1))
            self.assertEqual(lib.ICADHistoryAdmit(ref, 101.5, 100, 18.25, 22.75), 0)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 101.5, 101, 18.25, 23.75), 0)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 101.5, 101.5, 18.5, 24.5), 1)
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (101.5, 24.5, 0))

    def test_history_reset_epoch_and_inflight_generation_and_uuid_gate(self):
        for lib in self.libs:
            history = LeaseHistory(); ref = ctypes.byref(history)
            self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
            lib.ICADHistoryRevoke(ref, 100.5, 16.5)
            self.assertEqual(history.exhausted, 1)
            # Explicit protocol composition using production helper calls, NOT
            # execution of ICADRead/UIKit. A source event increments generation
            # and UUID only; the existing exhausted tombstone survives waiting.
            # Only a CURRENT strict ACK resets the installed request history.
            old_generation, current_generation = 7, 8
            tombstone = bytes(history)
            self.assertEqual(lib.ICADWaitAllowed(1, 1, 0), 0)
            for generation, same_id in ((old_generation, 1), (old_generation, 0), (current_generation, 0)):
                if lib.ICADTicket(generation, current_generation, same_id):
                    lib.ICADHistoryReset(ref)
                self.assertEqual(bytes(history), tombstone)
            self.assertEqual(lib.ICADTicket(current_generation, current_generation, 1), 1)
            if lib.ICADTicket(current_generation, current_generation, 1):
                lib.ICADHistoryReset(ref)
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (0, 0, 0))
            self.assertEqual(lib.ICADHistoryFresh(ref, 0, 99, 17), 0)
            # A different strictly acknowledged epoch may use a lower timestamp
            # after rollback; duplicate publications in one epoch still cannot.
            self.assertEqual(lib.ICADHistoryAdmit(ref, 99, 99, 17, 23), 1)
            self.assertEqual((history.publishedAt, history.deadline, history.exhausted), (99, 23, 0))
            self.assertEqual(lib.ICADHistoryFresh(ref, 1, 99, 17), 1)
            before = bytes(history)
            if lib.ICADTicket(old_generation, current_generation, 1):
                lib.ICADHistoryAdmit(ref, 100, 100, 18, 24)
            self.assertEqual(bytes(history), before)  # Old in-flight result cannot spend/replace history.

    def test_history_rejects_nonfinite_inputs_and_invalid_publications(self):
        for lib in self.libs:
            for position in range(4):
                for bad in (math.nan, math.inf, -math.inf):
                    history = LeaseHistory(); ref = ctypes.byref(history)
                    self.assertEqual(lib.ICADHistoryAdmit(ref, 100, 100, 10, 16), 1)
                    before = bytes(history)
                    values = [101, 101, 11, 17]; values[position] = bad
                    self.assertEqual(lib.ICADHistoryAdmit(ref, *values), 0)
                    self.assertEqual(bytes(history), before)
            for wall, published, monotonic, deadline in (
                    (100, 0, 10, 16), (100, -1, 10, 16), (100, 101, 10, 16),
                    (107, 100, 10, 16), (100, 100, 10, 10), (100, 100, 10, 0)):
                history = LeaseHistory(); ref = ctypes.byref(history)
                self.assertEqual(lib.ICADHistoryAdmit(ref, wall, published, monotonic, deadline), 0)
                self.assertEqual(lib.ICADHistoryFresh(ref, 1, wall, monotonic), 0)

    def test_generation_and_request_must_both_match(self):
        for lib in self.libs:
            for generation in (0, 1, 4, 100000):
                self.assertEqual(lib.ICADTicket(generation, generation, 1), 1)
                self.assertEqual(lib.ICADTicket(generation, generation, 0), 0)
                self.assertEqual(lib.ICADTicket(generation, generation + 1, 1), 0)
                self.assertEqual(lib.ICADTicket(generation + 1, generation, 1), 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
