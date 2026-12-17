#!/usr/bin/env python3
"""Album-side schema/UI contracts and independent preference-flow models.

Run normally and with python3 -O. unittest assertions survive optimization.
Source assertions bind the model to generic normalization/partial-write macros;
this is NOT Foundation, UIKit, CFPreferences or album runtime execution.
"""
import itertools
import math
import pathlib
import plistlib
import re
import runpy
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCHEMA = (ROOT / 'Shared/ICDecorations.h').read_text()
SOURCE = (ROOT / 'Shared/ICDecorations.m').read_text()
PREFS = (ROOT / 'prefs/ICDecorationsListController.m').read_text()
FLOW = runpy.run_path(str(ROOT / 'scripts/test-decoration-preferences-flow.py'))
Flow, DEFAULTS, NUMBERS = (FLOW[name] for name in ('Flow', 'DEFAULTS', 'NUMBERS'))
SIDE_KEYS = {'albumSideScale', 'albumSideHideBackdrop'}
SCALES = ('albumLeftScale', 'albumRightScale', 'albumSideScale')
PAGES = {path.stem: plistlib.loads(path.read_bytes())
         for path in (ROOT / 'prefs/Resources').glob('*.plist')}


def normalize_model(raw):
    """Independent partial-dictionary numeric/bool model, not ObjC execution."""
    if not isinstance(raw, dict) or not set(raw).issubset(DEFAULTS):
        return None
    result = dict(DEFAULTS)
    for key, value in raw.items():
        if key in NUMBERS:
            if not isinstance(value, (int, float)) or not math.isfinite(value):
                return None
            _, low, high = NUMBERS[key]
            result[key] = min(high, max(low, value))
        elif key in FLOW['BOOLS']:
            if not isinstance(value, (int, float)) or value not in (0, 1):
                return None
            result[key] = bool(value)
        else:
            result[key] = value
    return result


class AlbumSideContracts(unittest.TestCase):
    def test_schema_defaults_and_existing_scales_remain_independent(self):
        for key in SCALES:
            self.assertEqual(re.findall(r'X\(' + key + r', ([^)]*)\)', SCHEMA),
                             ['1.0, 0.5, 1.5'])
        self.assertEqual(re.findall(r'X\(albumSideHideBackdrop, ([^)]*)\)', SCHEMA), ['NO'])
        self.assertEqual(len(DEFAULTS), 53)
        self.assertEqual(DEFAULTS['albumSideScale'], 1.0)
        self.assertIs(DEFAULTS['albumSideHideBackdrop'], False)

    def test_generic_normalization_and_patch_only_write_source_contract(self):
        normalizer = SOURCE.split('ICNormalizeDecorations(id input)', 1)[1].split(
            'BOOL ICDecorationsCanAccessSource', 1)[0]
        self.assertIn('NSMutableDictionary *result = [defaults mutableCopy]', normalizer)
        self.assertIn('id value = raw[@#key]', normalizer)
        self.assertIn('IC_DECORATION_NUMBER_FIELDS(IC_NORMAL_NUMBER)', normalizer)
        self.assertIn('IC_DECORATION_BOOL_FIELDS(IC_NORMAL_BOOL)', normalizer)
        self.assertIn('ICDecorationFinite([value doubleValue])', normalizer)
        self.assertIn('result[@#key] = @(ICDecorationBound([value doubleValue], low, high))', normalizer)
        write = SOURCE.split('BOOL ICWriteDecorations(', 1)[1]
        self.assertIn('for (NSString *key in patch) changes[key] = validated[key]', write)
        self.assertIn('[merged addEntriesFromDictionary:changes]', write)
        self.assertIn('CFPreferencesSetMultiple((__bridge CFDictionaryRef)changes, NULL', write)
        for key in SCALES:
            self.assertNotIn('@"' + key + '"', SOURCE + PREFS)
        setter = FLOW['method']('void)setPreferenceValue:')
        self.assertIn('ICNormalizeDecorations(@{key:value})', setter)
        self.assertIn('self.pendingDecorationPatch[key] = normalizedValue', setter)

    def test_slider_reuses_existing_cell_domain_accessor_and_factor_format(self):
        items = {item['key']: item for item in PAGES['AlbumStyle']['items'] if 'key' in item}
        side = items['albumSideScale']
        self.assertEqual(side['label'], '右侧副岛专辑缩放')
        for prop in ('cell', 'cellClass', 'height', 'defaults', 'get', 'set', 'default', 'min', 'max'):
            self.assertEqual(side[prop], items['albumRightScale'][prop], prop)
        self.assertEqual((side['default'], side['min'], side['max']), (1.0, .5, 1.5))
        self.assertEqual(side['cellClass'], 'ICDecorationSliderCell')
        self.assertEqual(side['defaults'], 'com.jsxl.islandcanvas.decorations')
        self.assertEqual(side['get'], 'readPreferenceValue:')
        self.assertEqual(side['set'], 'setPreferenceValue:specifier:')
        footer = ' '.join(i.get('footerText', '') for i in PAGES['AlbumStyle']['items'])
        self.assertIn('100%为1.00', footer)
        self.assertIn('不改变主岛左右缩放', footer)
        self.assertIn('round(slider.value * 100.0) / 100.0', FLOW['method']('void)commit:'))

    def test_side_keys_only_on_album_page_and_hide_switch_preserved(self):
        for key in SIDE_KEYS:
            owners = [name for name, page in PAGES.items() for item in page.get('items', [])
                      if item.get('key') == key]
            self.assertEqual(owners, ['AlbumStyle'], key)
        switch = next(i for i in PAGES['AlbumStyle']['items'] if i.get('key') == 'albumSideHideBackdrop')
        self.assertEqual(switch['cell'], 'PSSwitchCell')
        self.assertIs(switch['default'], False)
        for prop, value in (('defaults', 'com.jsxl.islandcanvas.decorations'),
                            ('get', 'readPreferenceValue:'), ('set', 'setPreferenceValue:specifier:')):
            self.assertEqual(switch[prop], value)

    def test_stop_gate_keeps_hide_off_but_never_scale_as_a_stop(self):
        stop = PREFS.split('static BOOL ICDecorationIsStopCommand(', 1)[1].split('@interface', 1)[0]
        keys = set(re.findall(r'@"(\w+)"', stop))
        self.assertIn('albumSideHideBackdrop', keys)
        self.assertTrue(keys.isdisjoint(SCALES))
        self.assertIn('[value doubleValue] == 0', stop)
        self.assertIn('albumSideHideBackdrop', FLOW['STOPS'])
        self.assertNotIn('albumSideScale', FLOW['STOPS'])

    def test_missing_side_keys_default_without_legacy_scale_migration(self):
        empty = normalize_model({})
        self.assertEqual(empty['albumSideScale'], 1.0)
        self.assertIs(empty['albumSideHideBackdrop'], False)
        for left, right in itertools.product((.5, .73, 1, 1.29, 1.5), repeat=2):
            raw = dict(albumLeftScale=left, albumRightScale=right)
            frozen = dict(raw)
            result = normalize_model(raw)
            self.assertEqual(raw, frozen)
            self.assertEqual(tuple(result[k] for k in SCALES), (left, right, 1.0))
            self.assertIs(result['albumSideHideBackdrop'], False)

    def test_side_numeric_boundaries_clamping_and_invalid_types(self):
        for value, expected in ((-99, .5), (.5, .5), (.51, .51), (1, 1), (1.49, 1.49), (1.5, 1.5), (99, 1.5)):
            self.assertEqual(normalize_model({'albumSideScale': value})['albumSideScale'], expected)
        for value in (None, '1.2', [], {}, math.nan, math.inf, -math.inf):
            self.assertIsNone(normalize_model({'albumSideScale': value}))
        for value in (None, 'NO', -1, .5, 2, math.nan, math.inf):
            self.assertIsNone(normalize_model({'albumSideHideBackdrop': value}))
        self.assertIsNone(normalize_model({'albumSideScaleTypo': 1.0}))

    def test_each_scale_patch_leaves_other_scales_and_modules_untouched(self):
        for key in SCALES:
            with self.subTest(key=key):
                flow = Flow(source=dict(DEFAULTS, albumLeftScale=.72, albumRightScale=1.31,
                                        albumSideScale=.91, albumSelectedID='kept-selection'))
                before = dict(flow.source)
                flow.edit(key, 1.17)
                flow.settle()
                self.assertEqual(flow.writes, [{key: 1.17}])
                self.assertEqual(flow.source, dict(before, **{key: 1.17}))
                self.assertFalse(flow.source['albumModuleEnabled'])
                self.assertFalse(flow.source['enabled'])

    def test_side_scale_and_hide_changes_are_disjoint(self):
        flow = Flow()
        flow.edit('albumSideScale', 1.26)
        flow.settle()
        flow.edit('albumSideHideBackdrop', True)
        flow.settle()
        flow.edit('albumSideHideBackdrop', False)
        flow.settle()
        self.assertEqual(flow.writes, [{'albumSideScale': 1.26},
                                      {'albumSideHideBackdrop': True},
                                      {'albumSideHideBackdrop': False}])
        self.assertEqual(flow.source['albumSideScale'], 1.26)
        self.assertIs(flow.source['albumSideHideBackdrop'], False)
        self.assertEqual((flow.source['albumLeftScale'], flow.source['albumRightScale']), (1, 1))

    def test_hide_off_fence_precedes_reenable_even_while_scale_is_writing(self):
        flow = Flow(source=dict(DEFAULTS, albumSideHideBackdrop=True))
        flow.edit('albumSideScale', 1.2)
        flow.drain()
        flow.edit('albumSideHideBackdrop', False)
        flow.edit('albumSideHideBackdrop', True)
        flow.complete()
        self.assertIs(flow.operation[1]['albumSideHideBackdrop'], False)
        flow.complete()
        self.assertIs(flow.operation[1]['albumSideHideBackdrop'], True)
        flow.complete()
        self.assertEqual(flow.writes, [{'albumSideScale': 1.2},
                                      {'albumSideHideBackdrop': False},
                                      {'albumSideHideBackdrop': True}])

    def test_first_hide_off_before_read_and_latest_off_are_not_lost(self):
        flow = Flow(confirmed=False, source=dict(DEFAULTS, albumSideHideBackdrop=True))
        flow.edit('albumSideHideBackdrop', False)
        self.assertEqual(flow.pending, {'albumSideHideBackdrop': False})
        flow.settle()
        self.assertEqual(flow.writes, [{'albumSideHideBackdrop': False}])
        self.assertIs(flow.source['albumSideHideBackdrop'], False)
        flow.edit('albumSideHideBackdrop', True)
        flow.edit('albumSideHideBackdrop', False)
        flow.settle()
        self.assertIs(flow.source['albumSideHideBackdrop'], False)
        self.assertIsNone(flow.operation)
        self.assertFalse(flow.pending)
        self.assertFalse(flow.stops)

    def test_failed_hide_stop_never_replays_queued_enable(self):
        for save_ok, read_ok in ((False, True), (True, False), (False, False)):
            with self.subTest(save_ok=save_ok, read_ok=read_ok):
                flow = Flow(source=dict(DEFAULTS, albumSideHideBackdrop=True))
                flow.edit('albumSideHideBackdrop', False)
                flow.drain()
                flow.edit('albumSideHideBackdrop', True)
                flow.complete(save_ok=save_ok, read_ok=read_ok)
                self.assertTrue(flow.errors)
                self.assertIsNone(flow.operation)
                self.assertNotIn('albumSideHideBackdrop', flow.pending)
                self.assertNotIn({'albumSideHideBackdrop': True}, flow.writes)


if __name__ == '__main__':
    unittest.main(verbosity=2)
