#!/usr/bin/env python3
"""Static expanded-preferences contracts; not Objective-C, UIKit or device tests.

Run both python3 and python3 -O. unittest assertions intentionally stay active
under optimization. Read local sources only; no git, iOS SDK, network or device.
The descriptor reader is also extracted verbatim and exercised with local clang.
"""
import ctypes
import math
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def text(path):
    return (ROOT / path).read_text(encoding='utf-8')


def method(source, signature):
    return source.split(signature + ' {', 1)[1].split('\n- (', 1)[0].split('\n@end', 1)[0]


def objc_dictionary(source, marker):
    """Source-only literal inventory; nested expressions cannot hide new keys."""
    start = source.index('@{', source.index(marker)) + 2
    depth = 0
    field = start
    entries = {}
    for token in re.finditer(r'"(?:\\.|[^"\\])*"|[{}()\[\],]', source[start:]):
        value = token[0]
        position = start + token.start()
        if value in ('{', '(', '['):
            depth += 1
        elif value in ('}', ')', ']'):
            if depth:
                depth -= 1
            elif value != '}':
                raise ValueError('Unbalanced dictionary: ' + marker)
            else:
                value = 'end'
        if (value == ',' and depth == 0) or value == 'end':
            part = source[field:position].strip()
            if part:
                match = re.fullmatch(r'@"(\w+)"\s*:\s*([\s\S]+)', part)
                if not match or match[1] in entries:
                    raise ValueError('Malformed/duplicate dictionary key: ' + part)
                entries[match[1]] = match[2].strip()
            field = position + 1
        if value == 'end':
            return entries
    raise ValueError('Unclosed dictionary: ' + marker)


PREFS = text('prefs/ICRootListController.m')
EXPANDED = text('prefs/ICExpandedListController.m')
EXPANDED_H = text('prefs/ICExpandedListController.h')
LIB_H = text('prefs/ICLibraryController.h')
LIB = text('prefs/ICLibraryController.m')
LIST, DETAIL = LIB.split('@implementation ICAssetController', 1)
ROOT_PLIST = plistlib.loads((ROOT / 'prefs/Resources/Root.plist').read_bytes())
COMPACT_PLIST = plistlib.loads((ROOT / 'prefs/Resources/Compact.plist').read_bytes())
PAGE = plistlib.loads((ROOT / 'prefs/Resources/Expanded.plist').read_bytes())
ITEMS = {item['key']: item for item in PAGE['items'] if 'key' in item}
DEFAULTS = {
    'expandedEnabled': False, 'expandedSelectedID': '', 'expandedSpeed': 1,
    'expandedSize': 28, 'expandedOffsetX': 0, 'expandedOffsetY': 0,
    'expandedOpacity': 1, 'expandedFitMode': 0, 'expandedShowWhenPaused': False,
    'expandedRotateArtwork': False, 'expandedRotationDuration': 8,
}
RANGES = {
    'expandedSpeed': (0.25, 4), 'expandedSize': (16, 64),
    'expandedOffsetX': (-120, 120), 'expandedOffsetY': (-60, 160),
    'expandedOpacity': (0, 1), 'expandedFitMode': (0, 1),
    'expandedRotationDuration': (2, 30),
}
COMPACT_ORDER = ['enabled', 'mode', 'albumSyncPlayback', 'speed', 'size', 'opacity', 'fitMode',
                 'showWhenPaused', 'rotateArtwork', 'rotationDuration',
                 'albumHeartbeatEnabled', 'albumHeartbeatSpeed', 'offsetX', 'offsetY']
COMPACT_DEFAULTS = [False, 1, False, 1, 28, 1, 0, False, False, 8, False, 1, 0, 0]
ROOT_STAGES = frozenset('''not-attempted path container-shape container-open container-identity
    library-open caches-open mirror-open mirror-create mirror-stat mirror-mode mirror-owner ready'''.split())
ROOT_ERRORS = frozenset('''none denied missing symlink not-directory invalid changed io resource
    unsupported other'''.split())
READ_STAGES = frozenset('''not-read thread process open-root endpoint-before shared-read endpoint-after
    root-reopen root-identity asset-identity final-lock final-snapshot ack-format success'''.split())
SCHEMA3_CATEGORIES = {
    'requestRootStage': ROOT_STAGES, 'readRootStage': ROOT_STAGES,
    'requestRootError': ROOT_ERRORS, 'readRootError': ROOT_ERRORS, 'readStage': READ_STAGES,
}


def safe_status_source():
    return EXPANDED.split('static NSDictionary *ICExpandedSafeStatus(id parsed) {', 1)[1].split('\n}', 1)[0]


def category_entries(source):
    found = re.search(r'NSDictionary\s*\*categories\s*=\s*@\{([\s\S]*?)\};', source)
    if not found:
        raise ValueError('Missing schema3 category allowlist')
    return [(key, re.findall(r'@"([^\"]+)"', values))
            for key, values in re.findall(r'@"(\w+)"\s*:\s*@\[([^\]]*)\]', found[1])]


class PrefsStatusModel:
    """Source-derived UI projection, NOT execution of Objective-C or clipboard.

    An empty projection represents the production helper's nil result.
    """
    def __init__(self):
        source = safe_status_source()
        self.characters = dict(re.findall(r'@"(\w+)": @"([^\"]*)"', source))
        numeric = source.split('for (NSString *key in @[', 1)[1].split(']) {', 1)[0]
        self.numbers = set(re.findall(r'@"(\w+)"', numeric))
        self.categories = {key: set(values) for key, values in category_entries(source)}
        self.subtree_results = set('not-sampled pass view-control view-budget layer-nonfinite '
                                   'layer-nonpositive layer-outside layer-depth layer-budget'.split())
        self.subtree_limits = {'subtreeViews': 64, 'subtreeLayers': 96,
                               'subtreeDepth': 8, 'subtreeFlags': 2047}

    def filter(self, raw):
        if not isinstance(raw, dict):
            return {}
        safe = {}
        for key, allowed in self.characters.items():
            value = raw.get(key)
            if isinstance(value, str) and 0 < len(value) <= 128 and set(value) <= set(allowed):
                safe[key] = value
        subtree_result = raw.get('subtreeResult')
        if isinstance(subtree_result, str) and subtree_result in self.subtree_results:
            safe['subtreeResult'] = subtree_result
        for key in self.categories:
            value = raw.get(key)
            if isinstance(value, str) and value in self.categories[key]:
                safe[key] = value
        for key in self.numbers:
            value = raw.get(key)
            if not isinstance(value, (int, float)) or not math.isfinite(value):
                continue
            if key == 'subtreeSampleTimestamp':
                if not (0 < value <= (1 << 32) - 1): continue
            elif key in self.subtree_limits:
                if value < 0 or int(value) != value or value > self.subtree_limits[key]: continue
            safe[key] = value
        return safe


class ExpandedPreferencesContracts(unittest.TestCase):
    def test_root_keeps_old_parameter_order_and_defaults(self):
        items = [item for item in COMPACT_PLIST['items'] if 'key' in item]
        self.assertEqual([item['key'] for item in items], COMPACT_ORDER)
        self.assertEqual([item['default'] for item in items], COMPACT_DEFAULTS)

    def test_compact_ranges_modes_and_preference_accessors_are_unchanged(self):
        items = {item['key']: item for item in COMPACT_PLIST['items'] if 'key' in item}
        ranges = {'speed': (0.25, 4), 'size': (16, 64), 'opacity': (0, 1),
                  'rotationDuration': (2, 30), 'offsetX': (-120, 120), 'offsetY': (-60, 160)}
        for key, bounds in ranges.items():
            with self.subTest(key=key):
                self.assertEqual((items[key]['min'], items[key]['max']), bounds)
                self.assertEqual(items[key]['height'], 100)
                self.assertEqual(items[key]['cellClass'], 'ICSliderCell')
        self.assertEqual(items['mode']['validValues'], [1])
        self.assertEqual(items['mode']['validTitles'], ['仅原生'])
        self.assertEqual(items['fitMode']['validValues'], [0, 1])
        for key, item in items.items():
            with self.subTest(key=key):
                self.assertEqual(item['get'], 'readPreferenceValue:')
                self.assertEqual(item['set'], 'setPreferenceValue:specifier:')

    def test_root_keeps_old_library_and_diagnostics_actions(self):
        actions = [item['action'] for item in COMPACT_PLIST['items'] if 'action' in item]
        self.assertEqual(actions, ['openLibrary', 'showRuntimeStatus'])
        self.assertEqual([i['action'] for i in ROOT_PLIST['items'] if 'action' in i], [])
        for action in ('openCompactVideoLibrary', 'openExpandedVideoLibrary',
                       'openSideVideoLibrary', 'chooseVideoBackgroundDirectory'):
            self.assertNotIn('- (void)' + action + ' {', PREFS)
        for action in actions:
            self.assertIn('- (void)' + action + ' {', PREFS)
        old = method(PREFS, '- (void)openLibrary')
        self.assertIn('library.expandedSelection = NO;', old)
        self.assertNotIn('= YES', old)

    def test_new_link_is_independent_and_does_not_reorder_old_actions(self):
        links = [item for item in ROOT_PLIST['items']
                 if item.get('detail') == 'ICExpandedListController']
        self.assertEqual(len(links), 1)
        self.assertEqual(links[0]['cell'], 'PSLinkCell')
        self.assertEqual(links[0]['label'], '展开波形独立设置')
        self.assertNotIn('key', links[0])
        self.assertNotIn('enabled', links[0])
        self.assertEqual([(item['label'], item['cell']) for item in COMPACT_PLIST['items']
                          if item.get('action') == 'openLibrary'], [('打开素材库', 'PSButtonCell')])
        self.assertNotIn('action', links[0])
        self.assertEqual(links[0]['ICHomeIcon'], 'Expanded')

    def test_subclass_and_bundle_include_only_one_new_controller(self):
        self.assertIn('ICExpandedListController : ICRootListController', EXPANDED_H)
        build = text('prefs/Makefile')
        self.assertEqual(build.count('ICExpandedListController.m'), 1)
        self.assertIn('ICRootListController.m', build)
        self.assertIn('ICLibraryController.m', build)
        self.assertNotIn('@implementation ICSliderCell', EXPANDED)
        self.assertNotIn('@implementation ICLibraryController', EXPANDED)

    def test_expanded_page_has_exact_flat_keys_and_no_mode(self):
        self.assertEqual(set(ITEMS), set(DEFAULTS) - {'expandedSelectedID'})
        self.assertNotIn('mode', ITEMS)
        self.assertNotIn('expandedMode', ITEMS)
        for item in PAGE['items']:
            self.assertNotIn('enabledKey', item)
            self.assertNotIn('dependsOn', item)
        self.assertNotRegex(EXPANDED, r'ICReadSettings\(\)\[@"enabled"\]')

    def test_expanded_page_defaults_match_contract(self):
        for key, item in ITEMS.items():
            with self.subTest(key=key):
                self.assertEqual(item['default'], DEFAULTS[key])
                if isinstance(DEFAULTS[key], bool):
                    self.assertIs(type(item['default']), bool)
                self.assertEqual(item['get'], 'readPreferenceValue:')
                self.assertEqual(item['set'], 'setPreferenceValue:specifier:')

    def test_controller_fallbacks_include_empty_selected_id(self):
        body = EXPANDED.split('static NSDictionary *ICExpandedPreferenceDefaults(void) {', 1)[1].split('\n}', 1)[0]
        entries = re.findall(r'@"(expanded\w+)":\s*(@NO|@YES|@""|@[0-9.]+)', body)
        parsed = {}
        for key, value in entries:
            parsed[key] = {'@NO': False, '@YES': True, '@""': ''}.get(value, value)
            if re.fullmatch(r'@[0-9.]+', value):
                parsed[key] = float(value[1:])
        self.assertEqual(parsed, DEFAULTS)

    def test_slider_bounds_defaults_and_safe_cell_reuse(self):
        sliders = {key: item for key, item in ITEMS.items() if item.get('cellClass') == 'ICSliderCell'}
        self.assertEqual(set(sliders), set(RANGES) - {'expandedFitMode'})
        for key, item in sliders.items():
            with self.subTest(key=key):
                self.assertEqual((item['min'], item['max']), RANGES[key])
                self.assertLessEqual(item['min'], item['default'])
                self.assertLessEqual(item['default'], item['max'])
                self.assertEqual(item['height'], 100)

    def test_fit_mode_is_integer_zero_or_one(self):
        self.assertIs(type(ITEMS['expandedFitMode']['default']), int)
        self.assertEqual(ITEMS['expandedFitMode']['validValues'], [0, 1])
        self.assertEqual(len(ITEMS['expandedFitMode']['validTitles']), 2)
        self.assertIn('if ([key isEqualToString:@"expandedFitMode"]) number = round(number);', EXPANDED)

    def test_controller_validates_every_numeric_bound(self):
        entries = re.findall(r'@"(expanded\w+)": @\[([^\]]+)\]', EXPANDED)
        parsed = {key: tuple(float(n) for n in re.findall(r'@\(?(-?[0-9.]+)\)?', value))
                  for key, value in entries}
        self.assertEqual(parsed, RANGES)
        setter = method(EXPANDED, '- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier')
        for token in ('if (!isfinite(number)) return;', 'fmin(', 'fmax(', 'round(number)'):
            self.assertIn(token, setter)

    def test_expanded_read_write_allowlist_never_maps_to_compact(self):
        reader = method(EXPANDED, '- (id)readPreferenceValue:(PSSpecifier *)specifier')
        setter = method(EXPANDED, '- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier')
        self.assertIn('ICExpandedPreferenceDefaults()[key]', reader)
        self.assertIn('if (!fallback) return nil;', reader)
        self.assertIn('ICReadSettings()[key] ?: fallback', reader)
        self.assertIn('!ICExpandedPreferenceDefaults()[key]', setter)
        self.assertIn('[super setPreferenceValue:value specifier:specifier];', setter)
        self.assertNotIn('setProperty:', setter)
        self.assertNotIn('ICExpandedDisplaySettings', setter)
        parent = method(PREFS, '- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier')
        self.assertIn('ICWriteSettings(@{key:value}, &error)', parent)
        self.assertNotRegex(EXPANDED, r'@(\"enabled\"|\"selectedID\"|\"mode\")\s*:')

    def test_parent_lifecycle_refresh_and_dynamic_slider_height_are_inherited(self):
        lifecycle = method(EXPANDED, '- (void)viewDidLoad')
        self.assertIn('[super viewDidLoad];', lifecycle)
        self.assertIn('self.title = @"展开态独立设置";', lifecycle)
        specifiers = method(EXPANDED, '- (NSMutableArray *)specifiers')
        self.assertIn('loadSpecifiersFromPlistName:@"Expanded" target:self', specifiers)
        self.assertIn('return [super specifiers];', specifiers)
        self.assertNotIn('- (void)refreshPreferences', EXPANDED)
        self.assertNotIn('- (void)viewWillAppear:', EXPANDED)
        for token in ('ICInstallPreferencesObserver()', 'ICPrefsLibraryDidChangeNotification',
                      'UIContentSizeCategoryDidChangeNotification', '[self reloadSpecifiers]'):
            self.assertIn(token, PREFS)

    def test_pslistcontroller_does_not_regress_to_tableview_getter(self):
        for source in (PREFS, EXPANDED):
            self.assertNotRegex(source, r'self\s*\.\s*tableView\b|\[\s*self\s+tableView\s*\]')
        self.assertIn('object_isClass(cellClass)', PREFS)
        self.assertIn('isKindOfClass:NSString.class', PREFS)
        self.assertIn('cellClass == ICSliderCell.class', PREFS)
        self.assertIn('((UISlider *)view).tracking', PREFS)

    def test_expanded_slider_units_and_steps_keep_compact_support(self):
        for key in ('speed', 'expandedSpeed', 'opacity', 'expandedOpacity'):
            self.assertGreaterEqual(PREFS.count('[key isEqualToString:@"' + key + '"]'), 2)
        self.assertIn('double step = speed ? 0.05 : (opacity ? 0.01 : 1.0);', PREFS)
        self.assertIn('@"%.2f×"', PREFS)
        self.assertIn('@"%.0f%%"', PREFS)
        self.assertIn('@"expandedRotationDuration"', PREFS)
        self.assertIn('@"%.0f 秒"', PREFS)
        self.assertIn('if (!slider.tracking) [self commit:slider];', PREFS)

    def test_expanded_library_entry_is_explicitly_scoped(self):
        self.assertEqual([x['action'] for x in PAGE['items'] if 'action' in x],
                         ['openLibrary', 'showExpandedRuntimeStatus'])
        opener = method(EXPANDED, '- (void)openLibrary')
        self.assertIn('library.expandedSelection = YES;', opener)
        self.assertIn('pushViewController:library', opener)
        self.assertIn('展开态素材库', str(PAGE))
        self.assertIn('当前小岛', str(PAGE))

    def test_public_selection_scope_defaults_to_compact(self):
        self.assertIn('@property(nonatomic) BOOL expandedSelection;', LIB_H)
        self.assertIn('Defaults to NO', LIB_H)
        self.assertIn('@synthesize expandedSelection = _expandedSelection;', LIST)
        self.assertNotIn('_expandedSelection = YES', LIST)

    def test_one_scope_helper_maps_exactly_two_selection_keys(self):
        helper = LIB.split('static NSString *ICSelectionKey(BOOL expandedSelection) {', 1)[1].split('\n}', 1)[0]
        self.assertEqual(re.findall(r'@"([A-Za-z]+)"', helper), ['expandedSelectedID', 'selectedID'])
        self.assertIn('return expandedSelection ?', helper)

    def test_list_scope_switch_clears_stale_checks_and_invalidates_generation(self):
        switch = method(LIST, '- (void)setExpandedSelection:(BOOL)expandedSelection')
        self.assertIn('self.generation++;', switch)
        self.assertIn('self.selectedID = nil;', switch)
        self.assertIn('[self.tableView reloadData];', switch)
        self.assertIn('[self refreshLibrary];', switch)

    def test_list_and_detail_capture_scope_before_background_work(self):
        for source, signature in ((LIST, '- (void)refreshLibrary'), (DETAIL, '- (void)refreshAsset')):
            with self.subTest(method=signature):
                body = method(source, signature)
                before, worker = body.split('dispatch_async(ICLibraryQueue(), ^{', 1)
                self.assertIn('BOOL expandedSelection = self.expandedSelection;', before)
                self.assertIn('NSString *selectionKey = ICSelectionKey(expandedSelection);', before)
                background, main = worker.split('dispatch_async(dispatch_get_main_queue(), ^{', 1)
                self.assertNotIn('self.expandedSelection', background)
                self.assertIn('generation != self.generation || expandedSelection != self.expandedSelection', main)
                self.assertIn('self.selectedID = selectedID;', main)

    def test_list_reads_captured_selection_key(self):
        body = method(LIST, '- (void)refreshLibrary')
        self.assertIn('NSDictionary *settings = ICReadSettings();', body)
        self.assertIn('NSString *selectedID = expandedSelection ? ICSelectedExpandedAsset()[@"id"] : settings[selectionKey];', body)
        self.assertNotIn('ICReadSettings()[@"selectedID"]', body)

    def test_detail_scope_is_immutable_and_passed_from_list(self):
        selection = method(LIST, '- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath')
        self.assertIn('[self showActionsForAsset:self.assets[(NSUInteger)indexPath.row]]', selection)
        detail = method(LIST, '- (void)openAssetManager:(NSDictionary *)asset rename:(BOOL)rename deleting:(BOOL)deleting')
        self.assertIn('initWithAsset:asset expandedSelection:self.expandedSelection', detail)
        self.assertIn('@property(nonatomic, readonly) BOOL expandedSelection;', LIST)
        self.assertIn('_expandedSelection = expandedSelection;', DETAIL)
        self.assertNotIn('setExpandedSelection:', DETAIL)

    def test_expanded_preview_uses_canonical_projection_of_captured_scope(self):
        preview = method(DETAIL, '- (void)refreshAsset')
        self.assertIn('NSDictionary *all = ICReadSettings();', preview)
        self.assertIn('expandedSelection ? ICExpandedDisplaySettings(all) : all', preview)
        self.assertIn('NSString *selectedID = expandedSelection ? ICSelectedExpandedAsset()[@"id"] : all[selectionKey];', preview)
        for key in ('speed', 'fitMode', 'rotateArtwork', 'rotationDuration'):
            self.assertIn('settings[@"' + key + '"]', preview)
        self.assertIn('if (expandedSelection) {', preview)
        self.assertNotIn('ICSelectedAsset()', preview)
        self.assertNotIn('ICExpandedDisplaySettings(all) ?: all', preview)
        # SelectedExpandedAsset validates only the scoped checkmark; the preview
        # must still load the tapped asset, never switch to a compact selection.
        self.assertIn('[self.mediaView loadAsset:found];', preview)
        self.assertNotRegex(preview, r'loadAsset:\s*ICSelected(?:Expanded)?Asset\(')

    def test_selection_snapshots_one_write_key_before_async_change(self):
        selection = method(DETAIL, '- (void)selectAsset')
        before, worker = selection.split('[self performChange:^BOOL(NSError **error) {', 1)
        self.assertIn('BOOL expandedSelection = self.expandedSelection;', before)
        self.assertIn('NSString *selectionKey = ICSelectionKey(expandedSelection);', before)
        self.assertIn('ICWriteSettings(@{selectionKey:assetID}, error)', worker)
        self.assertNotIn('self.expandedSelection', worker)
        self.assertEqual(worker.count('ICWriteSettings('), 1)
        self.assertNotIn('@"enabled"', worker)
        self.assertNotIn('@"expandedEnabled"', worker)
        self.assertIn('? @"" : self.asset[@"id"]', before)

    def test_scope_key_contract_model_keeps_other_selection_and_disabled_switches(self):
        helper = LIB.split('static NSString *ICSelectionKey(BOOL expandedSelection) {', 1)[1].split('\n}', 1)[0]
        expanded_key, compact_key = re.findall(r'@"([A-Za-z]+)"', helper)
        for expanded in (False, True):
            for value in ('new-asset', ''):
                with self.subTest(expanded=expanded, value=value):
                    all_settings = {'selectedID': 'compact-old', 'expandedSelectedID': 'expanded-old',
                                    'enabled': False, 'expandedEnabled': False, 'speed': 2, 'expandedSpeed': 0.5}
                    key = expanded_key if expanded else compact_key
                    before = dict(all_settings)
                    all_settings.update({key: value})
                    self.assertEqual(all_settings[key], value)
                    for other in set(before) - {key}:
                        self.assertEqual(all_settings[other], before[other])

    def test_scope_specific_titles_footers_and_selection_labels_exist(self):
        for title in ('展开态素材库', '当前小岛素材库', '展开态素材预览', '当前小岛素材预览'):
            self.assertIn(title, LIB)
        self.assertIn('ICScopeName(self.expandedSelection)', LIST)
        self.assertIn('只修改本页选用项，不改变其他范围或开关', LIST)
        self.assertIn('选用只改变展开态素材，不影响当前小岛', DETAIL)
        self.assertIn('选用只改变当前小岛素材，不影响展开态', DETAIL)
        self.assertIn('ICScopeName(self.expandedSelection)', DETAIL)
        self.assertIn('@"设为%@素材"', DETAIL)

    def test_import_preserves_shared_flow_and_snapshots_result_scope(self):
        start = method(LIST, '- (void)beginImport:(NSArray *)items fromFiles:(BOOL)fromFiles')
        finish = method(LIST, '- (void)finishImport')
        self.assertIn('self.importExpandedSelection = self.expandedSelection;', start)
        self.assertIn('ICScopeName(self.importExpandedSelection)', finish)
        self.assertNotIn('ICWriteSettings(', start + finish)
        self.assertEqual(LIB.count('ICWriteSettings('), 2)
        self.assertIn('ICImportAsset(file, displayName, &error)', LIST)
        self.assertIn('ICStageProvider(item, staged)', LIST)
        self.assertIn('ICStageProviderURL(readingURL, UTTypeData.identifier, &copyError)', LIST)

    def test_shared_delete_and_rename_are_not_reimplemented_in_ui(self):
        deletion = method(DETAIL, '- (void)deleteAsset')
        rename = method(DETAIL, '- (void)renameAsset')
        self.assertIn('ICDeleteAssetWithCleanup(assetID, ^BOOL(NSError **cleanupError)', deletion)
        self.assertIn('ICClearDecorationSelectionsMatchingAsset(assetID, cleanupError)', deletion)
        self.assertNotIn('ICWriteSettings', deletion)
        self.assertIn('ICRenameAsset(assetID, name, error)', rename)
        self.assertIn('删除会清空引用此素材的选用项，不改变开关或其他参数', deletion)
        self.assertIn('仅展开态选用；不影响当前小岛。删除会清空素材引用，开关与参数不变。', str(PAGE))
        self.assertNotIn('不改任一处选用项或开关', LIB + str(PAGE))
        self.assertEqual(LIB.count('ICWriteSettings('), 2)
        for source in (LIB, EXPANDED):
            self.assertNotIn('NSUserDefaults', source)
            self.assertNotIn('CFPreferencesSet', source)

    def test_shared_api_is_imported_not_locally_redeclared_or_reimplemented(self):
        self.assertIn('#import "../Shared/ICShared.h"', LIB)
        self.assertNotRegex(LIB, r'(?:extern|FOUNDATION_EXPORT)\s+.*ICExpandedDisplaySettings')
        self.assertNotRegex(LIB, r'ICExpandedDisplaySettings\([^)]*\)\s*\{')

    def test_expanded_diagnostics_action_is_separate_from_compact(self):
        self.assertIn('- (void)showExpandedRuntimeStatus;', EXPANDED_H)
        self.assertIn('- (void)showExpandedRuntimeStatus {', EXPANDED)
        self.assertIn('@"expanded-runtime-status.plist"', EXPANDED)
        self.assertNotIn('expanded-runtime-status.plist', PREFS)
        self.assertNotIn('- (void)showRuntimeStatus', EXPANDED)
        self.assertIn('@"runtime-status.plist"', PREFS)

    def test_expanded_diagnostics_file_is_descriptor_bounded_regular_plist_dictionary(self):
        status = method(EXPANDED, '- (void)showExpandedRuntimeStatus')
        reader = EXPANDED.split('static ssize_t ICReadExpandedStatusBytes(', 1)[1].split('\n}', 1)[0]
        self.assertIn('ICExpandedStatusLimit = 16384', EXPANDED)
        for token in ('open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)',
                      'fstat(fd, &st)', '!S_ISREG(st.st_mode)', 'st.st_size <= 0',
                      'st.st_size > ICExpandedStatusLimit', 'while (total < capacity)',
                      'read(fd, bytes + total, capacity - total)', 'errno == EINTR',
                      'total <= ICExpandedStatusLimit', 'close(fd)'):
            self.assertIn(token, reader)
        self.assertLess(reader.index('open('), reader.index('fstat('))
        self.assertLess(reader.index('fstat('), reader.index('read('))
        self.assertIn('ICRootDirectory()', status)
        for name in ('expanded-runtime-status.plist', 'runtime-status.plist'):
            self.assertIn('ICExpandedReadStatusAt([source stringByAppendingPathComponent:@"'+name+'"]);', status)
        wrapper = EXPANDED.split('static NSDictionary *ICExpandedReadStatusAt(', 1)[1].split('\n}', 1)[0]
        for token in ('uint8_t bytes[ICExpandedStatusLimit + 1]',
                      'ICReadExpandedStatusBytes(path.fileSystemRepresentation,bytes,sizeof(bytes))',
                      'NSPropertyListSerialization propertyListWithData:data',
                      'return ICExpandedSafeStatus(parsed);'):
            self.assertIn(token, wrapper)
        self.assertNotIn('lstat(', EXPANDED)
        self.assertNotIn('dataWithContentsOfFile:', EXPANDED)
        self.assertNotIn('/var/jb', status)

    def test_expanded_diagnostics_whitelists_scalars_and_excludes_private_fields(self):
        safe = EXPANDED.split('static NSDictionary *ICExpandedSafeStatus(id parsed) {', 1)[1].split('\n}', 1)[0]
        self.assertIn('[parsed isKindOfClass:NSDictionary.class]', safe)
        self.assertIn('[value isKindOfClass:NSString.class]', safe)
        self.assertIn('[value length] <= 128', safe)
        self.assertIn('rangeOfCharacterFromSet:invalid', safe)
        self.assertIn('[value isKindOfClass:NSNumber.class]', safe)
        self.assertIn('ICWScalarValid(key.UTF8String,number)', safe)
        self.assertIn('return safe.count ? [safe copy] : nil;', safe)
        characters = dict(re.findall(r'@"(\w+)": @"([^"]*)"', safe))
        self.assertEqual(set(characters), {'version', 'reason', 'targetClass', 'containerBounds',
                                           'bridgeReadState', 'requestStage'})
        numeric = safe.split('for (NSString *key in @[', 1)[1].split(']) {', 1)[0]
        self.assertEqual(set(re.findall(r'@"(\w+)"', numeric)),
                         {'diagnosticSchema', 'timestamp', 'enabled', 'assetSelected', 'playbackAllowed',
                          'locked', 'hostCount', 'ready', 'hidden', 'outputVisible', 'bridgeFresh', 'rootHook', 'waveHook',
                          'bridgeAwaitingAck', 'bridgeAckRequired', 'requestPersisted', 'requestNotified',
                          'subtreeSampleTimestamp', 'subtreeViews', 'subtreeLayers', 'subtreeDepth', 'subtreeFlags'})
        for key, allowed in characters.items():
            with self.subTest(key=key):
                self.assertNotIn('/', allowed)
                self.assertNotIn('\\', allowed)
                self.assertNotIn('\n', allowed)
        # Source-derived whitelist model: metadata/nested paths cannot be copied.
        raw = {'version': '0.1.0-beta.9', 'reason': 'native-ready', 'songTitle': '私有曲名',
               'bridgeReadState': 'ack-missing', 'requestStage': 'open-root',
               'path': '/private/var/mobile/secret', 'asset': {'filename': 'private.png'},
               'targetClass': '/private/injected', 'containerBounds': '私有曲名'}
        filtered = {key: value for key, value in raw.items() if key in characters and
                    isinstance(value, str) and 0 < len(value) <= 128 and set(value) <= set(characters[key])}
        self.assertEqual(filtered, {'version': '0.1.0-beta.9', 'reason': 'native-ready',
                                    'bridgeReadState': 'ack-missing', 'requestStage': 'open-root'})

    def test_subtree_status_values_are_closed_and_bounded(self):
        good = {'subtreeResult': 'layer-outside', 'subtreeSampleTimestamp': 1797083882.5,
                'subtreeViews': 64, 'subtreeLayers': 96, 'subtreeDepth': 8, 'subtreeFlags': 2047}
        model = PrefsStatusModel()
        self.assertEqual(model.filter(good), good)
        for result in ('arbitrary-class', '/private/path', 'outside', None, 1):
            self.assertNotIn('subtreeResult',model.filter({'subtreeResult':result}))
        for key, invalid in {
            'subtreeSampleTimestamp': (0, -1, math.nan, math.inf, (1 << 32)),
            'subtreeViews': (-1, 65, 1.5, math.nan),
            'subtreeLayers': (-1, 97, 1.5, math.inf),
            'subtreeDepth': (-1, 9, 2.5, math.nan),
            'subtreeFlags': (-1, 2048, 1.5, math.inf),
        }.items():
            for value in invalid:
                with self.subTest(key=key,value=value):
                    self.assertNotIn(key,model.filter({key:value}))

    def test_schema3_preferences_exact_closed_tables_and_type_guarded_copy(self):
        safe = safe_status_source()
        entries = category_entries(safe)
        self.assertCountEqual([key for key, _ in entries], SCHEMA3_CATEGORIES)
        for key, values in entries:
            with self.subTest(field=key):
                self.assertCountEqual(values, SCHEMA3_CATEGORIES[key])
        category_copy = re.search(r'\[categories enumerateKeysAndObjectsUsingBlock:'
                                  r'\^\(NSString \*key, NSArray \*allowed, BOOL \*stop\)\s*\{'
                                  r'([\s\S]*?)\}\];', safe)
        self.assertIsNotNone(category_copy, 'Only string members may reach UI/clipboard')
        self.assertEqual(re.sub(r'\s+', '', category_copy[1]),
                         '(void)stop;idvalue=raw[key];'
                         'if([valueisKindOfClass:NSString.class]&&[allowedcontainsObject:value])safe[key]=value;')
        self.assertEqual(len(re.findall(r'safe\[key\]\s*=\s*value;', safe)), 3)
        self.assertEqual(re.findall(r'safe\[@"([^"]+)"\]\s*=\s*subtreeResult;', safe), ['subtreeResult'])
        self.assertNotRegex(safe, r'addEntriesFromDictionary|raw\.allKeys|'
                                  r'\[raw (?:mutableCopy|copy)\]|return raw|strerror|'
                                  r'for\s*\([^)]*\bin\s+raw\b|description\]|stringValue\]')
        self.assertLess(safe.index('[allowed containsObject:value]'), safe.index('return safe.count'))
        model = PrefsStatusModel()
        self.assertTrue(set(model.categories).isdisjoint(model.characters))
        self.assertTrue(set(model.categories).isdisjoint(model.numbers))

    def test_expanded_diagnostics_prints_and_copies_only_safe_json_with_bridge_hint(self):
        status = method(EXPANDED, '- (void)showExpandedRuntimeStatus')
        self.assertIn('[NSJSONSerialization isValidJSONObject:report]', status)
        self.assertIn('dataWithJSONObject:report options:NSJSONWritingPrettyPrinted', status)
        self.assertNotIn('dataWithJSONObject:parsed', status)
        self.assertIn('message:message', status)
        self.assertIn('@"复制展开态诊断"', status)
        self.assertIn('UIPasteboard.generalPasteboard.string = diagnostics;', status)
        self.assertIn('当前展开宿主版本未确认', status)
        self.assertIn('源设置与宿主已采用状态分开记录', status)
        for key in ('sourceConfiguration','liveDiagnosticHints','lastRelayedExpandedFile','lastCompactFile'):
            self.assertIn('@"'+key+'"', status)
        self.assertIn('ICReadSettings()', status)
        self.assertIn('if (diagnostics.length)', status)
        self.assertNotIn('ICWriteSettings', status)


    def test_live_hints_are_independent_unverified_and_never_authorization(self):
        hint = EXPANDED.split('static NSDictionary *ICExpandedHint(',1)[1].split('\n}',1)[0]
        for token in ('notify_register_check','notify_get_state','notify_cancel','ICDValid(packet,kind)',
                      'ICDFresh(packet,kind','recent-unverified-hint','stale-or-future-hint',
                      '@"identityAuthenticated":@NO','none-read-only-capabilities',
                      '@"adoptedEnabled"','@"adoptedAsset"'):
            self.assertIn(token,hint)
        self.assertNotIn('ICReadSettings',hint)
        for kind in range(4):
            self.assertIn(f'ICExpandedHint({kind},now)',EXPANDED)

    def test_file_evidence_always_denies_current_process_identity_claim(self):
        evidence = EXPANDED.split('static NSDictionary *ICExpandedFileEvidence(', 1)[1].split('\n}', 1)[0]
        # Exact scalar definitions prevent version matching from becoming an
        # age/identity gate. Both booleans must be recorded independently.
        self.assertIn('BOOL recent = stamp > 0 && isfinite(age) && age >= 0 && age <= 10;', evidence)
        self.assertIn('BOOL same = [status[@"version"] isEqualToString:reporter];', evidence)
        for token in ('@"state":recent ? @"recent-file-snapshot-not-live" : @"old-or-future-file-snapshot"',
                      '@"freshFileSnapshot":@(recent)', '@"matchesCompiledReporterVersion":@(same)',
                      '@"ageSeconds":@(isfinite(age) ? age : -1)', '@"snapshot":status',
                      'no-readable-record', '@"currentProcessVersionConfirmed":@NO'):
            self.assertIn(token, evidence)
        self.assertEqual(evidence.count('@"currentProcessVersionConfirmed":@NO'), 2)
        self.assertNotRegex(evidence, r'@YES|ICWriteSettings|notify_|NSBundle|IC_BUILD_NUMBER')
        self.assertNotIn('old-or-version-different-record', evidence)


class ReporterLayerContracts(unittest.TestCase):
    """Closed source contracts, not execution of Foundation/NSBundle/clipboard."""

    def test_schema2_exact_top_level_layer_inventory(self):
        status = method(EXPANDED, '- (void)showExpandedRuntimeStatus')
        report = objc_dictionary(status, 'NSDictionary *report =')
        self.assertEqual(set(report), set('''reportSchema generatedAt reporter
            loadedPreferencesBundleMetadata diskPreferencesBundleMetadata diskPackage
            sourceConfiguration liveDiagnosticHints lastRelayedExpandedFile
            lastCompactFile limits'''.split()))
        self.assertEqual(report['reportSchema'], '@2')
        self.assertEqual(report['generatedAt'], '@(now)')
        self.assertEqual(objc_dictionary(report['reporter'], '@{'),
                         {'compiledVersion': 'reporter', 'compiledBuild': '@(IC_BUILD_NUMBER)'})
        self.assertIn('NSString *reporter = @IC_BUILD_VERSION;', status)
        self.assertEqual(report['diskPreferencesBundleMetadata'], 'diskMetadata')
        self.assertEqual(report['lastRelayedExpandedFile'], 'ICExpandedFileEvidence(lastExpanded,now,reporter)')
        self.assertEqual(report['lastCompactFile'], 'ICExpandedFileEvidence(lastCompact,now,reporter)')
        self.assertNotIn('installedPreferencesVersion', status)

    def test_loaded_bundle_metadata_is_explicitly_cache_possible_not_compiled_identity(self):
        status = method(EXPANDED, '- (void)showExpandedRuntimeStatus')
        report = objc_dictionary(status, 'NSDictionary *report =')
        self.assertEqual(objc_dictionary(report['loadedPreferencesBundleMetadata'], '@{'),
                         {'source': '@"NSBundle-metadata-cache-possible"',
                          'version': 'bundleVersion', 'build': 'bundleBuild'})
        for token in ('[NSBundle bundleForClass:ICExpandedListController.class]',
                      'ICExpandedBoundedVersion([reporterBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]) ?: @"unknown"',
                      'ICExpandedBoundedVersion([reporterBundle objectForInfoDictionaryKey:@"CFBundleVersion"]) ?: @"unknown"',
                      'ICExpandedDiskBundleMetadata(reporterBundle)'):
            self.assertIn(token, status)
        self.assertNotRegex(status, r'reporter\s*=\s*bundleVersion|@"(?:identityAuthenticated|currentProcessVersionConfirmed)":@YES')

    def test_disk_metadata_reads_info_directly_through_same_bounded_descriptor(self):
        disk = EXPANDED.split('static NSDictionary *ICExpandedDiskBundleMetadata(', 1)[1].split('\n}', 1)[0]
        for token in ('[bundle.bundlePath stringByAppendingPathComponent:@"Info.plist"]',
                      'uint8_t bytes[ICExpandedStatusLimit + 1]',
                      'ICReadExpandedStatusBytes(path.fileSystemRepresentation,', 'bytes, sizeof(bytes))',
                      'NSPropertyListSerialization propertyListWithData:',
                      '[NSData dataWithBytes:bytes length:(NSUInteger)count]',
                      '[parsed isKindOfClass:NSDictionary.class]'):
            self.assertIn(token, disk)
        self.assertLess(disk.index('ICReadExpandedStatusBytes'), disk.index('propertyListWithData:'))
        self.assertNotRegex(disk, r'objectForInfoDictionaryKey|\.infoDictionary|dataWithContentsOfFile|'
                                r'NSBundle bundleWithPath|CFBundleExecutable|executablePath|dlopen|SecCode|'
                                r'ICExpandedSafeStatus|ICReadSettings|ICWriteSettings|notify_')
        initial = objc_dictionary(disk, 'NSMutableDictionary *result =')
        self.assertEqual(initial, {'state': '@"unreadable-or-invalid"',
                                  'source': '@"direct-bounded-Info.plist-read"',
                                  'packagePayloadVerified': '@NO'})
        self.assertEqual(re.findall(r'result\[@"(\w+)"\]\s*=', disk), ['state', 'version', 'build'])
        self.assertIn('result[@"state"] = @"read-metadata-not-executable";', disk)
        self.assertNotIn('@YES', disk)

    def test_disk_metadata_validates_both_bounded_version_strings_before_publishing(self):
        disk = EXPANDED.split('static NSDictionary *ICExpandedDiskBundleMetadata(', 1)[1].split('\n}', 1)[0]
        for token in ('for (NSString *key in @[@"CFBundleShortVersionString", @"CFBundleVersion"])',
                      'if (!ICExpandedBoundedVersion(parsed[key])) return result;',
                      'result[@"version"] = parsed[@"CFBundleShortVersionString"];',
                      'result[@"build"] = parsed[@"CFBundleVersion"];', 'return [result copy];'):
            self.assertIn(token, disk)
        self.assertLess(disk.index('return result;', disk.index('for (NSString')), disk.index('result[@"version"]'))
        self.assertNotRegex(disk, r'parsed\.(?:allKeys|allValues)|addEntriesFromDictionary|return parsed|description\]')

    def test_version_metadata_shared_validator_type_length_alphabet_boundaries(self):
        # Source-linked model, not Objective-C/Foundation execution.
        validator = EXPANDED.split('static NSString *ICExpandedBoundedVersion(', 1)[1].split('\n}', 1)[0]
        for token in ('![value isKindOfClass:NSString.class]', '![value length]',
                      '[value length] > 64', 'return nil;',
                      '[value rangeOfCharacterFromSet:invalid].location == NSNotFound ? value : nil'):
            self.assertIn(token, validator)
        alphabet = re.search(r'@"([a-zA-Z0-9._-]+)"', validator).group(1)
        self.assertEqual(alphabet, 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-')
        def project(value):
            return value if isinstance(value, str) and 0 < len(value) <= 64 and all(c in alphabet for c in value) else None
        for value in (None, 13, True, 1.5, [], ['beta13'], {}, {'version':'13'}, b'13', '',
                      'x'*65, '13\n', '/tmp/version', '版本13', '13 14'):
            with self.subTest(value=value):
                self.assertIsNone(project(value))
                self.assertEqual(project(value) or 'unknown', 'unknown')
        for value in ('0.1.0-beta.13', '13', 'x'*64, 'A_b-1.2'):
            with self.subTest(value=value): self.assertEqual(project(value), value)
        self.assertNotRegex(validator, r'description|stringValue|doubleValue|NSLog|notify_')

    def test_source_configuration_hints_and_disk_package_never_imply_adoption(self):
        status = method(EXPANDED, '- (void)showExpandedRuntimeStatus')
        report = objc_dictionary(status, 'NSDictionary *report =')
        self.assertEqual(objc_dictionary(report['diskPackage'], '@{'),
                         {'state': '@"not-inspected-by-reporter"', 'packagePayloadVerified': '@NO'})
        self.assertEqual(objc_dictionary(report['sourceConfiguration'], '@{'),
                         {'expandedEnabled': '@([settings[@"expandedEnabled"] boolValue])',
                          'expandedSelectionPresent': '@([settings[@"expandedSelectedID"] length] > 0)'})
        self.assertEqual(objc_dictionary(report['liveDiagnosticHints'], '@{'),
                         {'request': 'request', 'read': 'read', 'health': 'health',
                          'hostCapabilities': 'capability', 'ownCacheInitialization': 'ownCacheInitialization'})
        for kind in range(5):
            self.assertIn(f'ICExpandedHint({kind},now)', status)
        self.assertNotRegex(status, r'ICWriteSettings|ICExpandedReadMirror|ICExpandedRequestMirror|'
                                   r'notify_(?:post|set_state)|requestID|assetID|songTitle|executablePath')

    def test_report_limits_and_ui_explain_evidence_without_authentication(self):
        status = method(EXPANDED, '- (void)showExpandedRuntimeStatus')
        report = objc_dictionary(status, 'NSDictionary *report =')
        # Inspect the actual limits field and message; do not invent sourceUI.
        for token in ('Notify hints are unauthenticated and sampled separately',
                      'files are snapshots, not current process identity',
                      'No diagnostic grants display permission',
                      'initialization timestamps describe attempts, not heartbeats'):
            self.assertIn(token, report['limits'])
        for token in ('报告器编译版本', '可能缓存', '不是可执行文件认证', '当前展开宿主版本未确认',
                      '源设置与宿主已采用状态分开记录', '版本与新鲜度分开', '任何诊断都不授予显示权限'):
            self.assertIn(token, status)
        self.assertIn('reporter,bundleVersion,diskMetadata[@"version"] ?: diskMetadata[@"state"]', status)


class Schema3PreferencesBehavior(unittest.TestCase):
    """Independent expected vocabularies against the prefs source-derived model."""

    def setUp(self):
        self.model = PrefsStatusModel()

    def test_all_62_field_category_pairs_survive_ui_projection(self):
        self.assertEqual(self.model.categories, SCHEMA3_CATEGORIES)
        self.assertEqual(sum(map(len, self.model.categories.values())), 62)
        for key, allowed in SCHEMA3_CATEGORIES.items():
            for value in allowed:
                with self.subTest(field=key, value=value):
                    self.assertEqual(self.model.filter({key: value}), {key: value})

    def test_schema3_rejects_paths_uuids_raw_errno_error_text_and_nonstrings(self):
        invalid = ['/private/var/mobile/secret', '/var/mobile/Containers/Data/Application/'
                   'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA', '../Library/Caches', 'Library/Caches',
                   'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA', '13', 'errno=13', 'EACCES',
                   'Permission denied', 'Operation not permitted', 'container-permission',
                   '', 'ready\n', '\x00ready', 'READY', None, True, False, 0, 13, -1,
                   math.nan, math.inf, b'ready', [], ['ready'], {}, {'stage': 'ready'}]
        for key in SCHEMA3_CATEGORIES:
            for value in invalid:
                with self.subTest(field=key, value=value):
                    self.assertEqual(self.model.filter({key: value}), {})
        for raw in (None, [], 'ready', 3):
            self.assertEqual(self.model.filter(raw), {})

    def test_categories_are_field_specific_not_just_legal_characters(self):
        vocabulary = ROOT_STAGES | ROOT_ERRORS | READ_STAGES
        for key, allowed in SCHEMA3_CATEGORIES.items():
            for value in vocabulary - allowed:
                with self.subTest(field=key, value=value):
                    self.assertEqual(self.model.filter({key: value}), {})
            for value in allowed:
                for changed in (value.upper(), ' ' + value, value + ' ', value + '/secret'):
                    self.assertEqual(self.model.filter({key: changed}), {})
        self.assertEqual(self.model.filter({'readRootStage': 'path'}), {'readRootStage': 'path'})

    def test_polluted_status_retains_only_safe_diagnostics_without_ack_inference(self):
        good = {'diagnosticSchema': 3, 'version': '0.1.0-beta.10', 'requestRootStage': 'ready',
                'requestRootError': 'none', 'readStage': 'success', 'readRootStage': 'ready',
                'readRootError': 'none', 'bridgeReadState': 'ack-missing', 'requestStage': 'success',
                'requestPersisted': True, 'requestNotified': True, 'bridgeAwaitingAck': True,
                'bridgeAckRequired': True, 'bridgeFresh': False}
        private = {'path': '/private/secret', 'requestID': 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',
                   'errno': 13, 'errorText': 'Permission denied', 'songTitle': '私有曲名',
                   'asset': {'filename': 'private.png'}, 'rootStatus': {'readRootStage': 'ready'}}
        self.assertEqual(self.model.filter(dict(good, **private)), good)
        for key in SCHEMA3_CATEGORIES:
            damaged = dict(good, **private); damaged[key] = '/private/secret'
            self.assertEqual(self.model.filter(damaged), {k: v for k, v in good.items() if k != key})
        self.assertEqual(self.model.filter(private), {})

    def test_legacy_character_bounds_and_finite_numbers_still_apply(self):
        for key in self.model.characters:
            for value in ('', 'a' * 129, '/private/secret', 'ready\n', ['ready'], {}, None, 13):
                self.assertNotIn(key, self.model.filter({key: value}))
        for key in self.model.numbers:
            for value in (math.nan, math.inf, -math.inf, '3', [], {}, None):
                self.assertNotIn(key, self.model.filter({key: value}))
        self.assertEqual(self.model.filter({'diagnosticSchema': 2, 'requestPersisted': False}),
                         {'diagnosticSchema': 2, 'requestPersisted': False})


class ExpandedStatusReaderNativeTests(unittest.TestCase):
    """Execute the exact prefs POSIX reader, not a Python reimplementation."""
    optimization = '-O0'

    @classmethod
    def setUpClass(cls):
        compiler = shutil.which('clang') or shutil.which('cc')
        if not compiler:
            raise RuntimeError('A local C compiler is required for bounded-reader tests')
        cls.build = tempfile.TemporaryDirectory(prefix='ic-expanded-reader-')
        cls.addClassCleanup(cls.build.cleanup)
        directory = pathlib.Path(cls.build.name)
        reader = 'enum { ICExpandedStatusLimit = 16384 };' + EXPANDED.split(
            'enum { ICExpandedStatusLimit = 16384 };', 1)[1].split('// Only schema-defined', 1)[0]
        hooks = r'''
#include <sys/stat.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stddef.h>
static int interrupts, grow_file, fail_read;
static size_t chunk_size, calls;
static const char *current_path, *replacement;
static ssize_t hooked_read(int fd, void *bytes, size_t capacity) {
    ++calls;
    if (interrupts > 0) { --interrupts; errno = EINTR; return -1; }
    if (fail_read) { errno = EIO; return -1; }
    if (grow_file) {
        grow_file = 0;
        int output = open(current_path, O_WRONLY | O_CLOEXEC);
        if (output < 0) return -1;
        int result = ftruncate(output, 16385);
        close(output);
        if (result < 0) return -1;
    }
    if (replacement) {
        const char *target = replacement;
        replacement = NULL;
        if (unlink(current_path) < 0 || symlink(target, current_path) < 0) return -1;
    }
    if (chunk_size && capacity > chunk_size) capacity = chunk_size;
    return read(fd, bytes, capacity);
}
#define read hooked_read
'''
        wrapper = r'''
#undef read
void set_mode(int intr, size_t chunk, int grow, int fail, const char *target) {
    interrupts = intr; chunk_size = chunk; grow_file = grow;
    fail_read = fail; replacement = target; calls = 0;
}
ssize_t probe(const char *path, uint8_t *bytes, size_t capacity) {
    current_path = path;
    return ICReadExpandedStatusBytes(path, bytes, capacity);
}
size_t read_calls(void) { return calls; }
'''
        source, binary = directory / 'reader.c', directory / 'reader.so'
        source.write_text(hooks + reader + wrapper, encoding='utf-8')
        result = subprocess.run([compiler, '-std=c11', '-D_GNU_SOURCE', '-shared', '-fPIC',
                                 cls.optimization, '-Wall', '-Wextra', '-Werror', str(source), '-o', str(binary)],
                                capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError(result.stderr)
        cls.native = ctypes.CDLL(str(binary))
        cls.native.probe.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t]
        cls.native.probe.restype = ctypes.c_ssize_t
        cls.native.set_mode.argtypes = [ctypes.c_int, ctypes.c_size_t, ctypes.c_int,
                                       ctypes.c_int, ctypes.c_char_p]
        cls.native.set_mode.restype = None
        cls.native.read_calls.restype = ctypes.c_size_t

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix='ic-expanded-fixtures-')
        self.addCleanup(directory.cleanup)
        self.directory = pathlib.Path(directory.name)

    def probe(self, path, *, interrupts=0, chunk=0, grow=0, fail=0, replacement=None, capacity=16385):
        buffer = ctypes.create_string_buffer(16385)
        # Keep the encoded target alive while C holds its pointer for read().
        target = os.fsencode(replacement) if replacement else None
        self.native.set_mode(interrupts, chunk, grow, fail, target)
        count = self.native.probe(os.fsencode(path) if path is not None else None, buffer, capacity)
        return count, buffer.raw[:max(0, count)]

    def test_accepts_nonempty_regular_files_through_exact_16k_limit(self):
        path = self.directory / 'status.plist'
        for size in (1, 97, 16384):
            with self.subTest(size=size):
                payload = b'x' * size
                path.write_bytes(payload)
                self.assertEqual(self.probe(path), (size, payload))

    def test_rejects_missing_empty_oversize_directory_symlink_and_fifo(self):
        path = self.directory / 'status.plist'
        self.assertEqual(self.probe(path)[0], -1)
        for size in (0, 16385, 32768):
            with self.subTest(size=size):
                path.write_bytes(b'x' * size)
                self.assertEqual(self.probe(path)[0], -1)
        path.write_bytes(b'valid')
        link = self.directory / 'link.plist'
        link.symlink_to(path)
        fifo = self.directory / 'fifo.plist'
        os.mkfifo(fifo)
        for rejected in (self.directory, link, fifo):
            with self.subTest(path=rejected.name):
                self.assertEqual(self.probe(rejected)[0], -1)
                self.assertEqual(self.native.read_calls(), 0)

    def test_handles_short_reads_eintr_and_read_errors(self):
        path = self.directory / 'status.plist'
        payload = b'actual descriptor bytes'
        path.write_bytes(payload)
        self.assertEqual(self.probe(path, interrupts=2, chunk=3), (len(payload), payload))
        self.assertGreater(self.native.read_calls(), 3)
        self.assertEqual(self.probe(path, fail=1)[0], -1)
        self.assertEqual(self.probe(path), (len(payload), payload))

    def test_rejects_growth_after_fstat_with_one_byte_overrun_detection(self):
        path = self.directory / 'status.plist'
        path.write_bytes(b'initial')
        self.assertEqual(self.probe(path, grow=1)[0], -1)
        self.assertEqual(path.stat().st_size, 16385)
        self.assertEqual(self.native.read_calls(), 1)

    def test_path_replaced_by_symlink_after_fstat_still_reads_open_descriptor(self):
        path, target = self.directory / 'status.plist', self.directory / 'secret.plist'
        payload = b'original opened inode'
        path.write_bytes(payload)
        target.write_bytes(b'private replacement contents')
        self.assertEqual(self.probe(path, replacement=target), (len(payload), payload))
        self.assertTrue(path.is_symlink())
        self.assertEqual(self.probe(path)[0], -1)

    def test_rejects_invalid_capacity_and_null_path_before_reading(self):
        path = self.directory / 'status.plist'
        path.write_bytes(b'valid')
        for capacity in (0, 16384, 16386):
            self.assertEqual(self.probe(path, capacity=capacity)[0], -1)
            self.assertEqual(self.native.read_calls(), 0)
        self.assertEqual(self.probe(None)[0], -1)


class ExpandedStatusReaderOptimizedTests(ExpandedStatusReaderNativeTests):
    """The same descriptor/race fixtures execute against -O2 machine code."""
    optimization = '-O2'


class FileEvidenceScalarNativeTests(unittest.TestCase):
    """Only the verbatim pure-C age expression executes, never Objective-C."""

    def test_extracted_recent_scalar_independent_of_all_version_match_cases(self):
        compiler = shutil.which('cc') or shutil.which('clang')
        self.assertIsNotNone(compiler, 'A C compiler is required; never skip')
        evidence = EXPANDED.split('static NSDictionary *ICExpandedFileEvidence(', 1)[1].split('\n}', 1)[0]
        recent = re.search(r'BOOL recent = ([^;]+);', evidence)
        self.assertIsNotNone(recent)
        # 'same' remains a source-checked NSString comparison. Here it is an
        # independent input so C execution does not claim NSString semantics.
        body = '#include <math.h>\n#include <stdio.h>\n'
        body += 'static int fresh(double stamp,double now,int same) { (void)same;double age=now-stamp;return (' + recent[1] + '); }\n'
        body += r'''
int main(void) {
    const double stamps[] = {1000,1000,1000,1000,1000,0,-1,NAN,INFINITY,1000,1000,1000};
    const double times[] = {1000,1010,1010.00001,999.99999,INFINITY,0,0,1000,INFINITY,NAN,-INFINITY,1001};
    const int expected[] = {1,1,0,0,0,0,0,0,0,0,0,1};
    unsigned count=0;
    for (unsigned i=0;i<sizeof(expected)/sizeof(*expected);++i)
        for (int same=0;same<=1;++same) {
            if (fresh(stamps[i],times[i],same)!=expected[i]) return 1;
            ++count;
        }
    printf("file-age scalar checks=%u; version-match remains independent\n",count);
    return 0;
}
'''
        with tempfile.TemporaryDirectory(prefix='ic-file-age-') as directory:
            source = pathlib.Path(directory) / 'age.c'
            source.write_text(body)
            for optimization in ('-O0', '-O2'):
                with self.subTest(optimization=optimization):
                    binary = pathlib.Path(directory) / ('age' + optimization)
                    result = subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                                             optimization, str(source), '-o', str(binary), '-lm'],
                                            capture_output=True, text=True, timeout=60)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn('checks=24', result.stdout)
                    print('[' + optimization + '] ' + result.stdout.strip(), flush=True)


if __name__ == '__main__':
    unittest.main(verbosity=2)
