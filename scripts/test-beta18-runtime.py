#!/usr/bin/env python3
"""Real C helpers + source ownership contracts; not UIKit or device execution."""
from pathlib import Path
import tempfile,subprocess,unittest
R=Path(__file__).resolve().parents[1]
class Beta18Runtime(unittest.TestCase):
    def test_compiled_exit_and_album_geometry(self):
        code=r'''
#include "ICWaveformExit.h"
#include "ICExpandedAlbumGeometry.h"
#include <stdio.h>
#include <stdlib.h>
#define CHECK(x) do { if(!(x)) { fprintf(stderr,"failed line %d\n",__LINE__); exit(1); } } while(0)
#define EQ(a,b) CHECK(fabs((a)-(b)) < .000001)
int main(void) {
    ICAlbumPlacement p;
    double scales[] = {.5, .75, 1, 1.5, 2, 3, 4, 5};
    for(unsigned i=0;i<sizeof(scales)/sizeof(scales[0]);i++) {
        p=ICExpandedAlbumPlacement(48,48,300,100,scales[i],5,-5);
        EQ(p.scale,scales[i]); EQ(p.dx,15); EQ(p.dy,-5);
        // A 48pt art/package pair must vary, not clamp every value to 24pt.
        EQ(48*p.scale,48*scales[i]);
    }
    double bad[] = {NAN,INFINITY,-1,0,.499,5.001};
    for(unsigned i=0;i<sizeof(bad)/sizeof(bad[0]);i++) {
        p=ICExpandedAlbumPlacement(48,48,300,100,bad[i],5,5);
        EQ(p.scale,1); EQ(p.dx,0); EQ(p.dy,0);
    }
    p=ICExpandedAlbumPlacement(0,48,300,100,5,0,0); EQ(p.scale,1);
    p=ICExpandedAlbumPlacement(48,48,300,NAN,5,0,0); EQ(p.scale,1);
    EQ(ICExitRemaining(10,10,ICExitClose,0,1,0,0),.52);
    EQ(ICExitRemaining(10.3,10,ICExitClose,0,1,0,0),.22);
    EQ(ICExitRemaining(10.52,10,ICExitClose,0,1,0,0),0);
    EQ(ICExitRemaining(10.02,10,ICExitStop,0,1,0,0),.12);
    EQ(ICExitRemaining(10.14,10,ICExitStop,0,1,0,0),0);
    for(unsigned i=0;i<80;i++) {
        double t=10+i*.01;
        double got=ICExitRemaining(t,10,ICExitClose,0,1,0,0);
        EQ(got,fmax(0,.52-(t-10)));
    }
    EQ(ICExitRemaining(10.1,10,ICExitNone,0,1,0,1),0);
    EQ(ICExitRemaining(10.1,10,ICExitClose,0,1,1,0),0);
    EQ(ICExitRemaining(10.1,10,ICExitClose,0,0,0,0),0);
    EQ(ICExitRemaining(NAN,10,ICExitClose,1,1,0,0),0);
    EQ(ICExitRemaining(9,10,ICExitClose,1,1,0,0),0);
    CHECK(ICExitContracting(120,110,32,30));
    CHECK(!ICExitContracting(120,122,32,32));
    CHECK(!ICExitContracting(NAN,110,32,30));
    puts("actual production C geometry/deadline helpers PASS");
}
'''
        with tempfile.TemporaryDirectory() as directory:
            p=Path(directory);(p/'probe.c').write_text(code)
            for optimization in ('-O0','-O2'):
                subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',optimization,
                    '-I'+str(R/'src'),str(p/'probe.c'),'-lm','-o',str(p/'probe')],check=True)
                subprocess.run([str(p/'probe')],check=True)
    def test_exit_release_checks_original_owner(self):
        s=(R/'src/Tweak.m').read_text()
        start=s.index('static void ICReleaseExit(void) {')
        body=s[start:s.index('\nstatic ',start+1)]
        for part in ['old.layer.superlayer == old.originalParent',
                     'old.compactRoot.window == old.compactWindow','parent == old.compactRoot.layer',
                     'sameOwner && inside','!ICRecordFor(ICChosenHost, old.layer)']:
            self.assertIn(part,body)
        self.assertIn('ICExitSignalAt = CACurrentMediaTime()',s)
        self.assertIn('ICExitSignalAt > 0 ? ICExitSignalAt : now',s)
    def test_scale_limits_are_expanded_only(self):
        s=(R/'Shared/ICDecorations.h').read_text()
        for name in ('albumExpandedScale','albumExpandedRightScale'):
            self.assertIn(f'X({name}, 1.0, 0.5, 5.0)',s)
        for name in ('albumLeftScale','albumRightScale'):
            self.assertIn(f'X({name}, 1.0, 0.5, 1.5)',s)

if __name__=='__main__':unittest.main()
