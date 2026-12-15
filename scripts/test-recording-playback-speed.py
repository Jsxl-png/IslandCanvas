#!/usr/bin/env python3
"""Portable resolver tests, also run by the recording runtime contract suite."""
from pathlib import Path
import subprocess
import tempfile
R = Path(__file__).resolve().parents[1]
source = r'''#include <assert.h>
#include <math.h>
#include "''' + str(R / 'Shared/ICRecordingPlayback.h') + r'''"
int main(void) {
 assert(ICRResolvePlaybackSpeed(0,0,1.5,2,3)==1.5);
 assert(ICRResolvePlaybackSpeed(1,1,1.5,2,3)==3);
 assert(ICRResolvePlaybackSpeed(1,0,1.5,2,3)==2);
 assert(ICRResolvePlaybackSpeed(1,1,1.5,2,NAN)==1.5);
 assert(ICRResolvePlaybackSpeed(1,0,1.5,NAN,3)==1.5);
 assert(ICRResolvePlaybackSpeed(0,1,NAN,2,3)==1.0);
 assert(ICRResolvePlaybackSpeed(1,1,1.5,2,99)==1.5);
 return 0;
}'''
with tempfile.TemporaryDirectory() as d:
 p=Path(d)/'resolver.c'; p.write_text(source)
 for opt in ('-O0','-O2'):
  exe=Path(d)/('resolver'+opt[-1])
  subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(p),'-lm','-o',str(exe)],check=True)
  subprocess.run([str(exe)],check=True)
print('PASS shared compact playback speed resolver -O0/-O2')
