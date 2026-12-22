#!/usr/bin/env python3
"""beta15 local contracts + executable, extracted PRODUCTION C helpers (-O0/-O2).

Run with python3 and python3 -O. unittest assertions remain enabled under -O.
No network, device, preferences, runtime injection or build-file edits. Does NOT
execute Objective-C, ImageIO, UIKit, PHPicker, CFPreferences or Darwin's
O_NOFOLLOW_ANY. Host tests execute the actual bounded descriptor readers,
identity/animation/phase/byte-room and numeric/header helpers, not a Python model
of the decoder or Photos conversion. Source contracts check their ObjC wiring.
Optional --compile cross-compiles the two .m files, arm64/arm64e, with the specified local SDK;
this is object compilation, NOT linking, package testing or real-device testing.
"""
import argparse
import ctypes
import math
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
MEDIA_H = (ROOT / 'Shared/ICDecorationMedia.h').read_text()
MEDIA = (ROOT / 'Shared/ICDecorationMedia.m').read_text()
PREFS_H = (ROOT / 'prefs/ICDecorationMaterialController.h').read_text()
PREFS = (ROOT / 'prefs/ICDecorationMaterialController.m').read_text()


def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class StaticContracts(unittest.TestCase):
    def test_complete_immutable_surface_and_background_contract(self):
        for name in ('ICDecorationFrames', 'ICDecorationImageView', 'ICDecorationAsset'):
            self.assertIn('@interface ' + name, MEDIA_H)
        for signature in ('ICDecorationReadMaterial(NSString *uuid)', 'ICDecorationDecode(NSData *data)'):
            self.assertIn(signature, MEDIA_H)
        for name in ('images', 'keyTimes', 'duration'):
            self.assertRegex(MEDIA_H, r'@property\([^)]*readonly\)[^;]*\b' + name + ';')
        for name in ('frames', 'direction', 'rotationsPerSecond', 'heartbeat', 'heartbeatSpeed', 'active'):
            self.assertRegex(MEDIA_H, r'@property\([^)]*\)[^;]*\b' + name + ';')
        self.assertIn('BACKGROUND-ONLY', MEDIA_H)
        self.assertIn('main thread', MEDIA_H)
        self.assertIn('N+1', MEDIA_H)
        self.assertIn('_images = [images copy]; _keyTimes = [keyTimes copy]', MEDIA)
        self.assertIn('+ (BOOL)accessInstanceVariablesDirectly { return NO; }', MEDIA)
        self.assertNotIn('readwrite', MEDIA)
        for marker in ('NSData *ICDecorationReadMaterial(', 'ICDecorationFrames *ICDecorationDecode('):
            method = section(MEDIA, marker, '\n}')
            self.assertIn('NSThread.isMainThread', method)

    def test_asset_reuse_is_exact_immutable_identity_and_background_only(self):
        for name in ('identifier', 'material'):
            self.assertRegex(MEDIA_H, r'@property\([^)]*readonly\)[^;]*\b' + name + ';')
        for token in ('ICDecorationPrepareAsset(', 'ICDecorationAdvancePhase('):
            self.assertIn(token, MEDIA_H)
        prepare = section(MEDIA, 'ICDecorationAsset *ICDecorationPrepareAsset(', '\n@interface ICDecorationFrames')
        for token in ('NSThread.isMainThread', 'isKindOfClass:NSString.class',
                      'isKindOfClass:NSData.class', 'material.length > IC_DM_BYTES',
                      'initWithUUIDString:identifier', 'NSData *snapshot = [material copy]',
                      'ICDMAssetReuse([canonical isEqualToString:previous.identifier]',
                      '[snapshot isEqualToData:previous.material]', 'return previous',
                      'initWithIdentifier:canonical material:snapshot'):
            self.assertIn(token, prepare)
        asset = section(MEDIA, '@implementation ICDecorationAsset', '\nICDecorationAsset *ICDecorationPrepareAsset(')
        self.assertIn('_identifier = [identifier copy]; _material = [material copy]', asset)
        self.assertIn('ICDecorationDecode(_material)', asset)
        phase = section(MEDIA, 'double ICDecorationAdvancePhase(', '\n@interface ICDecorationAsset')
        self.assertIn('return ICDMPhase(phase, rate, elapsed)', phase)

    def test_synchronized_epoch_is_process_independent_and_nonzero(self):
        epoch = section(MEDIA, 'CFTimeInterval ICDecorationSynchronizedPlaybackEpoch(void) {', '\n}')
        self.assertIn('return 1.0;', epoch)
        self.assertNotIn('dispatch_once', epoch)
        self.assertNotIn('static CFTimeInterval epoch', epoch)

    def test_album_preview_does_not_use_recording_opacity_floor(self):
        album = section((ROOT / 'src/ICAlbumDecorations.m').read_text(),
                        '- (void)applyHeartbeat:(BOOL)enabled speed:(double)speed {',
                        '- (void)restoreOpacity')
        self.assertIn('base * .18', album)
        self.assertIn('base * .35', album)
        self.assertNotIn('fmax(.25, base *', album)
        self.assertIn('heartbeatUsesVisibilityFloor', MEDIA_H)
        self.assertIn('self.preview.heartbeatUsesVisibilityFloor = !album && !rightProfile;', PREFS)
        self.assertIn('self.preview.heartbeatUsesRecordEyeXTiming = rightProfile;', PREFS)
        self.assertIn('self.heartbeatUsesRecordEyeXTiming ?', MEDIA)
        self.assertIn('double low = self.heartbeatUsesRecordEyeXTiming ?', MEDIA)
        self.assertIn('double lower = self.heartbeatUsesRecordEyeXTiming ?', MEDIA)
        self.assertIn('[config[state.expanded ? @"albumExpandedHeartbeatEnabled" : @"albumHeartbeatEnabled"] boolValue]',
                      (ROOT / 'src/ICAlbumDecorations.m').read_text())

    def test_source_lookup_manifest_and_fullpath_fail_closed(self):
        read = section(MEDIA, 'NSData *ICDecorationReadMaterial(', '\nstatic BOOL ICDMPropertyDimensions')
        for token in ('ICDecorationsCanAccessSource()', 'ICReadLibrary()', 'ICAssetPath(found)',
                      'media.png', 'media.gif', 'ICRootDirectoryPath()',
                      '/var/mobile/Library/IslandCanvas/Library', '[path isEqualToString:expected]',
                      'O_NOFOLLOW_ANY', 'O_NONBLOCK', 'ICDMReadFD(fd, &length)', 'close(fd)'):
            self.assertIn(token, read)
        self.assertIn('[@"/private" stringByAppendingString:path]', read)
        self.assertNotRegex(re.sub(r'//[^\n]*', '', read), r'\bO_NOFOLLOW\b')
        for bad in ('realpath(', 'dataWithContentsOfFile:', 'NSHomeDirectory()', 'ICSelectedAsset(', 'ICSelectedExpandedAsset('):
            # realpath is mentioned in a comment, but never invoked.
            self.assertNotIn(bad, re.sub(r'//[^\n]*', '', read))

    def test_all_frame_preflight_before_decode_and_eager_rgba(self):
        decode = section(MEDIA, 'static ICDecorationFrames *ICDMDecodeSource(', '\nICDecorationFrames *ICDecorationDecode(')
        for token in ('com.compuserve.gif', 'public.png', 'ICDMCount(count)',
                      'CGImageSourceGetStatus(source)', 'CGImageSourceGetStatusAtIndex(source, index)',
                      '(!gif && count != 1)', 'kCGImageStatusComplete',
                      'ICDMPropertyDimensions(properties, &pixels)',
                      'ICDMAccumulate(pixels, canvas, &totalPixels)', 'ICDMDelay(',
                      'kCGImagePropertyGIFUnclampedDelayTime', 'kCGImagePropertyGIFDelayTime',
                      'kCGImagePropertyAPNGCanvasPixelWidth', 'kCGImagePropertyAPNGCanvasPixelHeight',
                      'duration += seconds', 'if (!isfinite(duration)) return nil',
                      '[delays addObject:@(seconds)]', 'double boundary = elapsed / duration',
                      'boundary <= times.lastObject.doubleValue', '[times addObject:@(boundary)]',
                      'elapsed += delays[index].doubleValue', 'times.lastObject.doubleValue >= 1',
                      '[times addObject:@1]'):
            self.assertIn(token, decode)
        self.assertLess(decode.index('ICDMAccumulate('), decode.index('ICDMThumbnail(source, index, &rgba)'))
        self.assertIn('ICDMEncodedCanvas(snapshot.bytes, snapshot.length, &canvas)', MEDIA)
        self.assertIn('data.length > IC_DM_BYTES', MEDIA)
        thumb = section(MEDIA, 'static UIImage *ICDMThumbnail(', '\nstatic ICDecorationFrames *ICDMDecodeSource(')
        for token in ('ICDMRGBA(width, height, rgba)', 'kCGImageSourceThumbnailMaxPixelSize',
                      'CGBitmapContextCreate(NULL, width, height, 8, width * 4',
                      'CGContextDrawImage', 'CGBitmapContextCreateImage', 'CGImageRelease(thumb)'):
            self.assertIn(token, thumb)
        self.assertIn('CFRelease(source)', MEDIA)

    def test_animation_independence_and_last_frame_interval(self):
        for key in ('contents', 'rotation', 'opacity'):
            self.assertIn('com.jsxl.islandcanvas.decoration.' + key, MEDIA)
        self.assertNotIn('removeAllAnimations', MEDIA)
        self.assertEqual(set(re.findall(r'removeAnimationForKey:(\w+)', MEDIA)),
                         {'ICDMContentsKey', 'ICDMRotationKey', 'ICDMOpacityKey'})
        for token in ('kCAGravityResizeAspect', '(__bridge id)image.CGImage', 'kCAAnimationDiscrete',
                      '[values addObject:values.lastObject]', 'animation.keyTimes = self.frames.keyTimes',
                      'animation.duration = self.frames.duration', 'animation.duration = 1.0 / fabs(rate)',
                      'double low = self.heartbeatUsesRecordEyeXTiming ?',
                      'double lower = self.heartbeatUsesRecordEyeXTiming ?',
                      '@[@0, @0.181818, @0.363636, @0.68, @1]', '@[@0, @0.18, @0.36, @0.68, @1]',
                      '1.0 / self.heartbeatSpeed', 'didMoveToWindow', 'self.active && self.window',
                      'NSCAssert(NSThread.isMainThread'):
            self.assertIn(token, MEDIA)
        for setter, updater in (('setDirection:', 'updateRotation'), ('setRotationsPerSecond:', 'updateRotation'),
                                ('setHeartbeat:', 'updateOpacity'), ('setHeartbeatSpeed:', 'updateOpacity'),
                                ('setHeartbeatUsesRecordEyeXTiming:', 'updateOpacity')):
            method = section(MEDIA, setter, '\n}')
            self.assertIn('ICDMMain()', method)
            self.assertIn('[self ' + updater + ']', method)
            self.assertNotIn('updateContents', method)
        contents = section(MEDIA, '- (void)updateContents {', '\n- (void)updateRotation')
        self.assertIn('self.animatedFrames == self.frames', contents)
        self.assertIn('animationForKey:ICDMContentsKey] == running', contents)
        for kind, key in (('rotation', 'ICDMRotationKey'), ('opacity', 'ICDMOpacityKey')):
            method = section(MEDIA, '- (void)update' + kind.capitalize() + ' {', '\n}')
            change = f'if (!ICDMAnimationChange(self.{kind}Rate, rate, existing != nil)' + (') return' if kind == 'rotation' else ' &&\n        self.appliedOpacityScale == self.alpha &&\n        self.appliedHeartbeatTiming == self.heartbeatUsesRecordEyeXTiming) return')
            advance = f'ICDMPhase(self.{kind}Phase, self.{kind}Rate, now - self.{kind}Time)'
            self.assertIn(change, method)
            self.assertIn(advance, method)
            self.assertLess(method.index(change), method.index('removeAnimationForKey:'))
            self.assertLess(method.index(advance), method.index(f'self.{kind}Rate = rate'))
            self.assertIn('if (!rate) return', method)
            self.assertIn('animation.beginTime = now', method)
            self.assertIn('forKey:' + key, method)
        rotation = section(MEDIA, '- (void)updateRotation {', '\n- (void)updateOpacity')
        self.assertIn('self.direction * self.rotationsPerSecond', rotation)
        self.assertIn('self.rotationPhase * 2 * M_PI', rotation)
        self.assertIn('self.rotationPhase + (rate > 0 ? 1 : -1)', rotation)
        opacity = section(MEDIA, '- (void)updateOpacity {', '\n- (void)updateAnimations')
        self.assertIn('animation.timeOffset = self.opacityPhase * animation.duration', opacity)

    def test_selection_is_whitelisted_partial_and_async(self):
        self.assertIn('initWithSelectionKey:(NSString *)selectionKey', PREFS_H)
        self.assertIn('rightKey || [@[@"recordingSelectedID", @"albumSelectedID"] containsObject:selectionKey', PREFS)
        for bad in ('ICWriteSettings', '@"selectedID"',
                    '@"enabled":', '@"recordingEnabled":', '@"albumEnabled":',
                    '@"albumExpandedEnabled":', '@"independentSwitches":'):
            self.assertNotIn(bad, PREFS)
        settings = section(PREFS, '- (void)refreshSelection {', '\n- (void)loadPreview:')
        self.assertEqual(PREFS.count('ICReadSettings()'), 3)
        self.assertEqual(settings.count('ICReadSettings()'), 3)
        self.assertIn('[key isEqualToString:@"recordingSelectedID"] && [snapshot[@"recordingSyncCompactPlayback"] boolValue]', settings)
        self.assertIn('#import "../Shared/ICRecordingPlayback.h"', PREFS)
        self.assertIn('BOOL followsCompactMedia = [snapshot[@"albumSyncPlayback"] boolValue];', settings)
        self.assertIn('double compactSpeed = followsCompactMedia ? [ICReadSettings()[@"speed"] doubleValue] : NAN;', settings)
        self.assertIn('ICRResolvePlaybackSpeed(YES, followsCompactMedia,', settings)
        self.assertIn('[snapshot[@"albumPlaybackSpeed"] doubleValue], compactSpeed)', settings)
        worker, main = settings.split('dispatch_async(dispatch_get_main_queue(), ^{', 1)
        self.assertLess(worker.index('dispatch_async(ICDMMaterialQueue(), ^{'), worker.index('ICReadSettings()'))
        self.assertNotIn('ICReadSettings', main)
        for token in ('NSNumber *syncedSpeed = nil;', 'snapshot[@"albumExpandedSyncPlayback"]',
                      'snapshot[@"albumSyncPlayback"]', 'settings[@"expandedEnabled"]',
                      '[ICSelectedExpandedAsset()[@"id"] isEqualToString:settings[@"expandedSelectedID"]]',
                      'syncedSpeed = settings[@"expandedSpeed"]',
                      'syncedSpeed = ICReadSettings()[@"speed"] ?: @1.0;',
                      'generation != owner.settingsGeneration', 'owner.syncedPreviewSpeed = syncedSpeed;'):
            self.assertIn(token, settings)
        self.assertNotIn('ICWriteDecorations', settings)
        self.assertIn('ICWriteDecorations(@{key:uuid}, &error)', PREFS)
        self.assertIn('[self writeSelection:@""]', PREFS)
        self.assertIn('dispatch_async(ICDMMaterialQueue()', PREFS)
        self.assertIn('dispatch_async(dispatch_get_main_queue()', PREFS)
        preview = section(PREFS, '- (void)loadPreview:', '\n- (void)requestThumbnail:')
        self.assertIn('[self.previewQueue addOperationWithBlock:', preview)
        self.assertIn('ICDecorationReadMaterial(uuid)', preview)
        self.assertIn('ICDecorationDecode(data)', preview)
        self.assertLess(preview.index('ICDecorationReadMaterial(uuid)'), preview.index('ICDecorationDecode(data)'))
        self.assertIn('generation != owner.previewGeneration', preview)
        self.assertGreaterEqual(preview.count('ticket.cancelled'), 4)
        self.assertIn('generation != owner.generation', PREFS)
        self.assertIn('ticket.cancelled', PREFS)
        for token in ('ICSettingsNotification.UTF8String', 'ICDecorationsChangedNotification.UTF8String', 'notify_cancel'):
            self.assertIn(token, PREFS)

    def test_import_is_immutable_bytes_and_prevalidated(self):
        for token in ('initForOpeningContentTypes:@[UTTypeData] asCopy:YES',
                      'PHPickerConfigurationAssetRepresentationModeCurrent',
                      'startAccessingSecurityScopedResource', 'stopAccessingSecurityScopedResource'):
            self.assertIn(token, PREFS)
        for forbidden in ('UIImagePNGRepresentation', 'loadObjectOfClass',
                          'loadFileRepresentation', 'loadInPlaceFileRepresentation',
                          'dispatch_sync(', 'ICDMImportURL(', 'AVURLAsset', 'PHPhotoLibrary', 'requestAuthorization'):
            self.assertNotIn(forbidden, PREFS)
        importer = section(PREFS, 'static NSDictionary *ICDMImportData(', '\nstatic BOOL ICDMMaterialCandidate(')
        for token in ('NSThread.isMainThread', '!ICDecorationsCanAccessSource()',
                      '!input.length || input.length > 30u * 1024u * 1024u',
                      'ICNormalizeImport([input copy], YES, requireGIF, error)',
                      'if (!data) return nil', 'decodable = ICDecorationDecode(data) != nil',
                      'if (!decodable)', 'return nil', 'O_NOFOLLOW_ANY', 'O_EXCL',
                      'mkdirat(parent, component.fileSystemRepresentation, 0700)',
                      'O_NOFOLLOW, 0600', '!S_ISDIR(parentStat.st_mode)', 'parentStat.st_uid != geteuid()',
                      'ICDMWriteBytes(output, data)', 'ICDMExternalStat(&outputStat)',
                      '(uint64_t)outputStat.st_size == data.length', 'close(output) != 0',
                      'unlinkat(directory, "material", 0)', 'AT_REMOVEDIR',
                      'ICImportAsset([NSURL fileURLWithPath:path], name, error)'):
            self.assertIn(token, importer)
        self.assertLess(importer.index('ICDecorationDecode(data)'), importer.index('if (!decodable)'))
        self.assertLess(importer.index('if (!decodable)'), importer.index('mkdirat('))
        self.assertLess(importer.index('ICDecorationDecode(data)'), importer.index('ICImportAsset('))
        self.assertLess(importer.index('ICDMExternalStat(&outputStat)'), importer.index('ICImportAsset('))
        self.assertLess(importer.index('ICImportAsset('), importer.index('unlinkat(directory, "material", 0)'))
        writer = section(PREFS, 'static BOOL ICDMWriteBytes(', '\n// NSData from NSItemProvider')
        for token in ('while (remaining)', 'errno == EINTR', 'if (written <= 0) return NO',
                      'remaining -= (size_t)written', 'return fsync(fd) == 0'):
            self.assertIn(token, writer)

    def test_material_list_is_metadata_only_and_preview_is_latest_only(self):
        refresh = section(PREFS, '- (void)refreshMaterials {', '\n- (void)refreshSelection')
        for token in ('dispatch_async(ICDMMaterialQueue()', 'ICReadLibrary()',
                      'ICDecorationsCanAccessSource()', 'ICDMMaterialCandidate(asset)',
                      '++visited > 1000', 'self.refreshing', 'self.refreshAgain',
                      'ticket.cancelled', 'generation != owner.generation', '!owner.visible'):
            self.assertIn(token, refresh)
        for forbidden in ('ICDecorationReadMaterial(', 'ICDecorationDecode(', 'ICAssetThumbnail('):
            self.assertNotIn(forbidden, refresh)
        candidate = section(PREFS, 'static BOOL ICDMMaterialCandidate(', '\nstatic UIImage *ICDMListThumbnail(')
        for token in ('media.png', 'media.gif', 'asset[@"kind"]', '@"image"', '@"gif"'):
            self.assertIn(token, candidate)
        settings = section(PREFS, '- (void)refreshSelection {', '\n- (void)loadPreview:')
        for token in ('ICReadDecorations()', 'generation != owner.settingsGeneration',
                      'owner.previewID &&', 'caseInsensitiveCompare:uuid', '[owner loadPreview:uuid asset:nil]'):
            self.assertIn(token, settings)
        for forbidden in ('ICReadLibrary()', 'ICDecorationDecode(', 'ICDecorationReadMaterial('):
            self.assertNotIn(forbidden, settings)
        self.assertIn('self.previewQueue.maxConcurrentOperationCount = 1', PREFS)
        self.assertNotIn('NSCache<NSString *, ICDecorationFrames', PREFS)
        cancel = section(PREFS, '- (void)cancelDisplayWork {', '\n- (void)didReceiveMemoryWarning')
        for token in ('self.settingsTicket.cancelled = YES', 'self.previewTicket.cancelled = YES',
                      '++self.previewGeneration', 'self.preview.frames = nil', 'cancelAllOperations'):
            self.assertIn(token, cancel)
        for start, end in (('- (void)viewDidDisappear:', '\n- (void)cancelDisplayWork'),
                           ('- (void)didReceiveMemoryWarning', '\n- (void)becameActive')):
            self.assertIn('[self cancelDisplayWork]', section(PREFS, start, end))

    def test_thumbnail_work_is_lazy_bounded_and_not_full_gif_decode(self):
        thumbnail = section(PREFS, '- (void)requestThumbnail:', '\n- (void)requestVisibleThumbnails')
        for token in ('self.thumbnailTickets.count >= 16', '[self.thumbnailQueue addOperationWithBlock:',
                      'ICDMListThumbnail(ICAssetThumbnail(asset))', 'ticket.cancelled',
                      'generation != owner.generation', 'owner.thumbnailTickets[uuid] != ticket',
                      'indexPathsForVisibleRows', 'cost:40u * 40u * 4u', 'thumbnailFailures.count < 1000'):
            self.assertIn(token, thumbnail)
        for forbidden in ('ICDecorationReadMaterial(', 'ICDecorationDecode('):
            self.assertNotIn(forbidden, thumbnail)
        for token in ('const size_t side = 40', 'self.thumbnails.countLimit = 80',
                      'self.thumbnails.totalCostLimit = 512u * 1024u',
                      'self.thumbnailQueue.maxConcurrentOperationCount = 2',
                      '[self.thumbnails removeAllObjects]'):
            self.assertIn(token, PREFS)

    def test_external_files_keep_scoped_coordinated_fullpath_reader(self):
        files = section(PREFS, '- (void)documentPicker:(UIDocumentPickerViewController *)controller',
                        '\n- (void)picker:(PHPickerViewController *)picker')
        for token in ('startAccessingSecurityScopedResource', 'dispatch_async(ICDMMaterialQueue()',
                      'NSFileCoordinator', 'NSFileCoordinatorReadingWithoutChanges',
                      'ICDMReadExternal(readURL, &readError)', '@finally',
                      'if (scoped) [url stopAccessingSecurityScopedResource]',
                      'ICDMImportData(snapshot, name, NO, &error)'):
            self.assertIn(token, files)
        self.assertLess(files.index('startAccessingSecurityScopedResource'),
                        files.index('dispatch_async(ICDMMaterialQueue()'))
        self.assertLess(files.index('ICDMReadExternal(readURL, &readError)'), files.index('@finally'))
        reader = section(PREFS, 'static NSData *ICDMReadExternal(', '\nstatic BOOL ICDMWriteBytes(')
        for token in ('NSThread.isMainThread', '!url.isFileURL', 'ICDMPhysicalPath(url.path)',
                      'O_NOFOLLOW_ANY', 'O_NONBLOCK', 'O_CLOEXEC', 'ICDMExternalStat(&st)',
                      'ICDMReadExternalFD(fd, &length)', 'close(fd)'):
            self.assertIn(token, reader)
        self.assertNotRegex(re.sub(r'//[^\n]*', '', reader), r'\bO_NOFOLLOW\b')
        for forbidden in ('realpath(', 'dataWithContentsOfFile:', 'dataWithContentsOfURL:'):
            self.assertNotIn(forbidden, reader)
        physical = section(PREFS, 'static NSString *ICDMPhysicalPath(', '// BEGIN PORTABLE DECORATION EXTERNAL READER')
        for token in ('hasPrefix:@"/var/"', 'hasPrefix:@"/tmp/"', '[@"/private" stringByAppendingString:path]'):
            self.assertIn(token, physical)
        self.assertNotIn('realpath(', physical)

    def test_photos_use_bounded_byte_capability_preserve_gif_png_and_cancel(self):
        photo = section(PREFS, '- (void)picker:(PHPickerViewController *)picker', '\n@end')
        for token in ('hasItemConformingToTypeIdentifier:UTTypeGIF.identifier',
                      'hasItemConformingToTypeIdentifier:UTTypePNG.identifier',
                      'provider.registeredTypeIdentifiers',
                      'conformsToType:UTTypeImage',
                      'BOOL requireGIF = [type isEqualToString:UTTypeGIF.identifier]',
                      'owner.importTicket.cancelled = YES', 'owner.importProvider = provider',
                      'owner.providerProgress = [provider loadDataRepresentationForTypeIdentifier:type',
                      'completionHandler:^(NSData *data, NSError *providerError)',
                      '!ticket.cancelled && data.length > 0', 'data.length <= 30u * 1024u * 1024u',
                      'dispatch_async(ICDMMaterialQueue()', 'NSData *snapshot = [representation copy]',
                      'ICDMImportData(snapshot, name, requireGIF, &error)',
                      'target.importTicket != ticket', 'target.providerProgress = nil', 'target.importProvider = nil'):
            self.assertIn(token, photo)
        self.assertLess(photo.index('UTTypeGIF.identifier'), photo.index('UTTypePNG.identifier'))
        self.assertLess(photo.index('UTTypePNG.identifier'), photo.index('conformsToType:UTTypeImage'))
        self.assertLess(photo.index('if (!type)'), photo.index('loadDataRepresentationForTypeIdentifier:type'))
        self.assertLess(photo.index('data.length <= 30u * 1024u * 1024u'),
                        photo.index('dispatch_async(ICDMMaterialQueue()'))
        self.assertLess(photo.index('dispatch_async(ICDMMaterialQueue()'), photo.index('[representation copy]'))
        self.assertLess(photo.index('[representation copy]'), photo.index('ICDMImportData('))
        for forbidden in ('ICDMReadExternal(', 'NSURL *', 'loadFileRepresentation', 'loadObjectOfClass',
                          'loadInPlaceFileRepresentation', 'UIImagePNGRepresentation', 'dispatch_sync(',
                          '@"public.image"', 'PHPhotoLibrary', 'requestAuthorization'):
            self.assertNotIn(forbidden, photo)
        self.assertIn('[_providerProgress cancel]', PREFS)
        self.assertIn('_importTicket.cancelled = YES', PREFS)

    def test_bounded_content_based_conversion(self):
        conversion = (ROOT/'prefs/ICImageImport.h').read_text()
        for token in ('CGImageSourceGetStatus(src) != kCGImageStatusComplete',
                      'CGImageSourceGetStatusAtIndex(src,i) != kCGImageStatusComplete',
                      'w >= 1 && h >= 1', 'canvas * count <= 256000000', 'kCGImageSourceCreateThumbnailWithTransform',
                      'CGDataConsumerCallbacks callbacks = {ICInPut,NULL}', 'CGImageDestinationCreateWithDataConsumer',
                      'CGImageDestinationFinalize(dest) && !sink.failed', 'CFRelease(dest)', 'CGDataConsumerRelease(consumer)',
                      'CGImageRelease(frame)', 'CFRelease(source)', 'sink->failed = YES; return 0'):
            self.assertIn(token,conversion)
        self.assertLess(conversion.index('count > ICInLimit -'),conversion.index('CFDataAppendBytes('))
        self.assertLess(conversion.index('canvas * count <='),conversion.index('CGImageSourceCreateThumbnailAtIndex('))
        importer = section(PREFS, 'static NSDictionary *ICDMImportData(', '\nstatic BOOL ICDMMaterialCandidate(')
        self.assertLess(importer.index('input.length > 30u * 1024u * 1024u'), importer.index('ICNormalizeImport('))
        self.assertLess(importer.index('ICNormalizeImport('), importer.index('ICDecorationDecode(data)'))
        self.assertNotIn('UIImagePNGRepresentation', conversion)

    def test_preview_values_come_from_independent_snapshot(self):
        method = section(PREFS, '- (void)applyPreviewSettings', '\n- (void)refreshMaterials')
        for token in ('compactAlbum = [self.selectionKey isEqualToString:@"albumSelectedID"]',
                      'expandedAlbum = [self.selectionKey isEqualToString:@"albumExpandedSelectedID"]',
                      'NSString *albumPrefix = expandedAlbum ? @"albumExpanded" : @"album";',
                      'stringByAppendingString:@"Speed"',
                      'NSString *playbackKey = rightProfile ? @"recordingRightPlaybackSpeed" : (expandedAlbum ? @"albumExpandedPlaybackSpeed" :',
                      '(compactAlbum ? @"albumPlaybackSpeed" : @"recordingPlaybackSpeed"))',
                      'self.preview.playbackSpeed = [(self.syncedPreviewSpeed ?: self.snapshot[playbackKey]) doubleValue];',
                      'stringByAppendingString:@"RotationDirection"', 'rotationSpeed',
                      'heartbeatSpeed', 'heartbeatEnabled', 'albumHeartbeatSpeed', 'albumHeartbeatEnabled',
                      'expandedAlbum ? @"albumExpandedHeartbeatEnabled"',
                      'expandedAlbum ? @"albumExpandedHeartbeatSpeed"'):
            self.assertIn(token, method)
        self.assertIn('ICRRightDirection', (ROOT / 'src/ICRecordingDecorations.m').read_text())
        self.assertIn('direction = !clockwise && !counterclockwise ? 0 : (counterclockwise ? -1 : 1);', method)
        self.assertNotIn('ICReadSettings', method)
        self.assertNotIn('ICWriteSettings', method)
        self.assertNotIn('ICWriteDecorations', method)
        self.assertIn('ICDecorationImageView', PREFS)
        self.assertIn('self.preview.active = NO', PREFS)
        self.assertIn('const size_t side = 40', PREFS)
        for source in (MEDIA, PREFS):
            for forbidden in ('NSURLSession', 'NSURLConnection', 'http://', 'https://', 'getenv(', 'system(', 'popen('):
                self.assertNotIn(forbidden, source)


class ProductionCHelpers(unittest.TestCase):
    """Exact production C at -O0 and -O2, including real bounded FD reads."""
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('cc') or shutil.which('clang')
        if not compiler:
            raise RuntimeError('Local C compiler missing: production helper tests cannot run')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-decoration-media-')
        cls.addClassCleanup(cls.temp.cleanup)
        directory = pathlib.Path(cls.temp.name)
        numeric = section(MEDIA, '// BEGIN PORTABLE DECORATION MEDIA HELPERS\n',
                          '// END PORTABLE DECORATION MEDIA HELPERS')
        external = section(PREFS, '// BEGIN PORTABLE DECORATION EXTERNAL READER\n',
                           '// END PORTABLE DECORATION EXTERNAL READER')
        prefix = r'''
#define _GNU_SOURCE
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
/* Match glibc's optimized warn_unused_result declarations on musl too. */
#if defined(__GNUC__)
extern ssize_t pwrite(int, const void *, size_t, off_t) __attribute__((warn_unused_result));
extern int ftruncate(int, off_t) __attribute__((warn_unused_result));
#endif
static int testMode, injected, injectionFailed, writer = -1;
static ssize_t hookedRead(int fd, void *bytes, size_t count) {
    if (testMode == 1 && !injected++) { errno = EINTR; return -1; }
    if (testMode == 2) { errno = EIO; return -1; }
    if (testMode == 3) return 0;
    if (testMode == 1 && count > 3) count = 3;
    ssize_t result = read(fd, bytes, count);
    if (result > 0 && writer >= 0 && !injected++) {
        if (testMode == 4) {
            struct stat st;
            if (fstat(writer, &st) == 0) {
                struct timespec times[2] = {st.st_atim, st.st_mtim};
                times[1].tv_sec += 7;
                if (pwrite(writer, "Z", 1, 0) != 1 || futimens(writer, times) != 0)
                    injectionFailed = 1;
            } else injectionFailed = 1;
        } else if (testMode == 5) {
            if (ftruncate(writer, 1) != 0) injectionFailed = 1;
        } else if (testMode == 6) {
            off_t end = lseek(writer, 0, SEEK_END);
            if (end < 0 || ftruncate(writer, end + 1) != 0) injectionFailed = 1;
        }
    }
    return result;
}
#define read hookedRead
'''
        wrappers = r'''
#undef read
int countValue(size_t count) { return ICDMCount(count); }
int dimensionsValue(double w, double h, uint64_t *p) { return ICDMDimensions(w, h, p); }
int encodedValue(const unsigned char *b, size_t n, uint64_t *p) { return ICDMEncodedCanvas(b, n, p); }
int budgetValue(uint64_t p, uint64_t c, uint64_t *t) { return ICDMAccumulate(p, c, t); }
int rgbaValue(size_t w, size_t h, uint64_t *t) { return ICDMRGBA(w, h, t); }
double delayValue(double value) { return ICDMDelay(value); }
double speedValue(double value) { return ICDMSpeed(value); }
int reuseValue(int sameIdentifier, int sameBytes) { return ICDMAssetReuse(sameIdentifier, sameBytes); }
int animationChangeValue(double applied, double requested, int present) {
    return ICDMAnimationChange(applied, requested, present);
}
double phaseValue(double phase, double rate, double elapsed) { return ICDMPhase(phase, rate, elapsed); }
size_t byteRoomValue(size_t length, size_t incoming) { return ICDMByteRoom(length, incoming); }
int statValue(int regular, unsigned links, unsigned uid, unsigned expected, int64_t size) {
    struct stat st = {0};
    st.st_mode = regular ? S_IFREG | 0600 : S_IFDIR | 0700;
    st.st_nlink = links; st.st_uid = uid; st.st_size = size;
    return ICDMStat(&st, expected);
}
int sameValue(int change) {
    struct stat a = {0}, b = {0};
    a.st_dev = 7; a.st_ino = 8; a.st_size = 100;
    a.st_mtim.tv_sec = 9; a.st_mtim.tv_nsec = 10; b = a;
    if (change == 1) ++b.st_dev;
    if (change == 2) ++b.st_ino;
    if (change == 3) ++b.st_size;
    if (change == 4) ++b.st_mtim.tv_sec;
    if (change == 5) ++b.st_mtim.tv_nsec;
    return ICDMSame(&a, &b) && ICDMExternalSame(&a, &b);
}
int64_t readValue(const char *path, int useExternal, int mode) {
    testMode = mode; injected = 0; injectionFailed = 0; writer = -1;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    if (fd < 0) return -1;
    if (mode >= 4) {
        writer = open(path, O_RDWR | O_NOFOLLOW);
        if (writer < 0) { close(fd); return -2; }
    }
    size_t length = 0;
    void *bytes = useExternal ? ICDMReadExternalFD(fd, &length) : ICDMReadFD(fd, &length);
    int64_t result = bytes ? (int64_t)length : -1;
    free(bytes); close(fd);
    if (writer >= 0) close(writer);
    writer = -1; return injectionFailed ? -2 : result;
}
'''
        source = directory / 'production.c'
        source.write_text(prefix + numeric + external + wrappers)
        cls.libraries = []
        u64ptr = ctypes.POINTER(ctypes.c_uint64)
        signatures = {
            'countValue': ([ctypes.c_size_t], ctypes.c_int),
            'dimensionsValue': ([ctypes.c_double, ctypes.c_double, u64ptr], ctypes.c_int),
            'encodedValue': ([ctypes.c_char_p, ctypes.c_size_t, u64ptr], ctypes.c_int),
            'budgetValue': ([ctypes.c_uint64, ctypes.c_uint64, u64ptr], ctypes.c_int),
            'rgbaValue': ([ctypes.c_size_t, ctypes.c_size_t, u64ptr], ctypes.c_int),
            'delayValue': ([ctypes.c_double], ctypes.c_double),
            'speedValue': ([ctypes.c_double], ctypes.c_double),
            'reuseValue': ([ctypes.c_int, ctypes.c_int], ctypes.c_int),
            'animationChangeValue': ([ctypes.c_double, ctypes.c_double, ctypes.c_int], ctypes.c_int),
            'phaseValue': ([ctypes.c_double, ctypes.c_double, ctypes.c_double], ctypes.c_double),
            'byteRoomValue': ([ctypes.c_size_t, ctypes.c_size_t], ctypes.c_size_t),
            'statValue': ([ctypes.c_int, ctypes.c_uint, ctypes.c_uint, ctypes.c_uint, ctypes.c_int64], ctypes.c_int),
            'sameValue': ([ctypes.c_int], ctypes.c_int),
            'readValue': ([ctypes.c_char_p, ctypes.c_int, ctypes.c_int], ctypes.c_int64),
        }
        for optimization in ('-O0', '-O2'):
            target = directory / (optimization + '.so')
            try:
                subprocess.run([compiler, '-std=c11', '-shared', '-fPIC', optimization,
                                '-Wall', '-Wextra', '-Werror', str(source), '-lm', '-o', str(target)],
                               check=True, capture_output=True, text=True, timeout=60)
            except subprocess.CalledProcessError as error:
                raise RuntimeError(f'Production helper compile failed ({optimization}):\n'
                                   f'{error.stdout}\n{error.stderr}') from error
            lib = ctypes.CDLL(str(target))
            for name, (arguments, result) in signatures.items():
                getattr(lib, name).argtypes = arguments
                getattr(lib, name).restype = result
            cls.libraries.append(lib)

    def test_asset_reuse_requires_both_identifier_and_exact_bytes(self):
        for lib in self.libraries:
            for same_identifier in (0, 1, -7, 2**31 - 1):
                for same_bytes in (0, 1, -7, 2**31 - 1):
                    with self.subTest(library=lib._name, identifier=same_identifier, bytes=same_bytes):
                        self.assertEqual(lib.reuseValue(same_identifier, same_bytes),
                                         int(bool(same_identifier) and bool(same_bytes)))

    def test_animation_change_is_idempotent_but_restores_missing_animation(self):
        for lib in self.libraries:
            for applied in (-3, -.5, -0.0, 0.0, .5, 3):
                for requested in (-3, -.5, -0.0, 0.0, .5, 3):
                    for present in (0, 1, -7):
                        with self.subTest(library=lib._name, applied=applied, requested=requested, present=present):
                            expected = applied != requested or bool(present) != (requested != 0)
                            self.assertEqual(lib.animationChangeValue(applied, requested, present), int(expected))

    def test_phase_wrap_direction_pause_resume_and_nonfinite_fail_closed(self):
        cases = ((0, 0, 0, 0), (.25, 1, .5, .75), (.75, 1, .5, .25),
                 (.25, -1, .5, .75), (.25, 1, -.5, .75), (.75, -1, .5, .25),
                 (1.25, 0, 10, .25), (-.25, 0, 10, .75), (.5, 0, 1000, .5),
                 (.25, -1, .25, 0), (.875, 3, 2**20 + .125, .25))
        for lib in self.libraries:
            for phase, rate, elapsed, expected in cases:
                with self.subTest(library=lib._name, phase=phase, rate=rate, elapsed=elapsed):
                    result = lib.phaseValue(phase, rate, elapsed)
                    self.assertTrue(math.isfinite(result))
                    self.assertGreaterEqual(result, 0)
                    self.assertLess(result, 1)
                    self.assertAlmostEqual(result, expected)
            for index in range(3):
                for bad in (math.nan, math.inf, -math.inf):
                    values = [.25, 1, .5]; values[index] = bad
                    self.assertEqual(lib.phaseValue(*values), 0)
            for phase in (0, .125, .75):
                for rate in (-3, -.5, 0, .5, 3):
                    partial = lib.phaseValue(phase, rate, .125)
                    self.assertAlmostEqual(lib.phaseValue(partial, rate, .375),
                                           lib.phaseValue(phase, rate, .5))
            running = lib.phaseValue(.125, 2, .1875)
            paused = lib.phaseValue(running, 0, 1000)
            self.assertEqual(running, .5)
            self.assertEqual(paused, running)
            self.assertEqual(lib.phaseValue(paused, -1, .25), .25)

    def test_png_byte_room_exact_limit_and_size_t_overflow(self):
        limit = 30 * 1024 * 1024
        maximum = ctypes.c_size_t(-1).value
        edges = (0, 1, limit - 1, limit, limit + 1, maximum)
        for lib in self.libraries:
            for length in edges:
                for incoming in edges:
                    with self.subTest(library=lib._name, length=length, incoming=incoming):
                        self.assertEqual(lib.byteRoomValue(length, incoming), int(length + incoming <= limit))
            length = 0
            for incoming in (1, limit - 2, 1):
                self.assertEqual(lib.byteRoomValue(length, incoming), 1)
                length += incoming
            self.assertEqual(length, limit)
            self.assertEqual(lib.byteRoomValue(length, 0), 1)
            self.assertEqual(lib.byteRoomValue(length, 1), 0)
            self.assertEqual(lib.byteRoomValue(maximum, 1), 0)
            self.assertEqual(lib.byteRoomValue(1, maximum), 0)

    def test_dimensions_frame_count_and_canvas_headers(self):
        for lib in self.libraries:
            for count, expected in ((0, 0), (1, 1), (160, 1), (161, 0), (2**32, 0)):
                self.assertEqual(lib.countValue(count), expected)
            for width, height, valid in ((1, 1, 1), (4096, 4096, 1), (4097, 1, 0),
                                         (1, 4097, 0), (0, 10, 0), (-1, 10, 0),
                                         (1.5, 10, 0), (math.nan, 2, 0), (math.inf, 2, 0)):
                pixels = ctypes.c_uint64()
                self.assertEqual(lib.dimensionsValue(width, height, ctypes.byref(pixels)), valid)
                if valid:
                    self.assertEqual(pixels.value, int(width * height))
            for width, height in ((1, 1), (4096, 4096), (4097, 1), (0, 1)):
                png = b'\x89PNG\r\n\x1a\n' + struct.pack('>I', 13) + b'IHDR' + struct.pack('>II', width, height)
                gif = b'GIF89a' + struct.pack('<HH', width, height)
                for blob, kind in ((png, 1), (gif, 2)):
                    pixels = ctypes.c_uint64()
                    self.assertEqual(lib.encodedValue(blob, len(blob), ctypes.byref(pixels)),
                                     kind if 0 < width <= 4096 else 0)
            for blob in (b'', b'GIF89a', b'\xff\xd8JPEG', b'not an image', b'\x89PNG\r\n\x1a\n' + bytes(20)):
                self.assertEqual(lib.encodedValue(blob, len(blob), ctypes.byref(ctypes.c_uint64())), 0)

    def test_cumulative_source_pixels_and_rgba_overflow_boundaries(self):
        limit = 32 * 1024 * 1024
        for lib in self.libraries:
            total = ctypes.c_uint64()
            self.assertEqual(lib.budgetValue(1, 4096 * 4096, ctypes.byref(total)), 1)
            self.assertEqual(lib.budgetValue(1, 4096 * 4096, ctypes.byref(total)), 1)
            self.assertEqual(total.value, limit)
            self.assertEqual(lib.budgetValue(1, 1, ctypes.byref(total)), 0)
            for initial in (limit + 1, 2**64 - 1):
                total = ctypes.c_uint64(initial)
                self.assertEqual(lib.budgetValue(1, 1, ctypes.byref(total)), 0)
                self.assertEqual(total.value, initial)
            total = ctypes.c_uint64()
            self.assertEqual(lib.budgetValue(0, 0, ctypes.byref(total)), 0)
            self.assertEqual(lib.budgetValue(2**64 - 1, 0, ctypes.byref(total)), 0)
            self.assertEqual(lib.budgetValue(1, 0, ctypes.byref(total)), 1)
            total = ctypes.c_uint64()
            for _ in range(limit // 360000):
                self.assertEqual(lib.rgbaValue(300, 300, ctypes.byref(total)), 1)
            previous = total.value
            self.assertEqual(lib.rgbaValue(300, 300, ctypes.byref(total)), 0)
            self.assertEqual(total.value, previous)
            for width, height in ((0, 1), (1, 0), (301, 1), (1, 301), (2**63, 1)):
                self.assertEqual(lib.rgbaValue(width, height, ctypes.byref(total)), 0)
            total = ctypes.c_uint64(limit - 4)
            self.assertEqual(lib.rgbaValue(1, 1, ctypes.byref(total)), 1)
            self.assertEqual(lib.rgbaValue(1, 1, ctypes.byref(total)), 0)

    def test_delay_speed_and_last_frame_timing(self):
        for lib in self.libraries:
            for value, expected in ((math.nan, .1), (math.inf, .1), (-1, .1), (0, .1),
                                    (.001, .02), (.02, .02), (.5, .5)):
                self.assertAlmostEqual(lib.delayValue(value), expected)
            for value, expected in ((math.nan, 1), (math.inf, 1), (-1, .1), (0, .1), (.25, .25), (10, 3)):
                self.assertAlmostEqual(lib.speedValue(value), expected)
            delays = [lib.delayValue(x) for x in (.03, .2, .4)]
            duration = sum(delays)
            times = [0, delays[0] / duration, sum(delays[:2]) / duration, 1]
            self.assertAlmostEqual((times[-1] - times[-2]) * duration, .4)

    def test_stat_ownership_links_size_and_nanosecond_snapshot(self):
        for lib in self.libraries:
            for args, valid in (((1, 1, 501, 501, 1), 1), ((1, 1, 501, 501, 30*1024*1024), 1),
                                ((1, 1, 501, 501, 30*1024*1024+1), 0), ((1, 1, 501, 501, 0), 0),
                                ((1, 1, 501, 501, -1), 0), ((0, 1, 501, 501, 1), 0),
                                ((1, 2, 501, 501, 1), 0), ((1, 0, 501, 501, 1), 0),
                                ((1, 1, 0, 501, 1), 0)):
                self.assertEqual(lib.statValue(*args), valid)
            for mutation in range(6):
                self.assertEqual(lib.sameValue(mutation), int(mutation == 0))

    def test_real_production_readers_regular_hardlink_symlink_fifo_and_mutation(self):
        with tempfile.TemporaryDirectory(prefix='ic-dm-files-') as directory:
            directory = pathlib.Path(directory)
            path = directory / 'input'
            for lib in self.libraries:
                for external in (0, 1):
                    for mode, valid in ((0, True), (1, True), (2, False), (3, False),
                                        (4, False), (5, False), (6, False)):
                        path.write_bytes(b'original bytes' * 16)
                        self.assertEqual(lib.readValue(os.fsencode(path), external, mode),
                                         path.stat().st_size if valid else -1)
                    path.write_bytes(b'')
                    self.assertEqual(lib.readValue(os.fsencode(path), external, 0), -1)
                    with path.open('wb') as file:
                        file.truncate(30 * 1024 * 1024 + 1)
                    self.assertEqual(lib.readValue(os.fsencode(path), external, 0), -1)
                    path.write_bytes(b'one link only')
                    hard = directory / 'hard'
                    os.link(path, hard)
                    self.assertEqual(lib.readValue(os.fsencode(path), external, 0), -1)
                    hard.unlink()
                    link = directory / 'link'
                    link.symlink_to(path)
                    self.assertEqual(lib.readValue(os.fsencode(link), external, 0), -1)
                    link.unlink()
                    fifo = directory / 'fifo'
                    os.mkfifo(fifo)
                    self.assertEqual(lib.readValue(os.fsencode(fifo), external, 0), -1)
                    fifo.unlink()
                    self.assertEqual(lib.readValue(os.fsencode(directory), external, 0), -1)
                    # Exactly the source-byte limit is accepted without overflow.
                    with path.open('wb') as file:
                        file.truncate(30 * 1024 * 1024)
                    self.assertEqual(lib.readValue(os.fsencode(path), external, 0), 30 * 1024 * 1024)


def compile_objects(sdk, vendor):
    compiler = shutil.which('clang')
    if not compiler:
        raise RuntimeError('clang missing; no object compilation performed')
    with tempfile.TemporaryDirectory(prefix='ic-dm-objects-') as directory:
        for architecture in ('arm64', 'arm64e'):
            for name in ('Shared/ICDecorationMedia.m', 'prefs/ICDecorationMaterialController.m'):
                output = pathlib.Path(directory) / (pathlib.Path(name).stem + '.' + architecture + '.o')
                subprocess.run([compiler, '-target', architecture + '-apple-ios14.0',
                                '-isysroot', str(sdk), '-I' + str(vendor), '-I' + str(ROOT / 'Shared'),
                                '-Wall', '-Wextra', '-Werror', '-fobjc-arc', '-fblocks',
                                '-Wno-deprecated-declarations', '-Wno-nullability-completeness',
                                '-c', str(ROOT / name), '-o', str(output)], check=True)
                print('OBJECT COMPILE OK:', architecture, name, flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compile', action='store_true', help='also cross-compile new ObjC objects locally')
    parser.add_argument('--sdk', type=pathlib.Path, default=pathlib.Path('/tmp/lbbuild2/theos/sdks/iPhoneOS16.5.sdk'))
    parser.add_argument('--vendor', type=pathlib.Path, default=pathlib.Path('/tmp/lbbuild2/theos/vendor/include'))
    arguments = parser.parse_args()
    if arguments.compile:
        compile_objects(arguments.sdk, arguments.vendor)
    unittest.main(argv=[sys.argv[0]], verbosity=2)
