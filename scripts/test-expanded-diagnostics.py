#!/usr/bin/env python3
"""Offline diagnostic contracts + EXECUTED production pure-C notify codec.

Includes Shared/ICExpandedDiagnostics.h unchanged; builds/runs with cc/gcc at
-O0 and -O2. Optional capability API is detected ONCE, without waiting/polling.
Capability UIKit code is source-contract tested, not executed on an iOS device.
Extracted scalar helpers are additionally compiled/run as C with type adapters.
No network, device, git, notify daemon, bridge store, or persistent build outputs.
Run python3 [-O] scripts/test-expanded-diagnostics.py. No Python/C assert macros.
"""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
DIAGNOSTICS = (ROOT / 'Shared/ICExpandedDiagnostics.h').read_text()
CAPABILITIES = (ROOT / 'src/ICExpandedCapabilities.h').read_text()
RUNTIME = (ROOT / 'src/ICExpandedRuntime.m').read_text()
PREFERENCES = (ROOT / 'prefs/ICExpandedListController.m').read_text()
HAS_CAPABILITY = bool(re.search(r'\bICDCapabilityPacket\s*\(', DIAGNOSTICS))
LITERAL = r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\''


def code_only(text):
    return re.sub(LITERAL + r'|/\*[\s\S]*?\*/|//[^\n]*',
                  lambda m: m[0] if m[0][0] in '\"\'' else '', text)


def block(text, marker):
    start = text.index(marker)
    brace = text.index('{', start)
    depth = 0
    for match in re.finditer(LITERAL + r'|[{}]', text[brace:]):
        if match[0] == '{':
            depth += 1
        elif match[0] == '}':
            depth -= 1
            if not depth:
                return text[start:brace + match.end()]
    raise ValueError('Unbalanced source block: ' + marker)


CLEAN_CAP = code_only(CAPABILITIES)
MAIN = block(CLEAN_CAP, 'static NSDictionary *ICExpandedCapabilities(')
BIT_FIELDS = (
    ('rootObserved', 'ICCapRootObserved'),
    ('rootBoundsEligible', 'ICCapRootBoundsEligible'),
    ('rootVisible', 'ICCapRootVisible'),
    ('controllerGetter', 'ICCapControllerGetter'),
    ('controllerClass', 'ICCapControllerClass'),
    ('controllerDirectOwner', 'ICCapControllerOwner'),
    ('expanded', 'ICCapExpanded'), ('onScreen', 'ICCapOnScreen'),
    ('waveGetter', 'ICCapWaveGetter'), ('waveClass', 'ICCapWaveClass'),
    ('waveDescendant', 'ICCapWaveDescendant'), ('waveVisible', 'ICCapWaveVisible'),
    ('waveRectEligible', 'ICCapWaveRectEligible'),
)


class CapabilityContracts(unittest.TestCase):
    def test_closed_scalar_output(self):
        output = MAIN.split('return @{', 1)[1].split('\n    };', 1)[0]
        pairs = re.findall(r'@"([A-Za-z]+)"\s*:\s*(@\([^\n]*?\)|@[0-9]+|[A-Za-z]+)(?=,|\s*$)',
                           output, re.MULTILINE)
        keys = re.findall(r'@"([A-Za-z]+)"\s*:', output)
        expected = set('''schema mainThread rootClassAvailable waveClassAvailable
            controllerClassAvailable observedRootCount sampledRootCount sampleSelected
            sampleReason sampleSelection sampleException rootObserved rootBoundsEligible
            rootVisible rootWidth rootHeight controllerGetter controllerClass
            controllerDirectOwner expandedGetter onScreenGetter expanded onScreen
            waveGetter waveClass waveDescendant waveVisible waveRectEligible
            remoteRouteGetter remoteRouteSymbolActive capabilityBits slotProbeBits'''.split())
        self.assertEqual(set(keys), expected)
        self.assertEqual(len(keys), len(expected))
        self.assertEqual(len(pairs), len(expected))
        selected = MAIN.split('NSString *sampleSelected', 1)[1].split('NSString *reason', 1)[0]
        self.assertEqual(set(re.findall(r'@"([^"]+)"', selected)),
                         {'none', 'window-visible', 'first-observed'})
        reasons = MAIN.split('NSString *reason', 1)[1].split('return @{', 1)[0]
        self.assertEqual(set(re.findall(r'@"([^"]+)"', reasons)), set('''observed
            off-main-thread sample-exception root-class-unavailable no-matching-root
            no-observed-root root-bounds-rejected root-not-window-visible
            controller-getter-unavailable controller-class-unverified
            controller-not-direct-owner semantic-getters-unavailable not-expanded-or-offscreen
            wave-getter-unavailable wave-class-unverified remote-route-symbol-active
            wave-not-descendant wave-not-window-visible wave-rect-rejected'''.split()))
        for _, value in pairs:
            self.assertTrue(value.startswith('@') or value in {'sampleSelected', 'reason'})

    def test_readonly_and_independent(self):
        self.assertNotRegex(CLEAN_CAP, r'\b(?:ICExpandedState|ICXStates|ICXChosen|ICXBridgeFresh|'
                            r'ICXPlaybackAllowed|ICXSettings|ICXAsset|ICXApply|ICXRefresh|'
                            r'ICExpandedWriteRuntimeStatus|ICExpandedRead|notify_\w+|'
                            r'objc_setAssociatedObject|method_setImplementation|class_addMethod|'
                            r'NSStringFromClass|NSStringFromCGRect|NSLog|UIApplication|'
                            r'CATransaction|ICXInfo|MRMediaRemote\w+)\b')
        self.assertNotRegex(CLEAN_CAP, r'\.layer\b|setHidden:|setBounds:|setFrame:|'
                            r'layoutIfNeeded|setNeedsLayout|layoutSubviews|loadView|'
                            r'addSubview:|removeFromSuperview|valueForKey:|performSelector:')
        self.assertNotRegex(CLEAN_CAP, r'\.(?:hidden|alpha|bounds|frame|superview|window)\s*=(?!=)')
        self.assertNotRegex(CLEAN_CAP, r'#(?:include|import).*ICExpandedBridge')
        self.assertNotRegex(CLEAN_CAP, r'@"(?:.*(?:title|artist|album|song|path|bundle|identifier).*)"')
        self.assertIn('No observation (including every bit being set) is permission', CAPABILITIES)

    def test_getter_abi_and_class_evidence(self):
        object_getter = block(CLEAN_CAP, 'static inline BOOL ICCapObjectGetter(')
        boolean_getter = block(CLEAN_CAP, 'static inline BOOL ICCapBooleanGetter(')
        runtime = code_only(RUNTIME)
        for helper, old, tokens in (
            (object_getter, 'static BOOL ICXObjectGetter(',
             ["encoding[0] != '@'", 'method_getNumberOfArguments(method) != 2', 'id (*)(id, SEL)']),
            (boolean_getter, 'static BOOL ICXBooleanGetter(',
             ["encoding[0] != 'B'", "encoding[0] != 'c'",
              'method_getNumberOfArguments(method) != 2', 'BOOL (*)(id, SEL)']),
        ):
            original = block(runtime, old)
            for token in tokens:
                self.assertIn(token, helper)
                self.assertIn(token.replace('(id, SEL)', '(id,SEL)') if token.startswith('BOOL') else token,
                              original)
            self.assertIn('@try', helper)
            self.assertIn('@catch', helper)
            self.assertLess(helper.index('method_getNumberOfArguments'), helper.index('objc_msgSend'))
        self.assertIn('ICCapSubclass(rootClass, UIView.class)', MAIN)
        self.assertIn('ICCapSubclass(waveClass, UIView.class)', MAIN)
        self.assertIn('ICCapSubclass(controllerClass, UIViewController.class)', MAIN)
        subclasses = block(CLEAN_CAP, 'static inline BOOL ICCapSubclass(')
        self.assertIn('class_isMetaClass(candidate)', subclasses)
        self.assertIn('n < 64', subclasses)
        self.assertIn('[candidate isKindOfClass:rootClass]', MAIN)
        controller = block(MAIN, 'if (o.controllerClass)')
        for token in ('@"isViewLoaded"', 'loaded &&', '@"view"', 'owner == selected',
                      '@"isExpanded"', '@"isOnScreen"'):
            self.assertIn(token, controller)
        self.assertIn('controllerClassAvailable &&', MAIN)
        wave = block(MAIN, 'if (o.waveClass)')
        self.assertIn('@"remoteRouteSymbol"', wave)
        self.assertIn('waveClassAvailable && [target isKindOfClass:waveClass]', MAIN)
        self.assertNotIn('objc_msgSend', MAIN)

    def test_bounded_selection_no_cross_root_union(self):
        self.assertIn('if (mainThread)', MAIN)
        self.assertIn('observed = MIN(count, (NSUInteger)255)', MAIN)
        self.assertIn('i < MIN(count, (NSUInteger)8)', MAIN)
        loop = block(MAIN, 'for (NSUInteger i = 0;')
        self.assertIn('++sampled', loop)
        self.assertIn('if (!selected) selected = candidate;', loop)
        self.assertIn('if (visible) { selected = candidate; selectedVisible = YES; break; }', loop)
        for forbidden in ('waveformView', 'isExpanded', 'isOnScreen', 'ICCapBits', 'o.'):
            self.assertNotIn(forbidden, loop)
        self.assertEqual(MAIN.count('if (selected) {'), 1)
        self.assertNotIn('bits |=', MAIN)
        self.assertIn('@(!selected ? 0 : (selectedVisible ? 2 : 1))', MAIN)
        self.assertIn('ICCapBooleanGetter(controller, @"isExpanded", &o.expanded)', MAIN)
        self.assertIn('ICCapObjectGetter(selected, @"waveformView", &target)', MAIN)
        self.assertIn('o = (ICCapObservation){0}', MAIN)
        self.assertIn('n < 32', block(CLEAN_CAP, 'static inline BOOL ICCapVisibleHierarchy('))
        self.assertIn('n < 32', block(CLEAN_CAP, 'static inline BOOL ICCapDescendant('))
        self.assertIn('ICExpandedBounds(bounds.size.width, bounds.size.height)', MAIN)
        self.assertIn('ICExpandedWaveformRect(bounds.size.width, bounds.size.height', MAIN)

    def test_runtime_diagnostics_source_contract_when_integrated(self):
        if 'static void ICXPublishDiagnostics(' not in RUNTIME:
            self.skipTest('Runtime notify integration not present in this source snapshot')
        runtime = code_only(RUNTIME)
        publish = block(runtime, 'static void ICXPublishDiagnostics(')
        self.assertIn('ICExpandedCapabilities(roots,ICXRootClass,ICXWaveClass,ICXControllerClass)', publish)
        self.assertNotRegex(publish, r'if\s*\([^)]*(?:ICXBridgeFresh|ICXPlaybackAllowed|ICXAwaitingBridge)')
        gate = block(runtime, 'static BOOL ICXPlaybackAllowed(')
        waveform = block(runtime, 'static UIView *ICXWaveform(')
        refresh = block(runtime, 'static void ICXRefresh(void) {')
        apply = block(runtime, 'static void ICXApply(')
        for body in (gate, waveform, refresh, apply):
            self.assertNotRegex(body, r'ICD(?:Valid|Fresh|Capability\w*)\(|capabilityBits|ICExpandedCapabilities\(')


C_CODEC = r'''
#include <inttypes.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "Shared/ICExpandedDiagnostics.h"
static uint64_t checks, stage_packets, health_packets, capability_packets, own_init_packets;
#define CHECK(expr) do { ++checks; if (!(expr)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #expr); return 0; } } while (0)
static unsigned count_names(unsigned kind) {
    unsigned count = 0;
    while (ICDName(kind, count)) ++count;
    return count;
}
static int names(void) {
    const unsigned counts[] = {13, 14, 13, 11, 37, 18, 11};
    for (unsigned k = 0; k < 7; ++k) {
        CHECK(count_names(k) == counts[k]);
        for (unsigned n = 0; n < counts[k]; ++n) {
            CHECK(ICDName(k, n) != NULL);
            CHECK(ICDCode(k, ICDName(k, n)) == n);
            for (unsigned m = 0; m < n; ++m) CHECK(strcmp(ICDName(k, m), ICDName(k, n)) != 0);
        }
        for (unsigned n = counts[k]; n < 256; ++n) CHECK(ICDName(k, n) == NULL);
        CHECK(ICDName(k, UINT_MAX) == NULL);
        CHECK(ICDCode(k, NULL) == 255);
        CHECK(ICDCode(k, "") == 255);
        CHECK(ICDCode(k, "arbitrary-private-value") == 255);
    }
    for (unsigned k = 7; k < 256; ++k) {
        CHECK(ICDName(k, 0) == NULL);
        CHECK(ICDCode(k, "success") == 255);
    }
    CHECK(ICDName(UINT_MAX, UINT_MAX) == NULL);
    CHECK(ICDCode(UINT_MAX, "success") == 255);
    return 1;
}
static int stage(void) {
    for (unsigned kind = 0; kind < 2; ++kind)
    for (unsigned s = 0; s < count_names(kind); ++s)
    for (unsigned r = 0; r < count_names(2); ++r)
    for (unsigned e = 0; e < count_names(3); ++e)
    for (unsigned f = 0; f < 32; ++f) {
        uint64_t p = ICDStagePacket(1000, ICD_BUILD, kind, s, r, e, f);
        uint64_t expected = (UINT64_C(1000)<<32) | ((uint64_t)ICD_BUILD<<24) |
            ((uint64_t)s<<20) | ((uint64_t)r<<16) | ((uint64_t)e<<12) |
            ((uint64_t)ICD_WIRE<<10) | f;
        CHECK(p == expected);
        CHECK(ICDValid(p, kind));
        CHECK((uint32_t)(p>>32) == 1000);
        CHECK(((p>>24)&255) == ICD_BUILD);
        CHECK(((p>>20)&15) == s && ((p>>16)&15) == r && ((p>>12)&15) == e);
        CHECK((p&1023) == f);
        CHECK(ICDStagePacket((uint32_t)(p>>32), (unsigned)((p>>24)&255), kind,
              (unsigned)((p>>20)&15), (unsigned)((p>>16)&15),
              (unsigned)((p>>12)&15), (unsigned)(p&1023)) == p);
        ++stage_packets;
    }
    for (unsigned kind = 0; kind < 2; ++kind) {
        for (unsigned s = count_names(kind); s < 256; ++s)
            CHECK(ICDStagePacket(1, 11, kind, s, 0, 0, 0) == 0);
        for (unsigned r = count_names(2); r < 256; ++r)
            CHECK(ICDStagePacket(1, 11, kind, 0, r, 0, 0) == 0);
        for (unsigned e = count_names(3); e < 256; ++e)
            CHECK(ICDStagePacket(1, 11, kind, 0, 0, e, 0) == 0);
        for (unsigned f = 32; f < 256; ++f)
            CHECK(ICDStagePacket(1, 11, kind, 0, 0, 0, f) == 0);
        CHECK(ICDStagePacket(1, 11, kind, UINT_MAX, 0, 0, 0) == 0);
        CHECK(ICDStagePacket(1, 11, kind, 0, UINT_MAX, 0, 0) == 0);
        CHECK(ICDStagePacket(1, 11, kind, 0, 0, UINT_MAX, 0) == 0);
        CHECK(ICDStagePacket(1, 11, kind, 0, 0, 0, UINT_MAX) == 0);
    }
    for (unsigned kind = 2; kind < 256; ++kind)
        CHECK(ICDStagePacket(1, 11, kind, 0, 0, 0, 0) == 0);
    CHECK(ICDStagePacket(1, 11, UINT_MAX, 0, 0, 0, 0) == 0);
    return 1;
}
'''
C_CODEC += r'''
static int health(void) {
    for (unsigned reason = 0; reason < count_names(4); ++reason)
    for (unsigned hosts = 0; hosts < 64; ++hosts)
    for (unsigned flags = 0; flags < 1024; ++flags) {
        uint64_t p = ICDHealthPacket(1000, ICD_BUILD, reason, hosts, flags);
        uint64_t expected = (UINT64_C(1000)<<32) | ((uint64_t)ICD_BUILD<<24) |
            ((uint64_t)reason<<18) | ((uint64_t)hosts<<12) |
            ((uint64_t)ICD_WIRE<<10) | flags;
        CHECK(p == expected && ICDValid(p, 2));
        CHECK(((p>>18)&63) == reason && ((p>>12)&63) == hosts && (p&1023) == flags);
        CHECK(ICDHealthPacket((uint32_t)(p>>32), (unsigned)((p>>24)&255),
              (unsigned)((p>>18)&63), (unsigned)((p>>12)&63), (unsigned)(p&1023)) == p);
        ++health_packets;
    }
    for (unsigned reason = count_names(4); reason < 256; ++reason)
        CHECK(ICDHealthPacket(1, 11, reason, 0, 0) == 0);
    for (unsigned flags = 1024; flags < 2048; ++flags)
        CHECK(ICDHealthPacket(1, 11, 0, 0, flags) == 0);
    CHECK(ICDHealthPacket(1, 11, UINT_MAX, 0, 0) == 0);
    CHECK(ICDHealthPacket(1, 11, 0, 0, UINT_MAX) == 0);
    for (unsigned hosts = 64; hosts < 1024; ++hosts)
        CHECK(ICDHealthPacket(1000, 11, 3, hosts, 1023) == ICDHealthPacket(1000, 11, 3, 63, 1023));
    CHECK(ICDHealthPacket(1000, 11, 3, UINT_MAX, 1023) == ICDHealthPacket(1000, 11, 3, 63, 1023));
    return 1;
}
static int capability(void) {
#ifdef IC_TEST_CAPABILITY
    for (unsigned flags = 0; flags < 16384; ++flags)
    for (unsigned selection = 0; selection < 3; ++selection) {
        unsigned hosts = flags%64;
        uint64_t p = ICDCapabilityPacket(1000, ICD_BUILD, flags, hosts, selection);
        uint64_t expected = (UINT64_C(1000)<<32) | ((uint64_t)ICD_BUILD<<24) |
            ((uint64_t)selection<<22) | ((uint64_t)hosts<<16) |
            ((uint64_t)(flags>>10)<<12) | ((uint64_t)ICD_WIRE<<10) | (flags&1023);
        CHECK(p == expected && ICDValid(p, 3));
        CHECK(ICDCapabilityFlags(p) == flags);
        CHECK(((p>>16)&63) == hosts && ((p>>22)&3) == selection);
        CHECK(ICDCapabilityPacket((uint32_t)(p>>32), (unsigned)((p>>24)&255),
              ICDCapabilityFlags(p), (unsigned)((p>>16)&63), (unsigned)((p>>22)&3)) == p);
        ++capability_packets;
    }
    for (unsigned flags = 16384; flags < 65536; ++flags)
        CHECK(ICDCapabilityPacket(1, 11, flags, 0, 0) == 0);
    for (unsigned selection = 3; selection < 256; ++selection)
        CHECK(ICDCapabilityPacket(1, 11, 0, 0, selection) == 0);
    CHECK(ICDCapabilityPacket(1, 11, UINT_MAX, 0, 0) == 0);
    CHECK(ICDCapabilityPacket(1, 11, 0, 0, UINT_MAX) == 0);
    for (unsigned hosts = 64; hosts < 1024; ++hosts)
        CHECK(ICDCapabilityPacket(1000, 11, 16383, hosts, 2) == ICDCapabilityPacket(1000, 11, 16383, 63, 2));
    CHECK(ICDCapabilityPacket(1000, 11, 16383, UINT_MAX, 2) == ICDCapabilityPacket(1000, 11, 16383, 63, 2));
#endif
    return 1;
}
static int own_init(void) {
    CHECK(ICD_BUILD == IC_BUILD_NUMBER && IC_BUILD_NUMBER == 23u);
    CHECK(ICOCStageCount == 18 && ICOCErrorCount == 11);
    const unsigned bits[] = {ICOCErrnoKnown, ICOCRetryable, ICOCPinned, ICOCHomeApplication,
        ICOCHomeMobile, ICOCCacheURLPresent, ICOCCacheRelated, ICOCWaiting,
        ICOCExhausted, ICOCDelayedAckRequired};
    for (unsigned i = 0; i < 10; ++i) CHECK(bits[i] == (1u<<i));
    for (unsigned s = 0; s < ICOCStageCount; ++s) {
        CHECK(!strcmp(ICDName(5, s), ICOCStageName(s)));
        for (unsigned e = 0; e < ICOCErrorCount; ++e)
        for (unsigned a = 0; a < 8; ++a)
        for (unsigned f = 0; f < 1024; ++f) {
            uint64_t p = ICDOwnInitPacket(1000, ICD_BUILD, s, e, a, f);
            uint64_t expected = (UINT64_C(1000)<<32) | ((uint64_t)ICD_BUILD<<24) |
                ((uint64_t)s<<19) | ((uint64_t)e<<15) | ((uint64_t)a<<12) |
                (UINT64_C(1)<<10) | f;
            CHECK(p == expected && ICDValid(p, 4));
            CHECK((uint32_t)(p>>32) == 1000 && ((p>>24)&255u) == ICD_BUILD);
            CHECK(((p>>19)&31u) == s && ((p>>15)&15u) == e);
            CHECK(((p>>12)&7u) == a && ((p>>10)&3u) == 1u && (p&1023u) == f);
            CHECK(ICDOwnInitPacket((uint32_t)(p>>32), (unsigned)((p>>24)&255u),
                (unsigned)((p>>19)&31u), (unsigned)((p>>15)&15u),
                (unsigned)((p>>12)&7u), (unsigned)(p&1023u)) == p);
            ++own_init_packets;
        }
    }
    for (unsigned e = 0; e < ICOCErrorCount; ++e)
        CHECK(!strcmp(ICDName(6, e), ICOCErrorName(e)));
    for (unsigned s = ICOCStageCount; s < 256; ++s)
        CHECK(ICDOwnInitPacket(1, 12, s, 0, 0, 0) == 0);
    for (unsigned e = ICOCErrorCount; e < 256; ++e)
        CHECK(ICDOwnInitPacket(1, 12, 0, e, 0, 0) == 0);
    for (unsigned f = 1024; f < 4096; ++f)
        CHECK(ICDOwnInitPacket(1, 12, 0, 0, 0, f) == 0);
    CHECK(ICDOwnInitPacket(1, 12, UINT_MAX, 0, 0, 0) == 0);
    CHECK(ICDOwnInitPacket(1, 12, 0, UINT_MAX, 0, 0) == 0);
    CHECK(ICDOwnInitPacket(1, 12, 0, 0, 0, UINT_MAX) == 0);
    for (unsigned a = 8; a < 4096; ++a)
        CHECK(ICDOwnInitPacket(1, 12, 17, 10, a, 1023) ==
              ICDOwnInitPacket(1, 12, 17, 10, 7, 1023));
    CHECK(ICDOwnInitPacket(1, 12, 17, 10, UINT_MAX, 1023) ==
          ICDOwnInitPacket(1, 12, 17, 10, 7, 1023));
    /* Every bit in a kind-4 body is used. Reject invalid field values, rather
     * than incorrectly rejecting legitimate high stage/error/attempt bits. */
    for (unsigned s = 0; s < 32; ++s)
    for (unsigned e = 0; e < 16; ++e)
    for (unsigned a = 0; a < 8; ++a) {
        uint64_t p = (UINT64_C(1000)<<32) | (UINT64_C(12)<<24) |
            ((uint64_t)s<<19) | ((uint64_t)e<<15) | ((uint64_t)a<<12) |
            (UINT64_C(1)<<10) | 1023u;
        CHECK(ICDValid(p, 4) == (s < ICOCStageCount && e < ICOCErrorCount));
        if (s >= ICOCStageCount || e >= ICOCErrorCount) CHECK(!ICDFresh(p, 4, 1000));
    }
    return 1;
}
static uint64_t sample(uint32_t stamp, unsigned build, unsigned kind) {
    if (kind < 2) return ICDStagePacket(stamp, build, kind, 0, 0, 0, 0);
    if (kind == 2) return ICDHealthPacket(stamp, build, 0, 0, 0);
#ifdef IC_TEST_CAPABILITY
    if (kind == 3) return ICDCapabilityPacket(stamp, build, 0, 0, 0);
#endif
    if (kind == 4) return ICDOwnInitPacket(stamp, build, 0, 0, 0, 0);
    return 0;
}
static unsigned packet_kinds(void) {
    return 5;
}
static int malformed(void) {
    for (unsigned kind = 0; kind < packet_kinds(); ++kind) {
        uint64_t p = sample(1000, ICD_BUILD, kind);
        CHECK(!ICDValid(0, kind));
        CHECK(!ICDValid(UINT64_MAX, kind));
        CHECK(!ICDValid(p&UINT64_C(0xffffffff), kind));
        CHECK(!ICDValid(p&~(UINT64_C(255)<<24), kind));
        for (unsigned wire = 0; wire < 4; ++wire) {
            uint64_t altered = (p&~(UINT64_C(3)<<10)) | ((uint64_t)wire<<10);
            CHECK(ICDValid(altered, kind) == (wire == ICD_WIRE));
        }
        for (unsigned build = 0; build < 512; ++build) {
            uint64_t q = sample(1000, build, kind);
            CHECK((q != 0) == (build > 0 && build <= 255));
            if (q) {
                CHECK(ICDValid(q, kind) && ((q>>24)&255) == build);
                /* Every valid build, old or new, has identical age semantics.
                 * A structurally fresh notify packet never authenticates identity. */
                CHECK(ICDFresh(q, kind, 1000));
                CHECK(ICDFresh(q, kind, 1010));
                CHECK(!ICDFresh(q, kind, 1011));
                CHECK(!ICDFresh(q, kind, 999));
            }
        }
        CHECK(sample(1000, UINT_MAX, kind) == 0);
        CHECK(sample(0, ICD_BUILD, kind) == 0);
        CHECK(sample(UINT32_MAX, 255, kind) != 0);
    }
    uint64_t p = sample(1000, 11, 0);
    for (unsigned kind = packet_kinds(); kind < 256; ++kind) {
        CHECK(!ICDValid(p, kind)); CHECK(!ICDFresh(p, kind, 1000));
    }
    CHECK(!ICDValid(p, UINT_MAX)); CHECK(!ICDFresh(p, UINT_MAX, 1000));
    for (unsigned kind = 0; kind < 2; ++kind) {
        p = sample(1000, 11, kind);
        for (unsigned bit = 5; bit < 10; ++bit) CHECK(!ICDValid(p|(UINT64_C(1)<<bit), kind));
        for (unsigned s = count_names(kind); s < 16; ++s)
            CHECK(!ICDValid(p|((uint64_t)s<<20), kind));
        for (unsigned r = count_names(2); r < 16; ++r)
            CHECK(!ICDValid(p|((uint64_t)r<<16), kind));
        for (unsigned e = count_names(3); e < 16; ++e)
            CHECK(!ICDValid(p|((uint64_t)e<<12), kind));
    }
    p = sample(1000, 11, 2);
    for (unsigned reason = count_names(4); reason < 64; ++reason)
        CHECK(!ICDValid(p|((uint64_t)reason<<18), 2));
#ifdef IC_TEST_CAPABILITY
    CHECK(!ICDValid(sample(1000, 11, 3)|(UINT64_C(3)<<22), 3));
#endif
    /* No authenticated kind tag exists. A topic determines packet kind; some
     * cross-kind bit patterns are deliberately structurally valid. */
    return 1;
}
static int freshness(void) {
    CHECK(ICD_MAX_AGE == 10u);
    for (unsigned kind = 0; kind < packet_kinds(); ++kind) {
        uint64_t p = sample(1000, 11, kind);
        CHECK(ICDFresh(p, kind, 1000));
        CHECK(ICDFresh(p, kind, 1000+ICD_MAX_AGE));
        CHECK(!ICDFresh(p, kind, 1001+ICD_MAX_AGE));
        CHECK(!ICDFresh(p, kind, 999));
        CHECK(!ICDFresh(p, kind, 0));
        CHECK(!ICDFresh(0, kind, 1000));
        CHECK(ICDFresh(sample(1, 11, kind), kind, 1));
        CHECK(ICDFresh(sample(UINT32_MAX, 11, kind), kind, UINT32_MAX));
        CHECK(!ICDFresh(sample(UINT32_MAX, 11, kind), kind, 0));
        CHECK(!ICDFresh(sample(UINT32_MAX, 11, kind), kind, UINT32_MAX-1));
        CHECK(!ICDFresh(sample(1, 11, kind), kind, UINT32_MAX));
        CHECK(ICDFresh(sample(UINT32_MAX-ICD_MAX_AGE, 11, kind), kind, UINT32_MAX));
        CHECK(!ICDFresh(sample(UINT32_MAX-ICD_MAX_AGE-1, 11, kind), kind, UINT32_MAX));
    }
    return 1;
}
int main(void) {
    if (!names() || !stage() || !health() || !capability() || !own_init() || !malformed() || !freshness()) return 1;
    printf("codec checks=%" PRIu64 " stage=%" PRIu64 " health=%" PRIu64
           " capability=%" PRIu64 " own-init=%" PRIu64 " kinds=%u\n", checks, stage_packets, health_packets,
           capability_packets, own_init_packets, packet_kinds());
    return 0;
}
'''


def scalar_source():
    """Compile verbatim production scalar helpers, with ONLY UIKit type shims."""
    fragments = [
        '#include <float.h>\n#include <math.h>\n#include <stdint.h>\n#include <stdio.h>',
        '#include "src/ICExpandedGeometry.h"',
        'typedef int BOOL;\n#define YES 1\n#define NO 0',
        'typedef struct { double x, y; } CGPoint;',
        'typedef struct { double width, height; } CGSize;',
        'typedef struct { CGPoint origin; CGSize size; } CGRect;',
        block(CLEAN_CAP, 'enum {') + ';',
        block(CLEAN_CAP, 'typedef struct {') + ' ICCapObservation;',
    ]
    for marker in ('static inline BOOL ICCapFiniteRect(',
                   'static inline uint16_t ICCapDimension(',
                   'static inline uint16_t ICCapBits('):
        fragments.append(block(CLEAN_CAP, marker))
    fragments += [r'''
static unsigned checks;
#define CHECK(expr) do { ++checks; if (!(expr)) { \
    fprintf(stderr, "scalar FAIL line %d: %s\n", __LINE__, #expr); return 1; } } while (0)
int main(void) {
    CHECK(ICCapDimension(NAN) == 0 && ICCapDimension(INFINITY) == 0);
    CHECK(ICCapDimension(-INFINITY) == 0 && ICCapDimension(-1) == 0);
    CHECK(ICCapDimension(0) == 0 && ICCapDimension(-0.0) == 0);
    CHECK(ICCapDimension(.49) == 0 && ICCapDimension(.5) == 1);
    CHECK(ICCapDimension(300.49) == 300 && ICCapDimension(300.5) == 301);
    CHECK(ICCapDimension(4096) == 4096 && ICCapDimension(DBL_MAX) == 4096);
    CHECK(ICCapFiniteRect((CGRect){{0, 0}, {300, 65}}));
    CHECK(!ICCapFiniteRect((CGRect){{NAN, 0}, {300, 65}}));
    CHECK(!ICCapFiniteRect((CGRect){{0, INFINITY}, {300, 65}}));
    CHECK(!ICCapFiniteRect((CGRect){{0, 0}, {0, 65}}));
    CHECK(!ICCapFiniteRect((CGRect){{0, 0}, {300, -65}}));
    CHECK(!ICCapFiniteRect((CGRect){{0, 0}, {INFINITY, 65}}));
    CHECK(ICExpandedBounds(300, 65) && ICExpandedBounds(600, 320));
    CHECK(!ICExpandedBounds(299, 65) && !ICExpandedBounds(600, 321));
    CHECK(ICExpandedWaveformRect(400, 150, 200, 0, 8, 8));
    CHECK(ICExpandedWaveformRect(400, 150, 304, 86, 96, 64));
    CHECK(!ICExpandedWaveformRect(400, 150, 199, 0, 8, 8));
    CHECK(!ICExpandedWaveformRect(400, 150, 304, 87, 96, 64));
    CHECK(!ICExpandedWaveformRect(400, 150, NAN, 0, 8, 8));
    for (unsigned mask = 0; mask < 32768; ++mask) {
        ICCapObservation o = {0};
        uint16_t expected = 0;
''']
    # 13 positive scalar fields + 2 independent semantic getter fields.
    for index, (field, _) in enumerate(BIT_FIELDS):
        bit = index if index < 6 else index + 1
        fragments.append(f'        o.{field} = !!(mask & (1u << {index}));\n'
                         f'        if (o.{field}) expected |= (1u << {bit});')
    fragments += [r'''
        o.expandedGetter = !!(mask & (1u << 13));
        o.onScreenGetter = !!(mask & (1u << 14));
        if (o.expandedGetter && o.onScreenGetter) expected |= (1u << 6);
        CHECK(ICCapBits(o) == expected);
        CHECK(ICCapBits(o) <= 16383);
        o.remoteRouteGetter = o.remoteRouteSymbolActive = o.sampleException = YES;
        CHECK(ICCapBits(o) == expected);
    }
''']
    for index, (_, constant) in enumerate(BIT_FIELDS):
        bit = index if index < 6 else index + 1
        fragments.append(f'    CHECK({constant} == (1u << {bit}));')
    fragments += ['    CHECK(ICCapSemanticGetters == (1u << 6));', r'''
    printf("scalar checks=%u masks=32768\n", checks);
    return 0;
}
''']
    return '\n'.join(fragments)


class NativeProductionCodec(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Fail, never silently replace native execution with a Python model.
        if not HAS_CAPABILITY:
            raise RuntimeError('The legacy capability codec must remain covered')
        cls.compiler = shutil.which('cc') or shutil.which('gcc')
        if not cls.compiler:
            raise RuntimeError('cc/gcc required for the production C codec tests')
        cls.temp = tempfile.TemporaryDirectory(prefix='ic-expanded-diagnostics-')
        cls.addClassCleanup(cls.temp.cleanup)
        cls.directory = Path(cls.temp.name)
        cls.codec = cls.directory / 'codec.c'
        prefix = '#define IC_TEST_CAPABILITY 1\n' if HAS_CAPABILITY else ''
        cls.codec.write_text(prefix + C_CODEC)
        cls.scalars = cls.directory / 'scalars.c'
        cls.scalars.write_text(scalar_source())

    def compile_run(self, source, optimization):
        executable = self.directory / (source.stem + optimization.replace('-', '_'))
        built = subprocess.run([self.compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                                '-pedantic', optimization, '-I', str(ROOT), str(source),
                                '-o', str(executable), '-lm'], text=True, capture_output=True,
                               timeout=120)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        result = subprocess.run([str(executable)], text=True, capture_output=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        print(f'[{Path(self.compiler).name} {optimization}] {result.stdout.strip()}', flush=True)
        return result.stdout

    def test_production_codec_O0_O2(self):
        for optimization in ('-O0', '-O2'):
            with self.subTest(optimization=optimization):
                output = self.compile_run(self.codec, optimization)
                self.assertIn('stage=123552 health=2424832', output)
                self.assertIn('capability=49152 own-init=1622016 kinds=5', output)

    def test_extracted_scalar_helpers_O0_O2(self):
        for optimization in ('-O0', '-O2'):
            with self.subTest(optimization=optimization):
                self.assertIn('masks=32768', self.compile_run(self.scalars, optimization))


class ProtocolSourceContracts(unittest.TestCase):
    def test_own_cache_hint_is_closed_unauthenticated_attempt_sample(self):
        hint = block(PREFERENCES, 'static NSDictionary *ICExpandedHint(')
        self.assertIn('ICD_OWN_INIT_TOPIC', hint)
        self.assertIn('if (kind >= 5)', hint)
        self.assertIn('if (result != NOTIFY_STATUS_OK || !ICDValid(packet,kind))', hint)
        self.assertIn('@"fresh"', hint)
        self.assertIn('@"timestamp"', hint)
        self.assertIn('@"reportedBuild"', hint)
        self.assertIn('@"identityAuthenticated":@NO', hint)
        self.assertIn('ICDName(5,(unsigned)((packet>>19)&31u))', hint)
        self.assertIn('ICDName(6,(unsigned)((packet>>15)&15u))', hint)
        self.assertIn('@"attemptCountCapped7"', hint)
        for name in ('errnoKnown', 'retryable', 'pinned', 'homeApplication', 'homeMobile',
                     'cacheURLPresent', 'cacheRelated', 'waiting', 'retriesExhausted',
                     'delayedAckRequired'):
            self.assertIn('@"' + name + '"', hint)
        self.assertIn('initialization-attempt-not-heartbeat', hint)
        report = block(PREFERENCES, '- (void)showExpandedRuntimeStatus {')
        self.assertIn('ICExpandedHint(4,now)', report)
        self.assertIn('@"ownCacheInitialization":ownCacheInitialization', report)
        self.assertIn('ownCacheInitialization[@"stage"]', report)
        self.assertIn('ownCacheInitialization[@"error"]', report)
        own = hint.split('} else {', 1)[1]
        self.assertNotRegex(own, r'displayAuthorization|(?:notify|sample)[^;]*(?:auth|grant)')

    def test_init_failure_has_observable_readonly_mode_without_source_store_fallback(self):
        runtime = code_only(RUNTIME)
        start = block(runtime,'static void ICXStart(void) {')
        self.assertLess(start.index('notify_register_check'), start.index('ICXTryOwnCache(NO)'))
        self.assertNotIn('ICUseExpandedRemoteStore()', start)
        self.assertIn('ICXBridgeAckRequired = YES;', start)
        self.assertIn('if (ICOCRetryDue(ICXOwnInitialization.attempts,ICXOwnRetryAt,CACurrentMediaTime())', start)
        self.assertIn('ICXTryOwnCache(YES)', start)
        self.assertNotRegex(start,r'ICXReadStore\(|ICXRequestStore\(|ICReadSettings\(|ICExpandedWriteRuntimeStatus\(')
        retry = block(runtime,'static BOOL ICXTryOwnCache(')
        self.assertIn('BOOL ready = ICUseExpandedRemoteStore();', retry)
        self.assertIn('ICExpandedOwnCacheInitializationStatus()', retry)
        self.assertIn('if (ready) ICXActivateStore(delayed);', retry)
        writer = block(runtime,'static void ICXWriteStatus(void) {')
        self.assertLess(writer.index('ICXPublishDiagnostics()'),writer.index('if (!ICXStoreReady) return;'))
        self.assertLess(writer.index('if (!ICXStoreReady) return;'),writer.index('ICExpandedWriteRuntimeStatus'))
        activate = block(runtime,'static void ICXActivateStore(')
        self.assertIn('ICXStoreReady = YES;',activate)
        self.assertIn('ICXRequestStore(YES);',activate)
        self.assertIn('ICXReadStore();',activate)

    def test_completion_samples_follow_generation_and_request_guards(self):
        runtime = code_only(RUNTIME)
        request = block(runtime,'static void ICXRequestStore(BOOL renew) {')
        reader = block(runtime,'static void ICXReadStore(void) {')
        self.assertLess(request.index('if (![request isEqualToString:ICXRequestedID]) return;'),request.index('ICXSampleStage(0); ICXWriteStatus()'))
        self.assertLess(reader.index('if (generation != ICXReadGeneration)'),reader.index('ICXSampleStage(1)'))
        publisher = block(runtime,'static void ICXPublishDiagnostics(void) {')
        self.assertIn('ICXSetDiagnostic(0,ICXDiagnosticStages[0])',publisher)
        self.assertNotIn('ICXSampleStage(',publisher)
        for gate in ('static BOOL ICXBridgeFresh(void) {','static BOOL ICXPlaybackAllowed(void) {'):
            self.assertNotRegex(block(runtime,gate),r'ICD|Diagnostic|notify_(?:get|set)_state')

    def test_fixed_distinct_topics_no_external_data(self):
        topics = dict(re.findall(r'#define (ICD_\w+_TOPIC) "([^"]+)"', DIAGNOSTICS))
        names = ['REQUEST', 'READ', 'HEALTH', 'CAPABILITY', 'OWN_INIT']
        values = [topics[f'ICD_{name}_TOPIC'] for name in names]
        self.assertEqual(len(topics), 5)
        self.assertEqual(len(values), len(set(values)))
        for name, value in zip(names, values):
            self.assertEqual(value, 'com.jsxl.islandcanvas.expanded.diagnostic.' + name.lower().replace('_', '-') + '.v1')
        self.assertNotRegex(code_only(DIAGNOSTICS), r'#(?:include|import).*Foundation|notify_(?:set|get)_state')
        self.assertRegex(DIAGNOSTICS, r'(?m)^#include "ICBuildVersion\.h"$')
        self.assertRegex(DIAGNOSTICS, r'(?m)^#define ICD_BUILD IC_BUILD_NUMBER$')
        self.assertRegex(DIAGNOSTICS, r'#define ICD_WIRE 1u\b')


if __name__ == '__main__':
    print('production capability codec: ' + ('included' if HAS_CAPABILITY else
          'not present; testing request/read/health only (no polling)'), flush=True)
    unittest.main(verbosity=2)
