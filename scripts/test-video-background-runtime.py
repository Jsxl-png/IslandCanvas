#!/usr/bin/env python3
"""Video runtime source contracts and actual extracted metadata gate; not device playback."""
from pathlib import Path
import os,re,subprocess,tempfile,unittest
R=Path(__file__).resolve().parents[1]
S=(R/'src/ICVideoBackgroundRuntime.m').read_text()
P=(R/'prefs/ICVideoBackgroundController.m').read_text()
D=(R/'Shared/ICVideoBackground.m').read_text()
def function(source,signature):
    start=source.index(signature);end=source.find('\nstatic ',start+1)
    return source[start:] if end<0 else source[start:end]
class VideoRuntime(unittest.TestCase):
    def test_stat_only_cache_hit_precedes_snapshot(self):
        read=function(S,'static ICVBMedia *ICVBLoad(') + function(S,'static void ICVBRead(void) {')
        self.assertLess(read.index('ICVBMetadataRevision(url,&metadataRevision)'),read.index('ICVBCopySnapshot(url,&revision)'))
        hit=read[read.index('if ([oldRevision isEqualToString:metadataRevision] && old.loopSetting==loopEnabled)'):read.index('\n    } else {')]
        self.assertIn('revision = metadataRevision',hit)
        self.assertNotIn('ICVBCopySnapshot(',hit)
        self.assertIn('ICVBMetadataRevision(url,&confirmedRevision)',read)
        self.assertIn('[revision isEqualToString:confirmedRevision]',read)
        self.assertIn('generation != ICVBGeneration',read)
        self.assertIn('[current isEqualToDictionary:settings]',read)
        revision=function(S,'static NSString *ICVBRevisionForStat(')
        for field in ('st_dev','st_ino','st_size','st_mtimespec.tv_sec','st_mtimespec.tv_nsec','st_ctimespec.tv_sec','st_ctimespec.tv_nsec'):
            self.assertIn(field,revision)
        metadata=function(S,'static BOOL ICVBMetadataRevision(')
        self.assertIn('O_NOFOLLOW_ANY',metadata)
        self.assertIn('close(input)',metadata)
    def test_three_paths_agree_on_single_silent_video_track(self):
        self.assertIn('count!=1||!asset.playable',D)
        for source,signature,guard in [(S,'static AVAsset *ICVBPrepareVideo(', 'tracks.count != 1'),
                (P,'static AVAsset *ICVBVideoOnlyPreviewAsset(', 'tracks.count!=1')]:
            body=function(source,signature)
            self.assertIn(guard,body)
            self.assertIn('AVMutableComposition',body)
            self.assertIn('addMutableTrackWithMediaType:AVMediaTypeVideo',body)
            self.assertIn('preferredTransform',body)
            self.assertNotIn('AVMediaTypeAudio',body)
        for source in (S,P):
            self.assertNotIn('setCategory:',source)
            self.assertNotIn('setActive:',source)
        self.assertNotIn('playerWithURL:',P)
        self.assertIn('player.muted=YES',P);self.assertIn('player.volume=0',P)
        self.assertIn('media.player.muted=YES',S)
    def test_host_and_owned_resource_lifecycle(self):
        self.assertIn('object_getClass(host) != ICVBHostClass',S)
        self.assertIn('ICVBRefreshing || !NSThread.isMainThread',S)
        self.assertIn('surface.userInteractionEnabled=NO',S)
        self.assertIn('surface.accessibilityElementsHidden=YES',S)
        self.assertIn('[host insertSubview:surface atIndex:0]',S)
        self.assertIn('[self.looper disableLooping]',S)
        self.assertIn('[(AVQueuePlayer *)self.player removeAllItems]',S)
        self.assertIn('[self.surface removeFromSuperview]',S)
        self.assertIn('ICVBPowerMode(ICVBDisplayOff,ICVBLocked,[ICVBConfig[@"hideWhenLocked"] boolValue]',S)
        self.assertIn('if (![ICVBConfig[@"enabled"] boolValue] || [ICVBConfig[@"opacity"] doubleValue]<=0)',S)
        self.assertIn('com.apple.springboard',S)
        self.assertIn('ICStartupTargetSupported',S)
    def test_low_overhead_layout_and_shared_decoder(self):
        layout=function(S,'static void ICVBObserve(')
        self.assertIn('CGRectEqualToRect(state.previousBounds,host.bounds)',layout)
        self.assertIn('ICVBRequestRefresh();',layout)
        for expensive in ('ICVBRefresh();','ICVBRead();','ICVBScan(', 'dispatch_sync', 'ICVBLoad('):
            self.assertNotIn(expensive,layout)
        self.assertIn('if (ICVBRefreshQueued) return;',S)
        self.assertIn('if (media.player) return YES;',S)
        self.assertEqual(S.count('[AVQueuePlayer queuePlayerWithItems:'),1)
        self.assertNotIn('CADisplayLink',S)
        self.assertIn('if (!wanted.count) { [ICVBWatchdog invalidate]',S)
        self.assertIn('UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight',S)
        self.assertIn('state.playerLayer.frame=surface.bounds',S)
        self.assertIn('videoLayer.frame,self.bounds',S)
        self.assertIn('presentation?:host.layer',S)
        self.assertIn('ICVBApplyPending(main)',S)
        self.assertIn('state.transitionDeadline=now+8.0',S)
        self.assertIn('UIViewContentModeScaleAspectFill',S)
        self.assertIn('AVLayerVideoGravityResizeAspectFill',S)
        self.assertNotIn('fitMode',S)
        self.assertIn('1400LL*NSEC_PER_MSEC',S)
        self.assertIn('AVPlayerItemPlaybackStalledNotification',S)
        self.assertIn('current.player.currentItem!=note.object',S)
        self.assertIn('state.imageView=[[UIImageView alloc] initWithImage:media.poster]',S)
        self.assertIn('ICVBDarkBackdropColor(layer)',S)
        self.assertIn('host.layer.backgroundColor=UIColor.clearColor.CGColor',S)
        self.assertNotIn('ICVBInstallBanner',S)
        self.assertNotIn('hideNotificationBackground',S)
        self.assertIn('if (!wanted.count)',S)
        self.assertIn('NSProcessInfoThermalStateDidChangeNotification',S)
        self.assertIn('NSProcessInfoPowerStateDidChangeNotification',S)
        self.assertIn('com.apple.iokit.hid.displayStatus',S)
        self.assertNotIn('AVAssetExportSession',S)
    def test_notification_and_lock_screen_host_gates(self):
        self.assertIn('NSClassFromString(@"NCNotificationShortLookViewController")',S)
        self.assertIn('NSClassFromString(@"NCNotificationShortLookView")',S)
        self.assertIn('notificationRequest',S)
        self.assertIn('sectionIdentifier',S)
        self.assertIn('ICVBVerifiedBannerHost',S)
        self.assertIn('NSSelectorFromString(@"isBanner")',S)
        self.assertIn('ICVBNotificationStates.allObjects',S)
        self.assertIn('ICVideoBackgroundScopeLockScreen',S)
        self.assertIn('ICVBRoleEnabled(locked?5:4',S)
        self.assertIn('if (!state.notificationHost)',S)
        self.assertIn('ICVBPowerMode(ICVBDisplayOff,NO,NO',S)
        self.assertIn('ICVBMediaPowerMode(media)!=2',S)
        self.assertIn('ICVBLogMissingHost',S)
    def test_trigger_app_identity_is_validated_not_frontmost_guess(self):
        self.assertIn('SBMediaController',S)
        self.assertIn('nowPlayingApplication',S)
        self.assertIn('bundleIdentifier',S)
        self.assertIn('ICVBValidBundleIdentifier',S)
        self.assertIn('[sourceIdentifier isEqualToString:nowPlaying]',S)
        self.assertIn('[allowed containsObject:source]',S)
        self.assertIn('ICVBTriggerAllows((int)mode,fresh,ICVBMediaPlaying,identity,matches)',S)
        self.assertIn('method_getNumberOfArguments(method)!=2',S)
        self.assertIn('ICVBRequestRefresh();',S)
    def test_extracted_production_fd_gate(self):
        body=function(S,'static BOOL ICVBMetadataRevision(')
        expression=re.search(r'BOOL valid = (.*?);',body,re.S).group(1)
        c='''#include <sys/stat.h>\n#include <unistd.h>\nint accepts(int input) { struct stat st; return ('''+expression+'''); }\n'''
        harness='''#include <stdio.h>\n#include <fcntl.h>\n#include <stdlib.h>\nint accepts(int);\nint main(int n,char **v) {if(n!=3)return 2;int fd=open(v[1],O_RDONLY|O_NONBLOCK|O_NOFOLLOW);int got=accepts(fd);if(fd>=0)close(fd);return got==atoi(v[2])?0:1;}\n'''
        with tempfile.TemporaryDirectory() as directory:
            p=Path(directory);(p/'gate.c').write_text(c);(p/'main.c').write_text(harness)
            good=p/'good';good.write_bytes(b'x');good.chmod(0o600)
            empty=p/'empty';empty.touch();empty.chmod(0o600)
            big=p/'big';big.touch();os.truncate(big,60*1024*1024+1);big.chmod(0o600)
            writable=p/'write';writable.write_bytes(b'x');writable.chmod(0o666)
            hard=p/'hard';hard.write_bytes(b'x');hard.chmod(0o600);os.link(hard,p/'hard2')
            sym=p/'sym';sym.symlink_to(good)
            fifo=p/'fifo';os.mkfifo(fifo)
            for opt in ('-O0','-O2'):
                subprocess.run(['cc','-std=c11','-D_GNU_SOURCE','-Wall','-Wextra','-Werror',opt,'-include','unistd.h',str(p/'gate.c'),str(p/'main.c'),'-o',str(p/'probe')],check=True)
                for path,expected in [(good,1),(empty,0),(big,0),(writable,0),(hard,0),(sym,0),(fifo,0),(p,0),(p/'missing',0)]:
                    subprocess.run([str(p/'probe'),str(path),str(expected)],check=True,timeout=10)
if __name__=='__main__':unittest.main()
