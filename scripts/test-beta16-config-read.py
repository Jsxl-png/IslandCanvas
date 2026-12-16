#!/usr/bin/env python3
"""Beta16 config-read helper and read-independent key-only save contracts.
Transport mocks execute the exact portable C helper; they are NOT Foundation,
CFPreferences-on-iOS, UIKit, or device execution.
"""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT/'Shared/ICDecorations.m').read_text()
HELPER = SOURCE.split('// BEGIN PORTABLE DECORATION DOMAIN COPY',1)[1].split('\n',1)[1].split('// END PORTABLE DECORATION DOMAIN COPY',1)[0]
PRELUDE = r'''
#include <stddef.h>
#include <stdint.h>
typedef const void *CFArrayRef;
typedef const void *CFDictionaryRef;
typedef const void *CFStringRef;
static CFStringRef kCFPreferencesCurrentUser = (void *)11;
static CFStringRef kCFPreferencesAnyHost = (void *)12;
static int mode, calls, badScope;
static CFStringRef ICDecorationApplicationID(void) { return (void *)13; }
static long CFArrayGetCount(CFArrayRef keys) { return keys == (void *)22 ? 30 : 0; }
static CFDictionaryRef CFPreferencesCopyMultiple(CFArrayRef keys, CFStringRef app, CFStringRef user, CFStringRef host) {
    calls++;
    if (app != (void *)13 || user != (void *)11 || host != (void *)12) badScope = 1;
    if (mode == 1 && !keys) return (void *)31; /* Existing full domain. */
    if (mode == 2) return NULL; /* Both APIs fail. Never defaults. */
    if (!keys) return NULL; /* Apple's empty-domain all-key behavior. */
    return mode == 3 ? (void *)33 : (void *)32; /* A real copied dictionary. */
}
'''
MAIN = r'''
static int check(int m, CFArrayRef keys, CFDictionaryRef expected, int n) {
    mode=m; calls=badScope=0;
    return ICDecorationCopyDomain(keys) == expected && calls == n && !badScope;
}
int main(void) {
    if (!check(0,(void *)22,(void *)32,2)) return 1; /* Empty first use. */
    if (!check(1,(void *)22,(void *)31,1)) return 2; /* Full raw snapshot retained. */
    if (!check(2,(void *)22,NULL,2)) return 3; /* No nil-to-defaults. */
    if (!check(3,(void *)22,(void *)33,2)) return 4; /* Explicit existing known keys. */
    if (!check(0,NULL,NULL,1)) return 5; /* Missing schema cannot authorize init. */
    if (!check(0,(void *)23,NULL,1)) return 6; /* Empty schema also rejected. */
    return 0;
}
'''

class ConfigReadFix(unittest.TestCase):
    def test_read_errors_do_not_gate_key_only_saves(self):
        body=SOURCE.split('static NSDictionary *ICReadDecorationsLocked(void)',1)[1].split('\n}',1)[0]
        self.assertLess(body.index('if (!ICDecorationSynchronize()) return nil;'),body.index('ICDecorationCopyDomain'))
        self.assertIn('NSArray *schemaKeys = ICDecorationDefaults().allKeys;',body)
        self.assertIn('else raw = ICDecorationCopyKnownValuesIndividually(schemaKeys);',body)
        self.assertIn('return ICNormalizeStoredDecorations(raw);',body)
        self.assertIn('CFPreferencesCopyValue((__bridge CFStringRef)key,',SOURCE)
        self.assertIn('if (!values.count) return nil;',SOURCE)
        fallback=SOURCE.split('static NSDictionary *ICDecorationCopyKnownValuesIndividually',1)[1].split('static NSDictionary *ICReadDecorationsLocked',1)[0]
        self.assertNotIn('CFPreferencesSetMultiple',fallback)
        self.assertIn('if (!raw) return nil;',body)
        self.assertNotIn('return ICDecorationDefaults()',body)
        self.assertNotIn('CFPreferencesSet',body)
        stored=SOURCE.split('static NSDictionary *ICNormalizeStoredDecorations(id input)',1)[1].split('\n}',1)[0]
        self.assertIn('if (![input isKindOfClass:NSDictionary.class]) return nil;',stored)
        self.assertIn('for (NSString *key in defaults)',stored)
        self.assertIn('NSDictionary *single = ICNormalizeDecorations(@{key:value});',stored)
        self.assertIn('if (single) known[key] = single[key];',stored)
        self.assertIn('return ICNormalizeDecorations(known);',stored)
        controller=(ROOT/'prefs/ICDecorationsListController.m').read_text()
        self.assertIn('Keep successful current-page',controller)
        write=SOURCE.split('BOOL ICWriteDecorations(',1)[1].split('BOOL ICClearDecorationSelections',1)[0]
        self.assertNotIn('ICReadDecorationsLocked',write)
        self.assertNotIn('CFPreferencesCopyMultiple',write)
        self.assertIn('ICNormalizeDecorations(patch)',write)
        self.assertIn('CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL',write)
        self.assertIn('BOOL saved = ICDecorationSynchronize();',write)
        self.assertLess(write.index('if (!saved)'),write.index('CFNotificationCenterPostNotification'))
        self.assertNotRegex(SOURCE,r'\b(?:unlink|remove|chmod|chown)\(')
        controller=(ROOT/'prefs/ICDecorationsListController.m').read_text()
        drain=controller.split('- (void)drainDecorationIO {',1)[1].split('\n- (id)readPreferenceValue:',1)[0]
        io=drain.split('BOOL saved = ICWriteDecorations([candidate copy], &error);',1)
        self.assertEqual(len(io),2)
        self.assertNotIn('ICReadDecorations()',io[0])
        self.assertIn('Best-effort readback only',io[1])
        self.assertNotIn('showDecorationError:@"保存后无法读取',io[1])
        self.assertIn('保存仅写本次修改项',(ROOT/'prefs/ICDecorationsListController.m').read_text())

    def test_stored_reader_filters_by_schema_and_normalizes_fields_independently(self):
        header=(ROOT/'Shared/ICDecorations.h').read_text()
        schema=set(re.findall(r'X\((\w+)(?:,|\))',header))
        self.assertTrue({'enabled','recordingEnabled','albumEnabled','albumExpandedEnabled','recordingOpacity'} <= schema)
        stored=SOURCE.split('static NSDictionary *ICNormalizeStoredDecorations(id input)',1)[1].split('\n}',1)[0]
        self.assertIn('if (![input isKindOfClass:NSDictionary.class]) return nil;',stored)
        self.assertIn('NSDictionary *defaults = ICDecorationDefaults();',stored)
        self.assertIn('for (NSString *key in defaults)',stored)
        self.assertIn('id value = input[key];',stored)
        self.assertIn('NSDictionary *single = ICNormalizeDecorations(@{key:value});',stored)
        self.assertIn('if (single) known[key] = single[key];',stored)
        self.assertIn('return ICNormalizeDecorations(known);',stored)
        self.assertNotIn('raw.count',stored)
        self.assertNotIn('return ICNormalizeDecorations(input);',stored)
        self.assertNotIn('CFPreferencesSet',stored)
        self.assertNotIn('removeObject',stored)

    def test_ui_keeps_newer_pending_intent_and_marks_unconfirmed_write(self):
        controller=(ROOT/'prefs/ICDecorationsListController.m').read_text()
        drain=controller.split('- (void)drainDecorationIO {',1)[1].split('\n- (id)readPreferenceValue:',1)[0]
        failure=drain.split('if (!saved) {',1)[1].split('} else if (snapshot)',1)[0]
        self.assertIn('NSDictionary *confirmed = self.confirmedDecorationSnapshot;',failure)
        self.assertIn('if (confirmed) [self acceptDecorationSnapshot:confirmed];',failure)
        self.assertIn('self.sourceReadFailed = YES;',failure)
        unreadable=drain.split('} else {',1)[-1]
        self.assertIn('[display addEntriesFromDictionary:candidate];',unreadable)
        candidate_pos=unreadable.index('[display addEntriesFromDictionary:candidate];')
        pending_pos=unreadable.index('[display addEntriesFromDictionary:self.pendingDecorationPatch ?: @{}];')
        self.assertLess(candidate_pos,pending_pos)
        self.assertIn('Preserve pending intent',unreadable)

    def test_exact_production_copy_helper_O0_O2_and_negative_mutations(self):
        compiler=shutil.which('cc') or shutil.which('clang')
        self.assertIsNotNone(compiler,'C compiler required')
        mutations=[
            HELPER.replace('return CFPreferencesCopyMultiple(schemaKeys, ICDecorationApplicationID(),\n        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);','return NULL;'),
            HELPER.replace('if (values) return values;','if (values) { (void)values; }'),
            HELPER.replace('return CFPreferencesCopyMultiple(schemaKeys, ICDecorationApplicationID(),\n        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);','(void)CFPreferencesCopyMultiple(schemaKeys, ICDecorationApplicationID(), kCFPreferencesCurrentUser, kCFPreferencesAnyHost); return (void *)32;')]
        for mutant in mutations: self.assertNotEqual(mutant,HELPER)
        with tempfile.TemporaryDirectory(prefix='ic-beta16-config-') as tmp:
            for opt in ('-O0','-O2'):
                for index,helper in enumerate([HELPER]+mutations):
                    with self.subTest(opt=opt,variant=index):
                        source=Path(tmp)/'probe.c'; binary=Path(tmp)/'probe'
                        source.write_text(PRELUDE+helper+MAIN)
                        built=subprocess.run([compiler,'-std=c11','-Wall','-Wextra','-Werror',opt,str(source),'-o',str(binary)],capture_output=True,text=True,timeout=60)
                        self.assertEqual(built.returncode,0,built.stdout+built.stderr)
                        ran=subprocess.run([str(binary)],capture_output=True,text=True,timeout=30)
                        if index: self.assertNotEqual(ran.returncode,0,'broken read policy survived')
                        else: self.assertEqual(ran.returncode,0,ran.stdout+ran.stderr)

if __name__=='__main__': unittest.main(verbosity=2)
