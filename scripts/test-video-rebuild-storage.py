#!/usr/bin/env python3
"""Focused storage/schema regression checks for the independent video rebuild."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'Shared/ICVideoBackground.m').read_text()
HEADER = (ROOT / 'Shared/ICVideoBackground.h').read_text()


def c_function(source, signature):
    start = source.index(signature)
    opening = source.index('{', start)
    depth = 0
    for pos in range(opening, len(source)):
        if source[pos] == '{':
            depth += 1
        elif source[pos] == '}':
            depth -= 1
            if depth == 0:
                return source[start:pos + 1]
    raise AssertionError(f'unclosed production helper: {signature}')


def c_enum(source, marker):
    start = source.index(marker)
    end = source.index('};', start) + 2
    return source[start:end]


class VideoRebuildStorage(unittest.TestCase):
    def test_independent_scope_and_defaults_contract(self):
        for name, value in (('Shared', 0), ('Compact', 1), ('Expanded', 2),
                            ('Side', 3), ('Main', 4), ('LockScreen', 5), ('ControlCenter', 6)):
            self.assertRegex(HEADER, rf'ICVideoBackgroundLibraryScope{name}\s*=\s*{value}')
        self.assertIn('#define ICVideoBackgroundScopeMain ICVideoBackgroundLibraryScopeMain', HEADER)
        self.assertIn('#define ICVideoBackgroundScopeLockScreen ICVideoBackgroundLibraryScopeLockScreen', HEADER)
        self.assertIn('ICVideoBackgroundIndependentSelectionKeyForScope', HEADER)
        self.assertIn('ICVideoBackgroundSelectedIDForIndependentScope', HEADER)
        defaults = c_function(SOURCE, 'NSDictionary<NSString *, id> *ICVideoBackgroundDefaults(')
        for key, value in (
            ('enabled', '@NO'), ('mainEnabled', '@YES'), ('notificationEnabled', '@NO'),
            ('lockScreenEnabled', '@NO'), ('controlCenterEnabled', '@NO'), ('glassEnabled', '@NO'), ('loopEnabled', '@YES'),
            ('diagnosticLogging', '@NO'), ('triggerMode', '@0'), ('selectedApps', '@[]'),
            ('mainSelectedID', '@""'), ('compactSelectedID', '@""'),
            ('expandedSelectedID', '@""'), ('lockScreenSelectedID', '@""'), ('controlCenterSelectedID', '@""'),
            ('hideWhenLocked', '@YES'), ('sharedBackground', '@YES'),
        ):
            self.assertIn(f'@"{key}":{value}', defaults)
        normal = c_function(SOURCE, 'static NSDictionary *ICVBNormalize(')
        self.assertIn('ICVBShouldUseLegacyMainSelection(raw[@"mainSelectedID"] != nil)', normal)
        self.assertIn('result[@"mainSelectedID"] = result[@"selectedSharedID"]', normal)
        self.assertNotIn('result[@"selectedSideID"] =', normal)
        self.assertNotRegex(SOURCE, r'@"(?:title|body|path|filePath)"')

    def test_explicit_new_selection_api_and_legacy_behavior(self):
        helper = c_function(SOURCE, 'NSString *ICVideoBackgroundIndependentSelectionKeyForScope(')
        for scope, key in (('Main', 'mainSelectedID'), ('Compact', 'compactSelectedID'),
                           ('Expanded', 'expandedSelectedID'), ('Side', 'selectedSideID'),
                           ('LockScreen', 'lockScreenSelectedID'), ('ControlCenter', 'controlCenterSelectedID')):
            self.assertIn(f'case ICVideoBackgroundLibraryScope{scope}: return @"{key}";', helper)
        selected = c_function(SOURCE, 'NSString *ICVideoBackgroundSelectedIDForIndependentScope(')
        self.assertIn('ICVideoBackgroundIndependentSelectionKeyForScope(scope)', selected)
        self.assertIn('value = settings[@"selectedSharedID"] ?: settings[@"sharedSelectedID"] ?: settings[@"selectedID"]', selected)
        legacy = c_function(SOURCE, 'NSString *ICVideoBackgroundSelectionKeyForScope(')
        self.assertIn('if (shared || scope == ICVideoBackgroundLibraryScopeShared)', legacy)
        self.assertIn('ICVideoBackgroundIndependentSelectionKeyForScope(scope)', legacy)
        normalize = c_function(SOURCE, 'static NSDictionary *ICVBNormalize(')
        self.assertIn('@"selectedSideID"', normalize)
        self.assertIn('result[key] = uuid', normalize)
        self.assertNotIn('result[@"selectedSideID"] = result[@"selectedSharedID"]', normalize)
        self.assertIn('if (!value && scope == ICVideoBackgroundLibraryScopeMain)', selected)
        self.assertIn('return ICVBCanonicalID(value,YES)', selected)
        self.assertNotIn('sharedBackground', selected)
        # Only Main can inherit Shared: its root is the same physical directory.
        self.assertEqual(selected.count('value = settings[@"selectedSharedID"]'), 1)
        self.assertNotIn('result[@"compactSelectedID"] = result[@"selectedSharedID"]', normalize)
        self.assertNotIn('result[@"expandedSelectedID"] = result[@"selectedSharedID"]', normalize)
        self.assertNotIn('selectedSideID"] = result[@"selectedSharedID"]', SOURCE)

    def test_production_selection_keys_and_catalogues_for_both_legacy_modes(self):
        # Execute the production switch/branch bodies as C strings; no Foundation
        # emulation, and no duplicate Python routing implementation under test.
        enums = '\n'.join(f'  ICVideoBackgroundLibraryScope{name}={value},'
            for name, value in (('Shared', 0), ('Compact', 1), ('Expanded', 2),
                                ('Side', 3), ('Main', 4), ('LockScreen', 5), ('ControlCenter', 6)))
        prelude = ('#include <string.h>\n#include <stddef.h>\n'
            'typedef enum {\n' + enums + '\n} ICVideoBackgroundLibraryScope;\n'
            'typedef ICVideoBackgroundLibraryScope ICVideoBackgroundScope;\n')
        helpers = [c_function(SOURCE, signature) for signature in (
            'static int ICVBKnownScope(long long',
            'static const char *ICVBChildFolderForScope(',
            'NSString *ICVideoBackgroundIndependentSelectionKeyForScope(',
            'NSString *ICVideoBackgroundSelectionKeyForScope(')]
        helpers = [body.replace('NSString *', 'const char *').replace('@"', '"')
                   .replace('BOOL shared', 'int shared') for body in helpers]
        harness = r'''
int main(void) {
  const char *keys[]={"", "compactSelectedID", "expandedSelectedID", "selectedSideID", "mainSelectedID", "lockScreenSelectedID", "controlCenterSelectedID"};
  const char *folders[]={"", "Compact", "Expanded", "Side", "", "LockScreen", "ControlCenter"};
  for (int shared=0;shared<=1;++shared) for (int scope=0;scope<=6;++scope) {
    const char *key=ICVideoBackgroundIndependentSelectionKeyForScope(scope);
    if (strcmp(key,keys[scope])) return 1;
    if (strcmp(ICVBChildFolderForScope(scope),folders[scope])) return 2;
    const char *legacy=(scope==0 || (shared && scope!=4 && scope!=5 && scope!=6))?"selectedSharedID":keys[scope];
    if (strcmp(ICVideoBackgroundSelectionKeyForScope(scope,shared),legacy)) return 3;
  }
  if (ICVideoBackgroundIndependentSelectionKeyForScope(-1)[0] ||
      ICVideoBackgroundIndependentSelectionKeyForScope(7)[0]) return 4;
  return 0;
}
'''
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / 'selection.c'
            src.write_text(prelude + '\n'.join(helpers) + harness)
            for opt in ('-O0', '-O2'):
                binary = Path(td) / ('selection' + opt[2:])
                subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', opt,
                                str(src), '-o', str(binary)], check=True)
                subprocess.run([str(binary)], check=True, timeout=10)

    def test_fixed_child_mapping_is_shared_main_side_lock_screen(self):
        known = c_function(SOURCE, 'static int ICVBKnownScope(long long')
        child = c_function(SOURCE, 'static const char *ICVBChildFolderForScope(long long')
        path = c_function(SOURCE, 'static NSString *ICVBPathForScope(')
        root = c_function(SOURCE, 'static BOOL ICVBOpenRoot(')
        self.assertIn('scope >= 0 && scope <= 6', known)
        self.assertIn('case 0: case 4: return ""', child)
        self.assertIn('case 3: return "Side"', child)
        self.assertIn('case 5: return "LockScreen"', child)
        self.assertIn('ICVBChildFolderForScope(scope)', path)
        self.assertIn('ICVBChildFolderForScope(scope)', root)
        self.assertIn('O_NOFOLLOW_ANY', root)
        self.assertIn('ICVBOpenOwnedChild(root,child,create,YES)', root)
        for signature in ('NSArray<NSDictionary<NSString *,id> *> *ICVideoBackgroundListMaterials(',
                          'static NSString *ICVBImportStaged(',
                          'BOOL ICVideoBackgroundDeleteMaterial('):
            self.assertIn('ICVBOpenRoot(scope', c_function(SOURCE, signature))
        delete = c_function(SOURCE, 'BOOL ICVideoBackgroundDeleteMaterial(')
        self.assertIn('ICVBClearSelectionForDeletedMaterial(scope,identifier,error)', delete)
        # Delete is filename-scoped and must not sweep/remove unrelated files.
        self.assertIn('unlinkat(root,name.fileSystemRepresentation,0)', delete)
        self.assertNotIn('unlinkat(root,"', delete)

    def test_schema_is_allowlisted_and_rejects_malformed_new_values(self):
        allow = c_function(SOURCE, 'static NSSet *ICVBSettingKeys(')
        for key in ('mainSelectedID', 'lockScreenSelectedID', 'controlCenterSelectedID', 'controlCenterEnabled', 'mainEnabled', 'notificationEnabled',
                    'lockScreenEnabled', 'glassEnabled', 'loopEnabled', 'diagnosticLogging',
                    'triggerMode', 'selectedApps'):
            self.assertIn(f'@"{key}"', allow)
        normal = c_function(SOURCE, 'static NSDictionary *ICVBNormalize(')
        for key in ('mainEnabled', 'notificationEnabled', 'lockScreenEnabled', 'glassEnabled',
                    'loopEnabled', 'diagnosticLogging'):
            self.assertIn(f'@"{key}"', normal)
        self.assertIn('ICVBStrictSwitch(value,&enabled)', normal)
        self.assertIn('ICVBStrictInteger(triggerMode,0,2,&mode)', normal)
        self.assertIn('ICVBValidSelectedApps(selectedApps)', normal)
        self.assertIn('result[@"selectedApps"] = [selectedApps copy]', normal)
        apps = c_function(SOURCE, 'static BOOL ICVBValidSelectedApps(')
        self.assertIn('[raw count] > 128', apps)
        self.assertIn('[(NSString *)item length] > 255', apps)
        self.assertIn('dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO', apps)
        self.assertIn('[seen containsObject:item]', apps)
        strict = c_function(SOURCE, 'static BOOL ICVBStrictInteger(')
        self.assertIn('CFBooleanGetTypeID()', strict)
        self.assertIn('CFNumberIsFloatType', strict)
        self.assertIn('ICVBIntegerWithinRange', strict)

    def test_write_patch_sync_notification_and_legacy_ignored_values(self):
        writer = c_function(SOURCE, 'BOOL ICVideoBackgroundWriteSettings(')
        self.assertIn('ICVBNormalize(patch)', writer)
        self.assertIn('[key isEqual:@"speed"] || [key isEqual:@"hideNotificationBackground"]', writer)
        self.assertIn('else if (valid[key]) changes[key] = valid[key]', writer)
        self.assertLess(writer.index('ICVBApplySettingsLocked(currentRaw,changes,@[@"speed"])'), writer.index('CFNotificationCenterPostNotification'))
        self.assertIn('ICVBApplySettingsLocked(currentRaw,changes,@[@"speed"])', writer)
        self.assertIn('if (!different)', writer)
        read_raw = c_function(SOURCE, 'static NSDictionary *ICVBReadRawLockedWithError(')
        helper = c_function(SOURCE, 'static CFDictionaryRef ICVBCopyRawPreferences(')
        self.assertIn('CFPreferencesCopyMultiple(NULL,domain,', helper)
        self.assertIn('if (!copied)', helper)
        self.assertIn('CFPreferencesCopyKeyList(domain,', helper)
        self.assertIn('CFPreferencesCopyMultiple(count ? listed : keys,domain,', helper)
        self.assertIn('CFDictionaryGetCount(copied) == count', helper)
        self.assertIn('CFArrayGetCount(confirmed) == count', helper)
        self.assertIn('if (!keys || CFArrayGetCount(keys) == 0)', helper)
        self.assertIn('if (failure) *failure = 4', helper)
        self.assertIn('if (failure) *failure = 3', helper)
        self.assertIn('ICVBCopyRawPreferences((__bridge CFStringRef)ICVideoBackgroundDomain', read_raw)
        self.assertIn('if (!raw) return nil;', c_function(SOURCE, 'static NSDictionary *ICVBReadLocked(NSError **error)'))
        self.assertIn('NSDictionary *currentRaw = ICVBReadRawLocked()', writer)
        self.assertIn('if (!current) { pthread_mutex_unlock(&ICVBSettingsLock)', writer)
        self.assertIn('if (![currentRaw[key] isEqual:changes[key]])', writer)
        self.assertNotIn('current[key] isEqual:changes[key]', writer)
        self.assertIn('ICVBApplySettingsLocked(currentRaw,changes,@[@"speed"])', writer)
        transaction = c_function(SOURCE, 'static BOOL ICVBApplySettingsLocked(')
        self.assertIn('CFPreferencesSetMultiple', transaction)
        self.assertIn('if (ICVBSync()) return YES;', transaction)
        self.assertIn('raw[key]', transaction)
        self.assertIn('(void)ICVBSync()', transaction)
        self.assertIn('ICVBApplySettingsLocked(raw,changes,remove)', c_function(SOURCE, 'static BOOL ICVBClearSelectionForDeletedMaterial('))
        delete = c_function(SOURCE, 'BOOL ICVideoBackgroundDeleteMaterial(')
        self.assertIn('BOOL durable = fsync(root) == 0', delete)
        self.assertLess(delete.index('BOOL cleared = ICVBClearSelectionForDeletedMaterial'), delete.index('if (!durable)'))
        self.assertIn('if (!durable)', delete)
        self.assertIn('CFNotificationCenterPostNotification', writer)
        self.assertLess(writer.index('if (!ok)'), writer.index('CFNotificationCenterPostNotification'))
        self.assertIn('NSDictionary *currentRaw = ICVBReadRawLocked()', writer)
        self.assertIn('Persist explicit choices', writer)

    def test_switch_validation_rejects_floating_numbers_and_shadowed_aliases(self):
        strict_switch = c_function(SOURCE, 'static BOOL ICVBStrictSwitch(')
        self.assertIn('CFBooleanGetTypeID()', strict_switch)
        self.assertIn('CFNumberGetTypeID()', strict_switch)
        self.assertIn('CFNumberIsFloatType', strict_switch)
        self.assertIn('ICVBValidSwitchNumber(isNumber,isBoolean,isFloating,number)', strict_switch)
        switch = c_function(SOURCE, 'static int ICVBValidSwitchNumber(')
        self.assertIn('(isBoolean || (isNumber && !isFloating))', switch)
        normalize = c_function(SOURCE, 'static NSDictionary *ICVBNormalize(')
        self.assertIn('@[@"sharedBackground",@"shareBackground"]', normalize)
        self.assertIn('@[@"selectedSharedID",@"sharedSelectedID",@"selectedID"]', normalize)
        self.assertIn('ICVBStrictSwitch(raw[key],NULL)', normalize)
        self.assertIn('!ICVBCanonicalID(raw[key],YES)', normalize)

    def test_library_root_migration_and_lock_screen_directory_safety(self):
        directory = c_function(SOURCE, 'NSString *ICVideoBackgroundDirectoryPath(void)')
        self.assertIn('IslandCanvas/VideoBackground', directory)
        root = c_function(SOURCE, 'static BOOL ICVBOpenRoot(')
        for token in ('/private/var/mobile/Library', 'O_NOFOLLOW_ANY', 'Application Support',
                      'ICVBOpenOwnedChild(island,"VideoBackground",create,YES)',
                      'ICVBOpenOwnedChild(root,child,create,YES)'):
            self.assertIn(token, root)
        mapping = c_function(SOURCE, 'static const char *ICVBChildFolderForScope(')
        self.assertIn('case 0: case 4: return ""', mapping)
        self.assertIn('case 5: return "LockScreen"', mapping)

    def test_production_c_guards_normal_and_optimized(self):
        functions = [
            c_function(SOURCE, 'static int ICVBValidBundleIDBytes('),
            c_function(SOURCE, 'static int ICVBKnownScope(long long'),
            c_function(SOURCE, 'static int ICVBShouldUseLegacyMainSelection('),
            c_function(SOURCE, 'static const char *ICVBChildFolderForScope('),
            c_function(SOURCE, 'static int ICVBBytesEqual('),
            c_enum(SOURCE, 'enum {\n    ICVBDeleteMainSelection'),
            c_function(SOURCE, 'static void ICVBDeletedSelectionPlan('),
            c_function(SOURCE, 'static int ICVBIntegerWithinRange('),
            c_function(SOURCE, 'static int ICVBValidSwitchNumber('),
        ]
        main = r'''
#include <math.h>
#include <string.h>
int main(void) {
  const char *good[] = {"com.apple.springboard", "com.apple.mobilecal", "org.example.app",
    "a.b", "com.1password.ios", "com.example.my-app", NULL};
  const char *bad[] = {"", "a", "abc", ".com.app", "com.app.", "com..app",
    "com.-app", "com.app-", "com.foo_bar.app", "com.caf\xc3\xa9.app", NULL};
  for (int i=0; good[i]; ++i) if (!ICVBValidBundleIDBytes((const unsigned char *)good[i], strlen(good[i]))) return 10+i;
  for (int i=0; bad[i]; ++i) if (ICVBValidBundleIDBytes((const unsigned char *)bad[i], strlen(bad[i]))) return 30+i;
  char boundary[256]; size_t n=0;
  for (int label=0; label<4; ++label) {
    memset(boundary+n,'a'+label,63); n+=63;
    if (label<3) boundary[n++]='.';
  }
  boundary[n]='\0';
  if (n!=255 || !ICVBValidBundleIDBytes((const unsigned char *)boundary,n)) return 50;
  if (ICVBValidBundleIDBytes((const unsigned char *)boundary,256)) return 51;
  char long_label[66]; memset(long_label,'a',64); long_label[64]='.'; long_label[65]='b';
  if (ICVBValidBundleIDBytes((const unsigned char *)long_label,sizeof(long_label))) return 52;
  if (ICVBValidBundleIDBytes(NULL,0)) return 53;

  if (!ICVBKnownScope(0)||!ICVBKnownScope(1)||!ICVBKnownScope(2)||!ICVBKnownScope(3)||!ICVBKnownScope(4)||!ICVBKnownScope(5)||!ICVBKnownScope(6)) return 60;
  if (ICVBKnownScope(-1)||ICVBKnownScope(7)||ICVBKnownScope(0x100000000LL)||
      ICVBKnownScope(LLONG_MIN)||ICVBKnownScope(LLONG_MAX)) return 61;
  if (!ICVBBytesEqual(ICVBChildFolderForScope(0),"")||!ICVBBytesEqual(ICVBChildFolderForScope(4),"")) return 62;
  if (!ICVBBytesEqual(ICVBChildFolderForScope(3),"Side")||!ICVBBytesEqual(ICVBChildFolderForScope(5),"LockScreen")||!ICVBBytesEqual(ICVBChildFolderForScope(6),"ControlCenter")) return 63;
  if (ICVBChildFolderForScope(-1)||ICVBChildFolderForScope(7)||ICVBChildFolderForScope(0x100000004LL)||
      ICVBChildFolderForScope(LLONG_MIN)||ICVBChildFolderForScope(LLONG_MAX)) return 64;
  if (!ICVBShouldUseLegacyMainSelection(0)||ICVBShouldUseLegacyMainSelection(1)) return 65;

  const char *a="AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA";
  const char *b="BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB";
  unsigned char clear[ICVBDeletePlanCount];
  ICVBDeletedSelectionPlan(4,a,0,NULL,1,a,1,a,1,a,NULL,NULL,NULL,NULL,NULL,clear);
  if (!clear[ICVBDeleteMainSelection]||!clear[ICVBDeleteSelectedSharedID]||!clear[ICVBDeleteSharedSelectedID]||!clear[ICVBDeleteSelectedID]) return 70;
  ICVBDeletedSelectionPlan(4,a,1,b,1,a,1,a,1,a,NULL,NULL,NULL,NULL,NULL,clear);
  if (clear[ICVBDeleteMainSelection]||!clear[ICVBDeleteSelectedSharedID]||!clear[ICVBDeleteSharedSelectedID]||!clear[ICVBDeleteSelectedID]) return 71;
  ICVBDeletedSelectionPlan(3,a,1,a,1,a,1,a,1,a,NULL,NULL,a,a,NULL,clear);
  if (clear[ICVBDeleteSideSelection]!=1||clear[ICVBDeleteMainSelection]||clear[ICVBDeleteLockScreenSelection]) return 72;
  ICVBDeletedSelectionPlan(5,a,1,a,1,a,1,a,1,a,NULL,NULL,a,a,NULL,clear);
  if (clear[ICVBDeleteLockScreenSelection]!=1||clear[ICVBDeleteMainSelection]||clear[ICVBDeleteSideSelection]) return 73;
  ICVBDeletedSelectionPlan(2,a,0,NULL,0,NULL,0,NULL,0,NULL,NULL,a,NULL,NULL,NULL,clear);
  if (clear[ICVBDeleteExpandedSelection]!=1||clear[ICVBDeleteMainSelection]) return 74;
  ICVBDeletedSelectionPlan(0x100000004LL,a,1,a,1,a,1,a,1,a,NULL,NULL,NULL,NULL,NULL,clear);
  for (int i=0;i<ICVBDeletePlanCount;i++) if (clear[i]) return 76;
  ICVBDeletedSelectionPlan(6,a,1,a,1,a,1,a,1,a,NULL,NULL,NULL,NULL,a,clear);
  if (clear[ICVBDeleteControlCenterSelection]!=1||clear[ICVBDeleteMainSelection]||clear[ICVBDeleteLockScreenSelection]) return 77;

  int result=-1;
  if (!ICVBIntegerWithinRange(1,0,0,2.0,0,2,&result)||result!=2) return 80;
  if (ICVBIntegerWithinRange(1,1,0,1.0,0,2,&result)) return 81;
  if (ICVBIntegerWithinRange(1,0,1,1.0,0,2,&result)) return 82;
  if (ICVBIntegerWithinRange(1,0,0,1.5,0,2,&result)) return 83;
  if (ICVBIntegerWithinRange(1,0,0,3.0,0,2,&result)) return 84;
  if (ICVBIntegerWithinRange(1,0,0,NAN,0,2,&result)) return 85;
  if (!ICVBValidSwitchNumber(1,0,0,0.0)||!ICVBValidSwitchNumber(1,0,0,1.0)||!ICVBValidSwitchNumber(0,1,0,1.0)) return 86;
  if (ICVBValidSwitchNumber(1,0,1,1.0)||ICVBValidSwitchNumber(1,0,0,0.5)||
      ICVBValidSwitchNumber(1,0,0,2.0)||ICVBValidSwitchNumber(0,0,0,1.0)) return 87;
  return 0;
}
'''
        with tempfile.TemporaryDirectory() as td:
            src = Path(td) / 'storage_guards.c'
            src.write_text('#include <stddef.h>\n#include <stdint.h>\n#include <limits.h>\n#include <math.h>\n#include <string.h>\n' +
                           '\n'.join(functions) + '\n' + main)
            for optimization in ('-O0', '-O2'):
                binary = Path(td) / ('probe-' + optimization[1:])
                subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', optimization,
                                str(src), '-lm', '-o', str(binary)], check=True)
                subprocess.run([str(binary)], check=True, timeout=10)


if __name__ == '__main__':
    unittest.main(verbosity=2)
