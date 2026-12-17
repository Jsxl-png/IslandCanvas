#!/usr/bin/env python3
"""Execute the real CF fallback with full/partial/unknown-key fault injection."""
from pathlib import Path
import subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]
SOURCE=(ROOT/'Shared/ICVideoBackground.m').read_text()
def function(text):
 start=text.index('static CFDictionaryRef ICVBCopyRawPreferences(')
 opening=text.index('{',start);depth=0
 for pos in range(opening,len(text)):
  if text[pos]=='{':depth+=1
  elif text[pos]=='}':
   depth-=1
   if not depth:return text[start:pos+1]
 raise ValueError('unclosed production adapter')
PREAMBLE=r'''
#include <stddef.h>
typedef long CFIndex;
typedef struct Obj { int type; CFIndex count; int releases; const void *items[8]; } Obj;
typedef const void *CFTypeRef;
typedef Obj *CFDictionaryRef; typedef Obj *CFArrayRef; typedef Obj *CFStringRef;
enum { STRING=1,ARRAY=2,DICT=3,kCFPreferencesCurrentUser=0,kCFPreferencesAnyHost=0 };
static Obj domain={.type=STRING}, one={.type=STRING}, two={.type=STRING}, unknown={.type=STRING}, extra={.type=STRING};
static Obj schema={.type=ARRAY,.count=2,.items={&one,&two}}, emptyList={.type=ARRAY};
static Obj listed={.type=ARRAY,.count=3,.items={&one,&two,&unknown}};
static Obj changed={.type=ARRAY,.count=4,.items={&one,&two,&unknown,&extra}};
static Obj unknownList={.type=ARRAY,.count=1,.items={&unknown}};
static Obj malformedList={.type=ARRAY,.count=1,.items={&emptyList}};
static Obj full={.type=DICT,.count=3,.items={&one,&two,&unknown}}, empty={.type=DICT};
static Obj partial={.type=DICT,.count=2,.items={&one,&two}};
static Obj withExtra={.type=DICT,.count=4,.items={&one,&two,&unknown,&extra}};
static Obj unknownOnly={.type=DICT,.count=1,.items={&unknown}};
static CFDictionaryRef allResult,schemaResult,enumResult;
static CFArrayRef beforeKeys,afterKeys,applicationList;
static Obj domainList={.type=ARRAY,.count=1,.items={&domain}};
static int syncOK,allCalls,keyCalls,listCalls;
CFArrayRef CFPreferencesCopyApplicationList(int u,int h){(void)u;(void)h;return applicationList;}
int CFEqual(CFTypeRef a,CFTypeRef b){return a==b;}
int CFPreferencesSynchronize(CFStringRef d,int u,int h){(void)d;(void)u;(void)h;return syncOK;}
CFDictionaryRef CFPreferencesCopyMultiple(CFArrayRef k,CFStringRef d,int u,int h){
 (void)d;(void)u;(void)h;if(!k){allCalls++;return allResult;}
 keyCalls++;return k==&schema?schemaResult:enumResult;
}
CFArrayRef CFPreferencesCopyKeyList(CFStringRef d,int u,int h){(void)d;(void)u;(void)h;return listCalls++?afterKeys:beforeKeys;}
unsigned long CFGetTypeID(CFTypeRef value){return (unsigned long)((const Obj *)value)->type;}
unsigned long CFArrayGetTypeID(void){return ARRAY;}
unsigned long CFDictionaryGetTypeID(void){return DICT;}
unsigned long CFStringGetTypeID(void){return STRING;}
CFIndex CFArrayGetCount(CFArrayRef a){return a->count;}
CFIndex CFDictionaryGetCount(CFDictionaryRef d){return d->count;}
CFTypeRef CFArrayGetValueAtIndex(CFArrayRef a,CFIndex i){return i>=0&&i<a->count?a->items[i]:NULL;}
int CFDictionaryContainsKey(CFDictionaryRef d,CFTypeRef k){for(CFIndex i=0;i<d->count;i++)if(d->items[i]==k)return 1;return 0;}
void CFRelease(CFTypeRef v){((Obj *)v)->releases++;}
static void reset(void){
 syncOK=1;allCalls=keyCalls=listCalls=0;allResult=&full;schemaResult=&empty;enumResult=&full;
 beforeKeys=afterKeys=NULL;applicationList=&emptyList;full.releases=empty.releases=partial.releases=emptyList.releases=0;
}
#define CHECK(test) do { if(!(test)) return __LINE__; } while(0)
'''
MAIN=r'''
int main(void){int failure;CFDictionaryRef out;
 reset();out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(out==&full&&!failure&&!listCalls&&!keyCalls);
 reset();syncOK=0;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==4&&!allCalls&&!listCalls);
 reset();allResult=NULL;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(out==&empty&&!failure&&listCalls==2&&keyCalls==1);
 reset();allResult=NULL;beforeKeys=afterKeys=&emptyList;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(out==&empty&&!failure&&emptyList.releases==2);
 reset();allResult=NULL;applicationList=&domainList;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3&&empty.releases==1);
 reset();allResult=NULL;applicationList=NULL;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3);
 reset();allResult=NULL;applicationList=&full;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3);
 reset();allResult=NULL;schemaResult=&partial;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3&&partial.releases==1);
 reset();allResult=NULL;beforeKeys=afterKeys=&listed;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(out==&full&&!failure&&CFDictionaryContainsKey(out,&unknown));
 reset();allResult=NULL;beforeKeys=afterKeys=&unknownList;enumResult=&unknownOnly;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(out==&unknownOnly&&!failure);
 reset();allResult=NULL;beforeKeys=afterKeys=&listed;enumResult=&partial;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3&&partial.releases==1);
 reset();allResult=NULL;beforeKeys=afterKeys=&listed;enumResult=&withExtra;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3);
 reset();allResult=NULL;beforeKeys=&listed;afterKeys=&changed;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3);
 reset();allResult=NULL;beforeKeys=&listed;afterKeys=NULL;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3&&full.releases==1);
 reset();allResult=NULL;beforeKeys=&full;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3&&!keyCalls);
 reset();allResult=NULL;beforeKeys=afterKeys=&malformedList;enumResult=&unknownOnly;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3);
 reset();allResult=NULL;schemaResult=NULL;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3);
 reset();allResult=&emptyList;out=ICVBCopyRawPreferences(&domain,&schema,&failure);CHECK(!out&&failure==3&&emptyList.releases==1);
 return 0;
}
'''
class FullRawFallback(unittest.TestCase):
 def execute(self,helper,success):
  with tempfile.TemporaryDirectory() as td:
   source=Path(td)/'fallback.c';source.write_text(PREAMBLE+'\n'+helper+'\n'+MAIN)
   for opt in ('-O0','-O2'):
    binary=Path(td)/('fallback'+opt[2:])
    subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(source),'-o',str(binary)],check=True)
    code=subprocess.run([str(binary)],check=False,timeout=10).returncode
    if success:self.assertEqual(code,0,'production full-key preservation failed')
    else:self.assertNotEqual(code,0,'fault matrix failed to reject a broken adapter')
 def test_full_partial_empty_unknown_and_changed_keysets(self):self.execute(function(SOURCE),True)
 def test_removing_each_completeness_barrier_is_detected(self):
  helper=function(SOURCE)
  for original,replacement in (
   ('count ? listed : keys','keys'),
   ('CFDictionaryGetCount(copied) == count','1'),
   ('CFArrayGetCount(confirmed) == count','1'),
   ('!CFEqual(item,domain)','1'),
  ):
   with self.subTest(mutation=original):
    self.assertEqual(helper.count(original),1)
    self.execute(helper.replace(original,replacement,1),False)
if __name__=='__main__':unittest.main(verbosity=2)
