#!/usr/bin/env python3
"""Linux static source contracts only; NOT Objective-C execution or device tests.

Run: python3 scripts/test-animation-contracts.py
Only reads Shared/ICShared.{h,m}; requires Python 3's standard library, no SDK.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
HEADER = (ROOT / 'Shared/ICShared.h').read_text(encoding='utf-8')
SOURCE = (ROOT / 'Shared/ICShared.m').read_text(encoding='utf-8')
MEDIA = SOURCE.split('@implementation ICMediaView\n', 1)[1]
KEY = 'ICImageRotationAnimationKey'


def section(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


def method(signature):
    return section(MEDIA, signature + ' {', '\n- (')


DEFAULTS = section(SOURCE, 'static NSDictionary *ICDefaults(void) {', '\n}')
NORMALIZE = section(SOURCE, 'static NSDictionary *ICNormalizeSettings(NSDictionary *s) {', '\n}')
ROTATION = method('- (void)updateImageRotation:(BOOL)playing')
LOAD = method('- (void)loadAsset:(NSDictionary *)asset')
LEGACY_DEFAULTS = {
    'enabled': '@NO', 'mode': '@0', 'selectedID': '@""', 'speed': '@1.0',
    'size': '@28.0', 'offsetX': '@0.0', 'offsetY': '@0.0', 'opacity': '@1.0',
    'fitMode': '@0', 'showWhenPaused': '@NO',
}


class AnimationContracts(unittest.TestCase):
    def test_public_api_and_default_opt_out(self):
        self.assertRegex(HEADER, r'@property\(nonatomic\) BOOL rotatesImages;')
        self.assertRegex(HEADER, r'@property\(nonatomic\) double rotationDuration;')
        configure = method('- (void)configureMediaView')
        self.assertIn('_rotatesImages = NO; _rotationDuration = 8;', configure)
        self.assertIn('_speed = 1; _active = YES;', configure)

    def test_legacy_defaults_and_exact_settings_whitelist(self):
        expected = dict(LEGACY_DEFAULTS, rotateArtwork='@NO', rotationDuration='@8.0')
        for key, value in expected.items():
            self.assertRegex(DEFAULTS, r'@"' + key + r'"\s*:\s*' + re.escape(value) + r'\s*[,}]')
        expanded = {
            'expandedEnabled', 'expandedSelectedID', 'expandedSpeed', 'expandedSize',
            'expandedOffsetX', 'expandedOffsetY', 'expandedOpacity', 'expandedFitMode',
            'expandedShowWhenPaused', 'expandedRotateArtwork', 'expandedRotationDuration',
        }
        for body in (DEFAULTS, NORMALIZE):
            keys = set(re.findall(r'@"(\w+)"\s*:', body))
            self.assertEqual(keys, set(expected) | expanded)
            self.assertEqual(keys - expanded, set(expected))  # Original compact whitelist unchanged.
        self.assertIn('return @{', NORMALIZE)  # Explicit whitelist, not pass-through.

    def test_rotation_setting_types_bounds_and_nonfinite_fallback(self):
        self.assertIn('@"rotateArtwork":@(ICBoolean(s[@"rotateArtwork"], NO))', NORMALIZE)
        self.assertIn('@"rotationDuration":@(ICNumber(s[@"rotationDuration"], 8, 2, 30))', NORMALIZE)
        number = section(SOURCE, 'static double ICNumber(', '\n}')
        boolean = section(SOURCE, 'static BOOL ICBoolean(', '\n}')
        self.assertIn('[value isKindOfClass:NSNumber.class]', number)
        self.assertIn('isfinite(n) ? fmin(high, fmax(low, n)) : fallback', number)
        self.assertIn('[value isKindOfClass:NSNumber.class] ? [value boolValue] : fallback', boolean)

    def test_legacy_normalization_is_preserved(self):
        specs = {
            'speed': '1, .25, 4', 'size': '28, 16, 64', 'offsetX': '0, -120, 120',
            'offsetY': '0, -60, 160', 'opacity': '1, 0, 1',
            'mode': '0, 0, 2', 'fitMode': '0, 0, 1',
        }
        for key, bounds in specs.items():
            self.assertIn('ICNumber(s[@"' + key + '"], ' + bounds + ')', NORMALIZE)
        for key in ('enabled', 'showWhenPaused'):
            self.assertIn('ICBoolean(s[@"' + key + '"], NO)', NORMALIZE)
        self.assertIn('ICUUID(s[@"selectedID"]) ?: @""', NORMALIZE)

    def test_settings_merge_precedes_normalization_and_atomic_write(self):
        write = section(SOURCE, 'BOOL ICWriteSettings(', '\nNSArray<NSDictionary *> *ICReadLibrary(')
        steps = ['ICWithStore(', '[ICSettingsLocked(root) mutableCopy]',
                 '[merged addEntriesFromDictionary:input]', 'ICNormalizeSettings(merged)',
                 'ICAtomicPlist(root, @"settings.plist", normalized, inner)', 'if (ok) ICNotify()']
        positions = [write.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertIn('if (selected.length && !ICAssetLocked(root, selected))', write)
        locked = section(SOURCE, 'static NSDictionary *ICSettingsLocked(', '\n}')
        self.assertIn('ICNormalizeSettings(ICPlistAt(root, @"settings.plist") ?: ICDefaults())', locked)
        deletion = section(SOURCE, 'BOOL ICDeleteAsset(', '\n/* A cancellation ticket')
        self.assertIn('[ICSettingsLocked(root) mutableCopy]', deletion)
        self.assertIn('ICAtomicPlist(root, @"settings.plist", settings, inner)', deletion)

    def test_setters_marshal_to_main_and_update_playback(self):
        for signature, assignment in (
            ('- (void)setRotatesImages:(BOOL)rotatesImages', '_rotatesImages = rotatesImages;'),
            ('- (void)setRotationDuration:(double)rotationDuration', '_rotationDuration ='),
            ('- (void)setSpeed:(double)speed', '_speed ='),
        ):
            body = method(signature)
            self.assertIn('if (!NSThread.isMainThread)', body)
            self.assertLess(body.index('dispatch_async(dispatch_get_main_queue()'), body.index(assignment))
            self.assertIn('[self updatePlayback]', body)
        duration = method('- (void)setRotationDuration:(double)rotationDuration')
        self.assertIn('isfinite(rotationDuration) ? fmin(30, fmax(2, rotationDuration)) : 8', duration)
        self.assertIn('isfinite(speed) ? fmin(4, fmax(.25, speed)) : 1', method('- (void)setSpeed:(double)speed'))

    def test_rotation_requires_playing_ready_image_and_excludes_video(self):
        guard = ROTATION.split('/* Never change', 1)[0]
        for condition in ('!self.rotatesImages', '!playing', '!self.imageView.image',
                          'self.imageView.hidden', 'self.player', 'self.videoLayer'):
            self.assertIn(condition, guard)
        self.assertIn('[layer removeAnimationForKey:' + KEY + '];', guard)
        self.assertIn('return;', guard)
        self.assertIn('CALayer *layer = self.imageView.layer;', guard)

    def test_native_named_linear_animation_only_on_content(self):
        self.assertIn('static NSString * const ' + KEY + ' = @"com.jsxl.islandcanvas.image-rotation";', SOURCE)
        for token in ('CABasicAnimation *rotation', 'animationWithKeyPath:@"transform.rotation.z"',
                      'rotation.fromValue = @0', 'rotation.toValue = @(2.0 * M_PI)',
                      'rotation.repeatCount = HUGE_VALF', 'kCAMediaTimingFunctionLinear',
                      '[layer addAnimation:rotation forKey:' + KEY + ']'):
            self.assertIn(token, ROTATION)
        self.assertEqual(MEDIA.count('addAnimation:'), 1)
        self.assertNotIn('self.layer', ROTATION)
        self.assertNotIn('videoLayer addAnimation', MEDIA)

    def test_speed_updates_duration_without_restarting_unchanged_animation(self):
        self.assertIn('double duration = self.rotationDuration / self.speed;', ROTATION)
        self.assertIn('[layer animationForKey:' + KEY + ']', ROTATION)
        self.assertIn('if (current && fabs(current.duration - duration) < .0001) return;', ROTATION)
        self.assertIn('rotation.duration = duration;', ROTATION)
        playback = method('- (void)updatePlayback')
        self.assertLess(playback.index('if (!NSThread.isMainThread)'), playback.index('BOOL playing = [self shouldPlay]'))
        self.assertIn('[self updateImageRotation:playing]', playback)
        self.assertEqual(MEDIA.count('[self updateImageRotation:'), 1)

    def test_stop_and_visibility_transitions_reuse_existing_playback_gate(self):
        for signature in ('- (void)setActive:(BOOL)active', '- (void)setHidden:(BOOL)hidden',
                          '- (void)setAlpha:(CGFloat)alpha', '- (void)didMoveToWindow',
                          '- (void)didMoveToSuperview', '- (void)layoutSubviews',
                          '- (void)applicationBecameActive', '- (void)applicationBecameInactive'):
            self.assertIn('[self updatePlayback]', method(signature))
        gate = method('- (BOOL)shouldPlay')
        for token in ('!self.active', '!self.applicationActive && !systemRenderer', '!self.window',
                      'CGRectIsEmpty(self.bounds)', 'v = v.superview', 'v.hidden || v.alpha <= .001'):
            self.assertIn(token, gate)

    def test_asset_change_clear_and_dealloc_remove_only_owned_key(self):
        remove = '[self.imageView.layer removeAnimationForKey:' + KEY + '];'
        self.assertIn(remove, LOAD)
        self.assertLess(LOAD.index(remove), LOAD.index('self.imageView.image = nil'))
        self.assertLess(LOAD.index(remove), LOAD.index('if (!uuid) return'))
        self.assertLess(LOAD.index(remove), LOAD.index('[self.decodeQueue addOperationWithBlock:'))
        self.assertIn('[_imageView.layer removeAnimationForKey:' + KEY + '];', method('- (void)dealloc'))
        self.assertNotIn('removeAllAnimations', MEDIA)
        for argument in re.findall(r'removeAnimationForKey:([^\]]+)', MEDIA):
            self.assertEqual(argument.strip(), KEY)

    def test_async_ready_updates_respect_cancellation_and_generation(self):
        guard = 'if (!view || ticket.cancelled || generation != view.generation) return;'
        self.assertIn(guard, LOAD)
        self.assertLess(LOAD.index(guard), LOAD.index('view.imageView.image = image'))
        self.assertLess(LOAD.index('view.imageView.image = image'), LOAD.index('[view updatePlayback]'))
        self.assertLess(LOAD.index('view.gif = image ? gif : nil'), LOAD.index('[view updatePlayback]'))
        self.assertLess(LOAD.index('view.imageView.hidden = YES'), LOAD.index('[view updatePlayback]'))
        self.assertIn(guard, method('- (void)tick:(CADisplayLink *)link'))

    def test_container_clip_hit_testing_and_model_transform_are_untouched(self):
        self.assertIn('self.clipsToBounds = YES;', method('- (void)configureMediaView'))
        self.assertNotRegex(MEDIA, r'\b(?:transform|sublayerTransform|affineTransform|anchorPoint)\s*=|setTransform:')
        self.assertNotRegex(MEDIA, r'\b(?:hitTest|pointInside|userInteractionEnabled)\b')
        self.assertNotRegex(MEDIA, r'(?:clipsToBounds|masksToBounds)\s*=\s*NO')
        self.assertNotRegex(ROTATION, r'fillMode|removedOnCompletion|\.speed\s*=|gifClock|displayLink')

    def test_video_stays_muted_and_audio_session_is_not_modified(self):
        self.assertNotIn('AVAudioSession', SOURCE)
        self.assertIn('self.player.muted = YES; self.player.volume = 0;', method('- (void)updatePlayback'))
        self.assertIn('player.muted = YES; player.volume = 0;', LOAD)
        self.assertIn('[self.player playImmediatelyAtRate:(float)self.speed]', method('- (void)updatePlayback'))
        self.assertNotRegex(SOURCE, r'dlopen\(|dlsym\(|#import.*(?:substrate|libhooker)')


if __name__ == '__main__':
    print('STATIC SOURCE CONTRACTS ONLY - not Objective-C execution or device tests.', flush=True)
    unittest.main(verbosity=2)
