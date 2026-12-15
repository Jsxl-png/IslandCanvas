#!/usr/bin/env python3
"""Execute production power/ownership predicates and check media pipeline invariants."""
from pathlib import Path
import subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]

class Budget(unittest.TestCase):
    def test_policy(self):
        probe=r'''
#include <assert.h>
#include "Shared/ICVideoBudget.h"
#include "src/ICBeta19Dismissal.h"
int main(void) {
    for (int i=0;i<64;++i) {
        int off=i&1, locked=i&2, hide=i&4, low=i&8, t=i>>4;
        int m=ICVBPowerMode(off,locked,hide,low,t);
        if (off || (locked&&hide) || t==3) assert(m==0);
        else if (low || t==2) assert(m==1);
        else assert(m==2);
    }
    assert(!ICVBUseProxy(640,480,30)); assert(!ICVBUseProxy(360,640,24));
    assert(ICVBUseProxy(640,480,60)); assert(ICVBUseProxy(641,360,24));
    assert(ICVBUseProxy(600,600,24)); assert(ICVBUseProxy(360,640,NAN));
    assert(ICVBUseProxy(3840,2160,30)); assert(ICVBUseProxy(1920,1080,25));
    assert(ICVBIsSidePair(80,10,120,34,205,10,34,34));
    assert(ICVBIsSidePair(80,10,120,34,40,10,34,34));
    assert(!ICVBIsSidePair(80,10,120,80,205,10,34,34));
    assert(!ICVBIsSidePair(80,10,120,34,205,35,34,34));
    assert(!ICVBIsSidePair(80,10,120,34,245,10,34,34));
    int a=0,b=1,c=2;
    ICBeta19ExitLease lease={0};
    assert(!ICBeta19ExitStart(&lease,0,&b,&c,5,1,0));
    assert(ICBeta19ExitStart(&lease,&a,&b,&c,5,1,0));
    assert(ICBeta19ExitOwns(&lease,&a,&b,&c,1,5.1));
    assert(!ICBeta19ExitOwns(&lease,&a,&b,&c,0,5.1));
    assert(!ICBeta19ExitOwns(&lease,&a,&c,&b,1,5.1));
    assert(!ICBeta19ExitExpired(&lease,5.1));
    assert(ICBeta19ExitExpired(&lease,lease.deadline));
    assert(ICBeta19ExitExpired(&lease,NAN)); assert(ICBeta19ExitExpired(&lease,4.9));
    ICBeta19ExitRelease(&lease); assert(!ICBeta19ExitOwns(&lease,&a,&b,&c,1,5.1));
    return 0;
}'''
        with tempfile.TemporaryDirectory() as d:
            src=Path(d)/'probe.c'; src.write_text(probe); exe=src.with_suffix('')
            for opt in ('-O0','-O2'):
                subprocess.run(['cc','-std=c11',opt,'-Wall','-Wextra','-Werror','-I',str(ROOT),str(src),'-lm','-o',str(exe)],check=True)
                subprocess.run([str(exe)],check=True)
    def test_handoff_and_heavy_source(self):
        video=(ROOT/'src/ICVideoBackgroundRuntime.m').read_text()
        for token in ('ICVBUseProxy(size.width,size.height,track.nominalFrameRate)',
                      'ICVBWarm && media.highLoad','ICVBCoolTicket!=token',
                      'candidate.parked && candidate.parkToken==ticket',
                      'ICVBApplyPending(main)','ICVBHostCornerRadius(host,host.bounds.size.height)',
                      'presentation?:host.layer','UIViewContentModeScaleAspectFill',
                      'AVLayerVideoGravityResizeAspectFill','1400LL*NSEC_PER_MSEC',
                      'media.parked=NO; ++media.parkToken;',
                      '[media.player pause]; media.parked=YES;',
                      'if (same && wanted.count && !ICVBAgain)',
                      'NSProcessInfoThermalStateFair','ICVBDisplayChanged(YES)'):
            self.assertIn(token,video)
        record=(ROOT/'src/ICRecordingDecorations.m').read_text()
        for token in ('recordingSyncCompactPlayback','albumSyncPlayback','albumPlaybackSpeed',
                      'ICRResolvePlaybackSpeed(', 'ICRNeedsCompactSpeed(settings)',
                      'BOOL compactSpeedStable', 'playbackSpeedMatch = ICRPlaybackSpeed(settings, compactPlaybackSpeed)',
                      'expectedSnapshot.playbackSpeed', 'ICRSceneLeading', 'ICRSceneMinimal',
                      'prior.overlay.superview==old.host && ICRVisible(prior.overlay)',
                      'objc_getAssociatedObject(current,slot)!=old'):
            self.assertIn(token,record)

if __name__=='__main__':unittest.main()
