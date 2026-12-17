#!/usr/bin/env python3
"""Beta16 UI/source contracts and extracted production retime/geometry helpers.
Not UIKit, ImageIO or device execution. Assertions survive Python -O.
"""
from pathlib import Path
import unittest, plistlib, subprocess, tempfile, shutil
R=Path(__file__).resolve().parents[1]
def body(text, token):
 start=text.index(token); left=text.index('{',start); depth=1; i=left+1
 while depth:
  depth += (text[i]=='{')-(text[i]=='}');i+=1
 return text[start:i]
def page(name):return plistlib.loads((R/f'prefs/Resources/{name}.plist').read_bytes())
class Features(unittest.TestCase):
 def test_material_entry_is_immediately_after_mode(self):
  a=page('Compact')['items'];i=next(i for i,v in enumerate(a) if v.get('key')=='mode')
  self.assertEqual(a[i+1].get('label'),'素材库')
  self.assertEqual(a[i+2].get('action'),'openLibrary')
  self.assertEqual(a[i+3].get('label'),'左右同步播放')
  self.assertEqual(a[i+4].get('key'),'albumSyncPlayback')
  self.assertEqual(a[i+5].get('label'),'外观与速度')
  self.assertEqual(a[i+15].get('key'),'albumHeartbeatEnabled')
  self.assertEqual(a[i+16].get('key'),'albumHeartbeatSpeed')
 def test_new_independent_defaults_and_ranges(self):
  a={v['key']:v for v in page('AlbumStyle')['items'] if 'key'in v}
  r={v['key']:v for v in page('RecordingStyle')['items'] if 'key'in v}
  self.assertIs(a['albumHideBackdrop']['default'],False)
  self.assertIs(a['albumSideHideBackdrop']['default'],False)
  self.assertEqual((a['albumSideScale']['default'],a['albumSideScale']['min'],a['albumSideScale']['max']),(1,.5,1.5))
  self.assertEqual(a['albumSideScale']['label'],'右侧副岛专辑缩放')
  self.assertNotIn('albumSideScale',r)
  self.assertNotIn('albumSideHideBackdrop',r)
  for name in ('Expanded','ExpandedAlbumStyle'):
   keys={v['key'] for v in page(name)['items'] if 'key' in v}
   self.assertTrue({'albumSideScale','albumSideHideBackdrop'}.isdisjoint(keys))
  self.assertNotIn('albumExpandedEnabled',a)
  self.assertIs(next(x for x in page('ExpandedAlbumStyle')['items'] if x.get('key')=='albumExpandedEnabled')['default'],False)
  for d,prefix in [(a,'album'),(r,'recording')]:
   self.assertEqual((d[prefix+'PlaybackSpeed']['min'],d[prefix+'PlaybackSpeed']['max']),(.25,4))
   self.assertEqual(d[prefix+'Opacity']['default'],1)
   self.assertEqual(d[prefix+'PlaybackSpeed']['default'],1)
  self.assertEqual(r['recordingOpacity']['min'],.25)
  self.assertEqual(a['albumOpacity']['min'],0)
 def test_home_state_is_configuration_not_runtime_claim(self):
  home=page('Root');s=(R/'prefs/ICHomeStatusCell.h').read_text()
  self.assertNotIn('showRuntimeStatus',str(home));self.assertIn('ICHomeStatusCell',str(home))
  for k in ['ICReadSettings()','ICReadDecorations()','开关已开','读取失败','token!=cell.generation','让灵动岛跟着节拍跳舞']:
   self.assertIn(k,s)
  self.assertNotIn('已实测通过',s)
 def test_staging_not_process_tmp_and_final_decode_still_mandatory(self):
  s=(R/'prefs/ICDecorationMaterialController.m').read_text()
  self.assertNotIn('NSTemporaryDirectory()',s)
  self.assertIn('ICDMPhysicalPath(ICRootDirectory())',s)
  self.assertLess(s.index('ICDecorationDecode(data)'),s.index('ICImportAsset('))
  self.assertIn('O_NOFOLLOW_ANY',s)
  self.assertIn('ICDMExternalSame(&before, &after)',s)
 def test_animation_conversion_and_untrusted_inputs(self):
  s=(R/'prefs/ICImageImport.h').read_text()
  for k in ['conformsToType:UTTypeImage','CGImageSourceGetStatusAtIndex','requireGIF && !gif',
            'count > 1000','canvas * count <= 256000000','CGImageSourceGetCount(check) == outCount',
            'ICInGroupFrames(sourceDelays,count,160,groups,160)','ICInGroupFrames(',
            'kCGImageSourceCreateThumbnailWithTransform','ICInLimit -','CGImageDestinationFinalize',
            'CGDataConsumerRelease(consumer)','groups[j].duration']:
   self.assertIn(k,s)
 def test_album_replacement_and_original_restoration(self):
  s=(R/'src/ICAlbumDecorations.m').read_text()
  apply=body(s,'static void ICADApply(ICADState *state) {')
  for k in ['state.expanded','albumExpandedEnabled','[state restore]','albumHideBackdrop',
            'ICAlbumBackdropAllowed(state.side,left,replace,stateFrames!=nil,hideBackdrop)', 'albumSideHideBackdrop',
            '[base applySuppression]','[base restoreOpacity]','[state detachArt]']:
   self.assertIn(k,apply)
  policy=(R/'Shared/ICAlbumSidePolicy.h').read_text()
  self.assertIn('(side || left) && replace && frames && hide',policy)
  self.assertLess(apply.index('if (!art.contents'),apply.index('[base applySuppression]'))
  self.assertIn('layer.opacity == self.appliedOpacity',body(s,'- (void)restoreOpacity {'))
  self.assertIn('[self detachArt]',body(s,'- (void)restore {\n    [self detachArt]'))
 def test_recording_stale_callbacks_and_prepare_before_suppression(self):
  s=(R/'src/ICRecordingDecorations.m').read_text()
  transition=body(s,'static void ICRTransition(')
  for k in ['ticket == now.transition','element == now.element','now.host.window == window','i < 3']:
   self.assertIn(k,transition)
  self.assertIn('++self.transition',body(s,'- (void)restore {\n    if (!NSThread'))
  reconcile=body(s,'- (void)reconcileNow {')
  self.assertLess(reconcile.index('overlay.superview != host'),reconcile.index('self.portal.ownsHidden = YES'))
  self.assertLess(reconcile.index('overlay.active = YES'),reconcile.index('self.portal.ownsHidden = YES'))
  self.assertIn('overlay.alpha = MAX(.25',reconcile)
  media=(R/'Shared/ICDecorationMedia.m').read_text()
  self.assertIn('double low = self.heartbeatUsesVisibilityFloor ?',media)
  self.assertIn('double lower = self.heartbeatUsesVisibilityFloor ?',media)
 def test_exact_production_time_groups_preserve_total_and_minimum_frame_time(self):
  source=(R/'prefs/ICImageImport.h').read_text()
  helper=body(source,'static size_t ICInGroupFrames(')
  code='#include <math.h>\n#include <stddef.h>\ntypedef struct { size_t first,end; double duration; } ICInGroup;\n'+helper+'''\nint check(const double *d,size_t n,double expected){
 ICInGroup g[160]; size_t m=ICInGroupFrames(d,n,160,g,160); if(!m||m>160)return 1;
 double sum=0; size_t end=0;
 for(size_t i=0;i<m;i++){ if(g[i].first!=end||g[i].end<=g[i].first||g[i].duration<.02)return 2; end=g[i].end;sum+=g[i].duration; }
 if(end!=n||fabs(sum-expected)>1e-9) return 3;
 return 0;
}
int main(void){
 double fast[1000];for(size_t i=0;i<1000;i++)fast[i]=.01;
 if(check(fast,1000,10))return 1;
 double mixed[1000];for(size_t i=0;i<1000;i++)mixed[i]=.001;mixed[0]=3;
 if(check(mixed,1000,3.999))return 2;
 double shortFrames[10];for(size_t i=0;i<10;i++)shortFrames[i]=.001;
 ICInGroup g[160];if(ICInGroupFrames(shortFrames,10,160,g,160)!=0)return 3;
 fast[10]=NAN;if(ICInGroupFrames(fast,1000,160,g,160)!=0)return 4;
 return 0;
}
'''
  cc=shutil.which('cc');self.assertIsNotNone(cc)
  with tempfile.TemporaryDirectory() as td:
   p=Path(td);(p/'groups.c').write_text(code)
   for opt in ['-O0','-O2']:
    build=subprocess.run([cc,'-Wall','-Wextra','-Werror',opt,str(p/'groups.c'),'-lm','-o',str(p/'groups')],capture_output=True,text=True)
    self.assertEqual(build.returncode,0,build.stderr)
    self.assertEqual(subprocess.run([str(p/'groups')]).returncode,0)
 def test_exact_production_phase_helpers_run(self):
  s=(R/'Shared/ICDecorationMedia.m').read_text()
  source='#include <math.h>\n'+ '\n'.join(body(s,k) for k in ['static double ICDMPhase(', 'static double ICDMPlaybackSpeed(', 'static double ICDMPlaybackPhase('])
  source+='''
int main(void) {
 if(ICDMPlaybackSpeed(NAN)!=1 || ICDMPlaybackSpeed(0)!=.25 || ICDMPlaybackSpeed(99)!=4) return 1;
 double phase=ICDMPlaybackPhase(12,10,.5,4);
 if(fabs(phase-.625)>1e-12) return 2;
 double newDuration=4/2.;
 if(fabs(ICDMPlaybackPhase(12,12,phase*newDuration,newDuration)-phase)>1e-12) return 3;
 if(fabs(ICDMPlaybackPhase(13,12,phase*newDuration,newDuration)-.125)>1e-12) return 4;
 if(ICDMPlaybackPhase(0,0,0,0)!=0) return 5;
 return 0;
}
'''
  cc=shutil.which('cc');self.assertIsNotNone(cc)
  with tempfile.TemporaryDirectory() as td:
   p=Path(td);(p/'probe.c').write_text(source)
   for opt in ['-O0','-O2']:
    build=subprocess.run([cc,'-Wall','-Wextra','-Werror',opt,str(p/'probe.c'),'-lm','-o',str(p/'probe')],capture_output=True,text=True)
    self.assertEqual(build.returncode,0,build.stderr)
    self.assertEqual(subprocess.run([str(p/'probe')]).returncode,0)
if __name__=='__main__':unittest.main(verbosity=2)
