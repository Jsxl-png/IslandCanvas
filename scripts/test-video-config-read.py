#!/usr/bin/env python3
"""Fault-injection tests for the production CoreFoundation read adapter."""
from pathlib import Path
import subprocess
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'Shared/ICVideoBackground.m').read_text()
def c_function(source, signature):
    start=source.index(signature); opening=source.index('{',start); depth=0
    for pos in range(opening,len(source)):
        if source[pos]=='{': depth+=1
        elif source[pos]=='}':
            depth-=1
            if depth==0: return source[start:pos+1]
    raise AssertionError('unclosed '+signature)
class VideoConfigReadAdapter(unittest.TestCase):
    def test_explicit_empty_copy_and_failure_branches_execute_production_c(self):
        helper=c_function(SOURCE,'static CFDictionaryRef ICVBCopyRawPreferences(')
        preamble=r'''
#include <stddef.h>
typedef struct Obj { int type,count,releases; } Obj;
typedef Obj *CFTypeRef; typedef Obj *CFDictionaryRef; typedef Obj *CFArrayRef; typedef Obj *CFStringRef;
typedef long CFIndex;
enum { T_STRING=1,T_ARRAY=2,T_DICT=3 };
static Obj emptyKeys={T_ARRAY,7,0}, noKeys={T_ARRAY,0,0}, full={T_DICT,3,0}, empty={T_DICT,0,0}, wrong={T_ARRAY,1,0};
static int syncOK=1, allNull=0, explicitNull=0, wrongType=0, syncCalls=0, allCalls=0, keyCalls=0;
enum { kCFPreferencesCurrentUser=0,kCFPreferencesAnyHost=0 };
int CFPreferencesSynchronize(CFStringRef d,int u,int h) { (void)d;(void)u;(void)h;syncCalls++;return syncOK; }
CFDictionaryRef CFPreferencesCopyMultiple(CFArrayRef keys,CFStringRef d,int u,int h) {
 (void)d;(void)u;(void)h;
 if (!keys) { allCalls++; return allNull?NULL:&full; }
 keyCalls++; if(explicitNull)return NULL; return wrongType?&wrong:&empty;
}
CFArrayRef CFPreferencesCopyKeyList(CFStringRef d,int u,int h) { (void)d;(void)u;(void)h;return NULL; }
CFArrayRef CFPreferencesCopyApplicationList(int u,int h) { (void)u;(void)h;return &noKeys; }
int CFEqual(CFTypeRef a,CFTypeRef b) { return a==b; }
CFIndex CFArrayGetCount(CFArrayRef a) { return a->count; }
CFTypeRef CFArrayGetValueAtIndex(CFArrayRef a,CFIndex i) { (void)a;(void)i;return NULL; }
CFIndex CFDictionaryGetCount(CFDictionaryRef d) { return d->count; }
int CFDictionaryContainsKey(CFDictionaryRef d,CFTypeRef k) { (void)d;(void)k;return 0; }
unsigned long CFArrayGetTypeID(void) { return T_ARRAY; }
unsigned long CFStringGetTypeID(void) { return T_STRING; }
unsigned long CFGetTypeID(CFTypeRef a) { return (unsigned long)a->type; }
unsigned long CFDictionaryGetTypeID(void) { return T_DICT; }
void CFRelease(CFTypeRef a) { a->releases++; }
'''
        main=r'''
int main(void) {
 int failure=-1; CFDictionaryRef out;
 syncOK=0; out=ICVBCopyRawPreferences(&full,&emptyKeys,&failure);
 if(out||failure!=4||allCalls||keyCalls||syncCalls!=1)return 1;
 syncOK=1;syncCalls=allCalls=keyCalls=0;failure=-1;allNull=0;
 out=ICVBCopyRawPreferences(&full,&emptyKeys,&failure);
 if(out!=&full||failure||allCalls!=1||keyCalls||syncCalls!=1)return 2;
 syncCalls=allCalls=keyCalls=0;failure=-1;allNull=1;explicitNull=0;
 out=ICVBCopyRawPreferences(&full,&emptyKeys,&failure);
 if(out!=&empty||failure||allCalls!=1||keyCalls!=1||syncCalls!=1||empty.count!=0)return 3;
 syncCalls=allCalls=keyCalls=0;failure=-1;explicitNull=1;
 out=ICVBCopyRawPreferences(&full,&emptyKeys,&failure);
 if(out||failure!=3||allCalls!=1||keyCalls!=1||syncCalls!=1)return 4;
 syncCalls=allCalls=keyCalls=0;failure=-1;explicitNull=0;
 out=ICVBCopyRawPreferences(&full,&noKeys,&failure);
 if(out||failure!=3||allCalls!=1||keyCalls)return 5;
 syncCalls=allCalls=keyCalls=0;failure=-1;explicitNull=0;wrongType=1;
 out=ICVBCopyRawPreferences(&full,&emptyKeys,&failure);
 if(out||failure!=3||wrong.releases!=1)return 6;
 return 0;
}
'''
        source=Path(tempfile.mkdtemp())/'probe.c'
        source.write_text(preamble+'\n'+helper+'\n'+main)
        for opt in ('-O0','-O2'):
            binary=source.with_name('probe'+opt[2:])
            subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(source),'-o',str(binary)],check=True)
            subprocess.run([str(binary)],check=True,timeout=10)
    def test_legacy_fit_mode_is_read_only_compatibility_and_patch_remains_strict(self):
        helper=c_function(SOURCE,'static int ICVBLegacyFitModeNumber(')
        main=r'''
#include <math.h>
int main(void){int v=-1;
 if(!ICVBLegacyFitModeNumber(1,0,0.0,&v)||v!=0)return 1;
 if(!ICVBLegacyFitModeNumber(1,0,1.0,&v)||v!=1)return 2;
 if(ICVBLegacyFitModeNumber(0,1,1.0,&v))return 3;
 if(ICVBLegacyFitModeNumber(1,0,0.5,&v)||ICVBLegacyFitModeNumber(1,0,NAN,&v)||ICVBLegacyFitModeNumber(1,0,INFINITY,&v))return 4;
 return 0;}
'''
        with tempfile.TemporaryDirectory() as td:
            source=Path(td)/'fit.c';source.write_text('#include <math.h>\n'+helper+'\n'+main)
            for opt in ('-O0','-O2'):
                binary=Path(td)/('fit'+opt[2:])
                subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(source),'-lm','-o',str(binary)],check=True)
                subprocess.run([str(binary)],check=True,timeout=10)
    def test_full_read_remains_actor_gated_and_schema_fail_closed(self):
        reader=c_function(SOURCE,'NSDictionary *ICVideoBackgroundReadSettingsWithError(')
        self.assertIn('NSThread.isMainThread || !ICVBAllowedActor()',reader)
        self.assertIn('ICVBReadLocked(error)',reader)
        normalize=c_function(SOURCE,'static NSDictionary *ICVBNormalize(')
        self.assertIn('if (!ICVBStrictSwitch(value,&enabled)) return nil;',normalize)
        self.assertIn('if (!ICVBValidSelectedApps(selectedApps)) return nil;',normalize)
        self.assertIn('if (!uuid) return nil;',normalize)
if __name__=='__main__': unittest.main(verbosity=2)
