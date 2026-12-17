#!/usr/bin/env python3
"""Production C gates + Objective-C wiring checks; not a UIKit/device playback test."""
from pathlib import Path
import re, subprocess, tempfile, unittest, shutil
R=Path(__file__).resolve().parents[1]
S=(R/'prefs/ICVideoBackgroundHomeController.m').read_text()
def body(s, marker):
    start=s.index(marker); left=s.index('{',start); depth=1; right=left+1
    while depth:
        depth+=(s[right]=='{')-(s[right]=='}');right+=1
    return s[start:right]
def require(condition, message='home preview contract failed'):
    if not condition:raise AssertionError(message)
def wiring(s):
    write=body(s,'- (void)performSourceWrite:')
    require('ICVBHomeCanEdit(self.sourceReadable,self.sourceBusy)' in write)
    require('self.sourceBusy=YES' in write)
    require('self.sourceBusy=NO' in write)
    require(write.index('self.sourceBusy=NO')<write.index('if(completion)completion'))
    require('revision!=' not in write and 'sourceRevision' not in write)
    require('[self refreshSourceHeader]' in write)
    refresh=body(s,'- (void)refreshSourceHeader')
    for token in ('request!=self.previewRequest','ICVBHomeTicketValid','ICVBHomePreviewQueue()',
                  'ICVBHomePrepare(settings,primary,request)',
                  'ICVBHomePrepare(settings,ICVideoBackgroundLibraryScopeCompact,request)',
                  'installMedia:mainMedia','installMedia:smallMedia'):
        require(token in refresh,token)
    require('invalidateSourcePreview' in body(s,'- (void)viewWillDisappear:'))
    require('invalidateSourcePreview' in body(s,'- (void)sourceResignedActive:'))
    invalid=body(s,'- (void)invalidateSourcePreview')
    for token in ('++self.sourceRevision','[self.previewRequest cancel]','primaryMedia clearMedia','compactMedia clearMedia'):require(token in invalid)
    require('[self refreshSourceHeader]' in body(s,'- (void)reloadConfiguration'))
    prepare=body(s,'static NSDictionary *ICVBHomePrepare')
    require(prepare.count('ICVideoBackgroundMaterialURL(')==2)
    require('ICVBHomeEffectiveScope' in prepare and 'ICVBHomeSameFile' in prepare)
    require('sharedBackground' not in prepare and 'stringByAppendingPath' not in prepare)
    video=body(s,'static AVAsset *ICVBHomeVideo')
    require('tracks.count!=1' in video and 'ICVBHomeVideoBounds' in video)
    require('addMutableTrackWithMediaType:AVMediaTypeVideo' in video)
    require('AVMediaTypeAudio' not in s and 'AVAudioSession' not in s)
    for token in ('self.player.muted=YES','self.player.volume=0','[self.player pause]',
                  '[self.looper disableLooping]','self.videoLayer.player=nil',
                  'count<=(gif?40:1)','10000000-pixels','kCGImageSourceThumbnailMaxPixelSize'):
        require(token in s,token)
class HomePreview(unittest.TestCase):
    def test_production_c_gates_normal_and_optimized(self):
        functions='\n'.join(body(S,'static '+decl) for decl in ('int ICVBHomeCanEdit','int ICVBHomeTicketValid','long ICVBHomeEffectiveScope','int ICVBHomeVideoBounds'))
        code='''#include <math.h>
#include <stdlib.h>
#define ICVideoBackgroundLibraryScopeCompact 1
#define ICVideoBackgroundLibraryScopeExpanded 2
#define ICVideoBackgroundLibraryScopeMain 4
#define CHECK(x) do{if(!(x))abort();}while(0)
'''+functions+'''
int main(void){
 for(int r=0;r<2;r++)for(int b=0;b<2;b++)CHECK(ICVBHomeCanEdit(r,b)==(r&&!b));
 // A excludes B; A completion releases all controls even if a preview token changed.
 for(int ok=0;ok<2;ok++) { int busy=0,readable=1;
   CHECK(ICVBHomeCanEdit(readable,busy));busy=1;
   CHECK(!ICVBHomeCanEdit(readable,busy)); // B cannot enter
   unsigned long long preview=100; ++preview; // navigation/refresh cannot own busy cleanup
   busy=0;CHECK(ICVBHomeCanEdit(readable,busy));CHECK(preview==101);(void)ok;
 }
 for(long scope=0;scope<7;scope++)for(int selected=0;selected<2;selected++)
   CHECK(ICVBHomeEffectiveScope(scope,selected)==(!selected&&(scope==1||scope==2)?4:scope));
 for(unsigned long long a=0;a<4;a++)for(unsigned long long b=0;b<4;b++)
 for(long slot=0;slot<3;slot++)for(long requested=0;requested<3;requested++)
 for(int visible=0;visible<2;visible++)for(int cancelled=0;cancelled<2;cancelled++)
   CHECK(ICVBHomeTicketValid(a,b,slot,requested,visible,cancelled)==(a==b&&slot==requested&&visible&&!cancelled));
 CHECK(ICVBHomeVideoBounds(600,3840,2160));CHECK(!ICVBHomeVideoBounds(600.1,3840,2160));
 CHECK(!ICVBHomeVideoBounds(NAN,100,100));CHECK(!ICVBHomeVideoBounds(1,INFINITY,100));
 CHECK(!ICVBHomeVideoBounds(1,3840,3840));CHECK(!ICVBHomeVideoBounds(0,1,1));
 return 0;
}
'''
        cc=shutil.which('cc') or shutil.which('clang');self.assertIsNotNone(cc)
        with tempfile.TemporaryDirectory() as d:
            p=Path(d);(p/'gates.c').write_text(code)
            for opt in ('-O0','-O2'):
                subprocess.run([cc,'-std=c11',opt,'-Wall','-Werror',str(p/'gates.c'),'-lm','-o',str(p/'gates')],check=True)
                subprocess.run([str(p/'gates')],check=True)
    def test_lifecycle_write_cleanup_and_bounded_decode_wiring(self):wiring(S)
    def test_fault_injection_rejects_safety_regressions(self):
        for old,new in [('self.sourceBusy=NO','self.sourceBusy=YES'),
                        ('ICVBHomeTicketValid(self.sourceRevision','ICVBHomeTicketBroken(self.sourceRevision'),
                        ('[self.previewRequest cancel]',''),
                        ('self.player.muted=YES','self.player.muted=NO'),
                        ('count<=(gif?40:1)','count<=(gif?4000:1)'),
                        ('tracks.count!=1','tracks.count<1'),
                        ('ICVBHomePrepare(settings,ICVideoBackgroundLibraryScopeCompact,request)','ICVBHomePrepare(settings,ICVideoBackgroundLibraryScopeMain,request)')]:
            with self.subTest(mutation=old),self.assertRaises((AssertionError,ValueError)):wiring(S.replace(old,new))
if __name__=='__main__':unittest.main(verbosity=2)
