#!/usr/bin/env python3
"""Recording recovery SOURCE contracts and exact PORTABLE C execution.

Not an Objective-C/UIKit/device test: no SpringBoard, notification delivery,
ImageIO, disk failure injection, timers or view lifecycle are executed here.
Production helper definitions and two C-compatible validator conditions are
extracted verbatim and compiled at -O0/-O2. Recovery scenarios exercise those
conditions with deterministic inputs; source contracts separately link them to
settings/material reads, validated cache publication, and main-queue callbacks.
All checks (including mutation checks) remain enabled under python3 -O.
"""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src/ICRecordingDecorations.m"
LEX = re.compile(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*')
TOKENS = re.compile(r'@?"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[A-Za-z_]\w*|(?:\d+(?:\.\d*)?|\.\d+)|==|!=|<=|>=|&&|\|\||\+\+|--|->|[^\s]')


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def masked(source, strings=True):
    def hide(match):
        token = match[0]
        if not strings and not token.startswith(("//", "/*")):
            return token
        return "".join("\n" if c == "\n" else " " for c in token)
    return LEX.sub(hide, source)


def norm(source):
    return "".join(TOKENS.findall(masked(source, strings=False)))


def closing(source, start, left="{", right="}"):
    code = masked(source)
    require(code[start] == left, "bad extraction delimiter")
    depth = 0
    for pos in range(start, len(code)):
        if code[pos] == left:
            depth += 1
        elif code[pos] == right:
            depth -= 1
            if depth == 0:
                return pos
    raise RuntimeError("unbalanced source extraction")


def body(source, pattern):
    match = re.search(pattern, masked(source))
    require(match is not None, "missing source block: " + pattern)
    brace = masked(source).index("{", match.start())
    end = closing(source, brace)
    return source[brace + 1:end]


def function(source, name):
    # Brace-aware, ignores comments/quoted braces, skips forward declarations.
    pattern = r"^[ \t]*static[ \t]+\w+[ \t*]+" + re.escape(name) + r"\s*\([^;{}]*\)\s*\{"
    match = re.search(pattern, masked(source), re.M)
    require(match is not None, "missing function: " + name)
    brace = masked(source).index("{", match.start())
    start = source.rfind("\n", 0, match.start()) + 1
    return source[start:closing(source, brace) + 1]


def calls(source, name):
    code = masked(source)
    found = []
    for match in re.finditer(r"\b" + re.escape(name) + r"\s*\(", code):
        left = code.index("(", match.start())
        right = closing(source, left, "(", ")")
        if code[right + 1:].lstrip().startswith("{"):
            continue  # definition, not call
        args, begin, stack = [], left + 1, []
        for pos in range(begin, right):
            ch = code[pos]
            if ch in "([{":
                stack.append(ch)
            elif ch in ")]}":
                require(bool(stack), "unbalanced call arguments")
                stack.pop()
            elif ch == "," and not stack:
                args.append(source[begin:pos].strip())
                begin = pos + 1
        args.append(source[begin:right].strip())
        found.append(args)
    return found


def ifs(source):
    code = masked(source)
    result = []
    for match in re.finditer(r"\bif\s*\(", code):
        left = code.index("(", match.start())
        right = closing(source, left, "(", ")")
        start = right + 1
        while start < len(code) and code[start].isspace():
            start += 1
        if code[start] == "{":
            end = closing(source, start) + 1
        else:
            stack = []
            end = None
            for pos in range(start, len(code)):
                ch = code[pos]
                if ch in "([{":
                    stack.append(ch)
                elif ch in ")]}":
                    require(bool(stack), "unbalanced statement")
                    stack.pop()
                elif ch == ";" and not stack:
                    end = pos + 1
                    break
            require(end is not None, "unterminated statement")
        result.append((source[left + 1:right], source[start:end]))
    return result


def guarded(source, condition, statements):
    return any(norm(cond) == norm(condition) and
               all(norm(statement) in norm(part) for statement in statements)
               for cond, part in ifs(source))


def conditions(source):
    validator = function(source, "ICRValidateMaterial")
    entries = ifs(validator)
    early = next((cond for cond, part in entries if norm(part) == "return;"), None)
    publish = next((cond for cond, part in entries if norm(part) == "ICRReload();"), None)
    require(early is not None and publish is not None, "validator decision extraction failed")
    return early, publish


def contracts(source):
    start = function(source, "ICRStartReload")
    reload = function(source, "ICRReload")
    validate = function(source, "ICRValidateMaterial")
    install = function(source, "ICRInstall")
    visible = function(source, "ICRVisible")
    identified = function(source, "ICRHasVisibleHost")
    report = function(source, "ICRReport")
    frames = function(source, "ICRFramesValid")
    state = source.split("@implementation ICRState", 1)[1].split("@end", 1)[0]
    reconcile = body(state, r"-\s*\(void\)\s*reconcileNow\s*\{")
    restore = body(state, r"-\s*\(void\)\s*restore\s*\{")
    nstart, nvalidate, nreload = map(norm, (start, validate, reload))
    early, publish = conditions(source)
    gate = calls(reconcile, "ICRGate")
    changed = calls(start, "ICRSettingsChanged")
    restore_calls = calls(reconcile, "ICRNeedsRestore")
    expected_restore = ["self.pendingRestore", "self.element == expectedElement",
                        "self.role == expectedRole", "ICRCurrent == expectedSnapshot",
                        "ICRPresentationAllowed(ICRForeground, ICRVisible(host))"]
    background = body(install, r"for\s*\([^{}]*UIApplicationDidEnterBackgroundNotification[^{}]*\)\s*\{")
    diagnostics = calls(source, "ICRReport")
    allowed_reasons = {
        '@"hook-signature-unavailable"', '@"hook-original-unavailable"',
        '@"source-read-unavailable; recovery scheduled"',
        '@"material-read-unavailable; recovery scheduled"',
        '@"material-decode-unavailable; recovery scheduled"',
        '@"source-notify-unavailable; polling enabled"',
        '@"library-notify-unavailable; polling enabled"',
    }
    checks = {}
    def check(name, value):
        checks[name] = bool(value)
    check("presentation gate keeps identity and attachment independent",
          len(gate) == 1 and list(map(norm, gate[0])) == list(map(norm, [
              '[settings[@"enabled"] boolValue]', '[settings[@"recordingEnabled"] boolValue]',
              'ICRCurrent.frames != nil', 'identity',
              'ICRPresentationAllowed(ICRForeground, ICRVisible(host))', 'ICRVisible(host)'])) and
          guarded(reconcile, '!ICRGate(' + ', '.join(gate[0]) + ')', ['[self restore];', 'return;']))
    check("identified host still requires recording identity and binding",
          all(norm(s) in norm(reconcile) for s in (
              'BOOL identity = self.element && ICRMatches(self.element, scene)',
              'ICRSceneSlotOwner(l.host == host, r.host == host)',
              '(l.host == host || r.host == host)',
              'ICRNativeClass(host) == NSClassFromString(@"SBSystemApertureSceneElementAccessoryView")')))
    check("detached hidden or transparent hosts are not visible",
          all(norm(s) in norm(visible) for s in ('!view.window', 'view.bounds.size.width <= 0',
              'view.bounds.size.height <= 0', 'v = v.superview', 'v.hidden', '!isfinite(v.alpha)', 'v.alpha <= .001')))
    check("background polling requires an identified visible host",
          norm('state.element && ICRMatches(state.element, state.role != ICRShortcut) && ICRVisible(host)') in norm(identified))
    check("background event reconciles instead of revoking visible host",
          'ICRForeground=NO;' in norm(background) and 'ICRVisit(NO);' in norm(background) and
          'ICRVisit(YES)' not in norm(background) and 'ICRCurrent=nil' not in norm(background))
    check("activation reloads and transition checks use presentation policy",
          'ICRForeground=YES;ICRReload();' in norm(install) and
          norm('ICRPresentationAllowed(ICRForeground, ICRVisible(state.host))') in norm(function(source, 'ICRTransition')))
    check("busy revoke is pending until native setter exits",
          guarded(restore, 'self.busy', ['self.pendingRestore = YES;', 'return;']) and
          len(restore_calls) == 2 and all(list(map(norm, args)) == list(map(norm, expected_restore)) for args in restore_calls) and
          sum(norm(cond) == norm('ICRNeedsRestore(' + ', '.join(expected_restore) + ')') and
              '[selfrestore];' in norm(part) for cond, part in ifs(reconcile)) == 2 and
          norm(reconcile).rfind('ICRNeedsRestore(') > norm(reconcile).rfind('self.busy=NO;'))
    check("reload retires pending generation before coalescing",
          '++ICRGeneration;' in nreload and 'if(ICRReloadQueued)return;' in nreload and
          nreload.index('++ICRGeneration;') < nreload.index('if(ICRReloadQueued)return;') and
          'ICRReloadQueued=YES;' in nreload and '40*NSEC_PER_MSEC' in nreload and
          'dispatch_get_main_queue()' in nreload and 'ICRCurrent=nil' not in nreload)
    check("reload is single flight and drains pending work",
          'if(ICRLoading||!ICRReloadQueued)return;' in nstart and
          'ICRReloadQueued=NO;ICRLoading=YES;' in nstart and 'ICRLoading=NO;' in nstart and
          'if(ICRReloadQueued)ICRStartReload();' in nstart)
    preflight = [part for cond, part in ifs(start) if norm(cond) in ('!sameSelection', '!same')]
    check("pre-read and pre-decode revoke only captured generation",
          len(preflight) == 2 and all(guarded(part, 'ICRAcceptGeneration(generation, ICRGeneration)',
              ['ICRCurrent = nil;', 'ICRVisit(YES);']) for part in preflight) and
          nstart.index('if(!sameSelection)') < nstart.index('ICDecorationReadMaterial(') and
          nstart.index('if(!same)') < nstart.index('ICDecorationPrepareAsset('))
    check("settings are read twice off main around material decode",
          len(calls(start, 'ICReadDecorations')) == 2 and
          nstart.index('dispatch_async(ICRQueue,') < nstart.index('ICReadDecorations()') <
          nstart.index('ICDecorationPrepareAsset(') < nstart.rindex('ICReadDecorations()') and
          norm('BOOL stableSettings = settings && finalSettings && [settings isEqual:finalSettings];') in nstart)
    check("fast catch-up requires two readable distinct settings",
          len(changed) == 1 and list(map(norm, changed[0])) == list(map(norm, [
              'settings != nil', 'finalSettings != nil', '[settings isEqual:finalSettings]'])) and
          guarded(start, 'changedSettings', ['ICRReload();']) and
          'if(![settingsisEqual:finalSettings])' not in nstart)
    check("only validated frames enter the one-entry cache",
          norm('BOOL assetValid = ICRFramesValid(asset.frames);') in nstart and
          guarded(start, 'assetValid', ['ICRCachedAsset = asset;']) and
          len(re.findall(r'\bICRCachedAsset\s*=', masked(source))) == 1 and
          norm('ICDecorationPrepareAsset(uuid, data, ICRCachedAsset)') in nstart)
    check("frame validator rejects empty malformed or unbounded frames",
          all(norm(s) in norm(frames) for s in ('!frames.images.count', 'frames.images.count > 160',
              'frames.keyTimes.count != frames.images.count + 1', '!isfinite(frames.duration)',
              'frames.duration <= 0', 'frames.duration > 3600', 't <= previous',
              '[end doubleValue] == 1.0')))
    check("snapshot and successful completion require stable valid material",
          norm('ICRSnapshot *snapshot = stableSettings && enabled && assetValid ?') in nstart and
          norm('BOOL complete = stableSettings && (!enabled || !uuid.length || assetValid);') in nstart)
    check("publication and retry schedule require current generation",
          guarded(start, 'ICRAcceptGeneration(generation, ICRGeneration)', [
              'ICRLastSettings = finalSettings;', 'ICRCurrent = snapshot;', 'ICRVisit(NO);',
              'ICRReadFailures = complete ? 0 : MIN(ICRReadFailures + 1, (NSUInteger)5);',
              'ICRNextValidation = CACurrentMediaTime() + ICRRetryDelay((unsigned)ICRReadFailures);']))
    check("IO and decode failures schedule bounded retry not fast reload",
          norm('ICRReadFailures = complete ? 0 : MIN(ICRReadFailures + 1, (NSUInteger)5);') in nstart and
          norm('ICRNextValidation = CACurrentMediaTime() + ICRRetryDelay((unsigned)ICRReadFailures);') in nstart and
          all(norm(s) in nstart for s in ('if (!settings || !finalSettings)',
              'else if (enabled && uuid.length && !data)', 'else if (enabled && uuid.length && !assetValid)')) and
          len(calls(start, 'ICRReload')) == 1)
    check("validator runs with nil current and visible inactive host",
          norm(early) == norm('ICRValidationLoading || ICRLoading || ICRReloadQueued || '
              '!ICRPresentationAllowed(ICRForeground, ICRHasVisibleHost()) || '
              'CACurrentMediaTime() < ICRNextValidation'))
    check("validator serializes and throttles its own source reads",
          all(norm(s) in nvalidate for s in ('ICRValidationLoading = YES;',
              'ICRValidationLoading = NO;', 'ICRNextValidation = CACurrentMediaTime() + 2;',
              'ICRSnapshot *snapshot = ICRCurrent;', 'NSDictionary *lastSettings = ICRLastSettings;',
              'NSUInteger generation = ICRGeneration;', 'dispatch_async(ICRQueue,',
              'dispatch_async(dispatch_get_main_queue(),')))
    check("lost enable or selection notify recovered by reading settings without snapshot",
          norm('NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;') in nvalidate and
          len(calls(validate, 'ICReadDecorations')) == 1 and
          norm('BOOL sameSettings = settings && [settings isEqual:lastSettings];') in nvalidate and
          nvalidate.index('ICReadDecorations()') < nvalidate.index('snapshot&&sameSettings?'))
    check("temporary IO or changed bytes invalidate but unchanged material does not reload",
          norm('NSData *current = snapshot && sameSettings ? ICDecorationReadMaterial(snapshot.settings[@"recordingSelectedID"]) : nil;') in nvalidate and
          norm('BOOL valid = sameSettings && (!snapshot || (current && [current isEqualToData:snapshot.material]));') in nvalidate and
          len(calls(validate, 'ICRReload')) == 1 and 'ICRCurrent=nil' not in nvalidate and
          'ICDecorationPrepareAsset(' not in nvalidate and 'ICRFramesValid(' not in nvalidate)
    check("nil snapshot after decode failure still requests selected enabled material",
          norm('BOOL needsMaterial = !snapshot && [settings[@"enabled"] boolValue] && '
               '[settings[@"recordingEnabled"] boolValue] && [settings[@"recordingSelectedID"] length];') in nvalidate)
    check("validator rejects stale generation and snapshot before requesting reload",
          norm(publish) == norm('ICRAcceptGeneration(generation, ICRGeneration) && ICRCurrent == snapshot && (!valid || needsMaterial)'))
    check("polling remains scheduled independently of snapshot and notify status",
          norm('NSTimer *validation = [NSTimer timerWithTimeInterval:2 repeats:YES') in norm(install) and
          norm('[NSRunLoop.mainRunLoop addTimer:validation forMode:NSRunLoopCommonModes];') in norm(install) and
          len(calls(install, 'ICRValidateMaterial')) == 1)
    for status, notification, token, reason in (
        ('sourceStatus', 'ICDecorationsChangedNotification', 'ICRNotifyToken', 'source'),
        ('libraryStatus', 'ICSettingsNotification', 'ICRLibraryNotifyToken', 'library'),
    ):
        check(reason + " notification registration status checked with polling fallback",
              norm('uint32_t ' + status + ' = notify_register_dispatch(' + notification + '.UTF8String, &' + token + ',') in norm(install) and
              guarded(install, status + ' != NOTIFY_STATUS_OK', [token + ' = -1;',
                  'ICRReport(@"' + reason + '-notify-unavailable; polling enabled");']) and
              any(len(args) == 4 and norm(args[0]) == notification + '.UTF8String' and
                  norm(args[2]) == 'dispatch_get_main_queue()' and
                  norm(args[3]) == '^(__unusedinttoken){ICRReload();}'
                  for args in calls(install, 'notify_register_dispatch')))
    check("diagnostics bounded to three occurrences per fixed reason on main",
          guarded(report, '!NSThread.isMainThread', ['return;']) and
          guarded(report, 'count >= 3', ['return;']) and 'counts[reason]=@(count+1);' in norm(report) and
          calls(report, 'NSLog') == [['@"[IslandCanvas recording] %@"', 'reason']])
    check("diagnostics never interpolate identifiers settings paths or material",
          len(diagnostics) <= len(allowed_reasons) and len(diagnostics) >= 5 and
          all(len(args) == 1 and args[0] in allowed_reasons for args in diagnostics) and
          len(calls(source, 'NSLog')) == 2 and
          any(list(map(norm, args)) == ['@"[IslandCanvas recording] hook-count=%u/5"', 'ICRInstalledHooks']
              for args in calls(source, 'NSLog')))
    return checks


def replace_tokens(source, old, new, occurrence=0):
    """Replace token spans, tolerating whitespace and ignoring comments."""
    def spans(text):
        return list(TOKENS.finditer(masked(text, strings=False)))
    haystack, needle = spans(source), spans(old)
    values = [token[0] for token in haystack]
    wanted = [token[0] for token in needle]
    hits = [i for i in range(len(values) - len(wanted) + 1)
            if values[i:i + len(wanted)] == wanted]
    require(len(hits) > occurrence, "mutation fixture missing: " + old)
    pos = hits[occurrence]
    return source[:haystack[pos].start()] + new + source[haystack[pos + len(wanted) - 1].end():]


def scoped_replace(source, name, old, new, occurrence=0):
    original = function(source, name)
    replacement = replace_tokens(original, old, new, occurrence)
    return source.replace(original, replacement, 1)


def method_replace(source, name, old, new, occurrence=0):
    original = body(source.split('@implementation ICRState', 1)[1].split('@end', 1)[0],
                    r'-\s*\(void\)\s*' + name + r'\s*\{')
    replacement = replace_tokens(original, old, new, occurrence)
    return source.replace(original, replacement, 1)


def portable_source(source):
    match = re.search(r'//\s*BEGIN PORTABLE RECORDING HELPERS\b([\s\S]*?)//\s*END PORTABLE RECORDING HELPERS\b', source)
    require(match is not None, 'portable recording helper region missing')
    # Extract only exercised definitions; unrelated helpers must not cause
    # -Wunused-function errors or be hidden by suppressing compiler warnings.
    names = ('ICRIdentifier', 'ICRGate', 'ICRPresentationAllowed',
             'ICRRetryDelay', 'ICRSettingsChanged', 'ICRAcceptGeneration',
             'ICRNeedsRestore')
    return '\n\n'.join(function(match[1], name) for name in names)


C_TESTS = r'''
#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "FAIL portable line %d: %s\n", __LINE__, #condition); return 1; \
} } while (0)

static int presentation_cases(void) {
    for (int active = 0; active <= 1; ++active) {
        for (int visible = 0; visible <= 1; ++visible) {
            CHECK(ICRPresentationAllowed(active, visible) == (active || visible));
            for (int identity = 0; identity <= 1; ++identity) {
                for (int attached = 0; attached <= 1; ++attached) {
                    CHECK(ICRGate(1, 1, 1, identity,
                        ICRPresentationAllowed(active, visible), attached) ==
                        (identity && (active || visible) && attached));
                }
            }
        }
    }
    const char *ids[] = {"ScreenReplayRecording", "systemApertureElementIdentifierScreenRecording"};
    for (int scene = 0; scene <= 1; ++scene) {
        int identity = ICRIdentifier(ids[scene], scene);
        CHECK(identity);
        CHECK(ICRGate(1, 1, 1, identity, ICRPresentationAllowed(0, 1), 1));
        CHECK(!ICRGate(1, 1, 1, identity, ICRPresentationAllowed(0, 1), 0));
        CHECK(!ICRGate(1, 1, 1, 0, ICRPresentationAllowed(0, 1), 1));
        CHECK(!ICRGate(1, 1, 1, identity, ICRPresentationAllowed(0, 0), 1));
    }
    CHECK(!ICRIdentifier("CameraRecording", 0));
    CHECK(!ICRIdentifier("systemApertureElementIdentifierMicrophone", 1));
    for (unsigned bits = 0; bits < 64; ++bits) {
        CHECK(ICRGate(!!(bits & 1), !!(bits & 2), !!(bits & 4),
                      !!(bits & 8), !!(bits & 16), !!(bits & 32)) == (bits == 63));
    }
    CHECK(!ICRNeedsRestore(0, 1, 1, 1, ICRPresentationAllowed(0, 1)));
    CHECK(ICRNeedsRestore(1, 1, 1, 1, ICRPresentationAllowed(0, 1)));
    CHECK(ICRNeedsRestore(0, 0, 1, 1, 1));
    CHECK(ICRNeedsRestore(0, 1, 0, 1, 1));
    CHECK(ICRNeedsRestore(0, 1, 1, 0, 1));
    CHECK(ICRNeedsRestore(0, 1, 1, 1, ICRPresentationAllowed(0, 0)));
    return 0;
}

static int retry_and_settings_cases(void) {
    const double delays[] = {2, 2, 4, 8, 16, 30, 30, 30};
    for (unsigned i = 0; i < sizeof(delays) / sizeof(delays[0]); ++i)
        CHECK(ICRRetryDelay(i) == delays[i]);
    CHECK(ICRRetryDelay(31) == 30);
    CHECK(ICRRetryDelay(32) == 30);
    CHECK(ICRRetryDelay(63) == 30);
    CHECK(ICRRetryDelay(UINT_MAX) == 30);
    for (int before = 0; before <= 1; ++before)
        for (int after = 0; after <= 1; ++after)
            for (int equal = 0; equal <= 1; ++equal)
                CHECK(ICRSettingsChanged(before, after, equal) ==
                      (before && after && !equal));
    CHECK(!ICRSettingsChanged(0, 0, 0)); /* nil/nil ObjC equality is false */
    CHECK(!ICRSettingsChanged(0, 1, 0));
    CHECK(!ICRSettingsChanged(1, 0, 0));
    CHECK(ICRSettingsChanged(1, 1, 0));
    CHECK(!ICRSettingsChanged(1, 1, 1));
    CHECK(ICRAcceptGeneration(0, 0));
    CHECK(ICRAcceptGeneration(ULONG_MAX, ULONG_MAX));
    CHECK(!ICRAcceptGeneration(7, 8));
    CHECK(!ICRAcceptGeneration(8, 7));
    return 0;
}

/* Deterministic decision fixtures, NOT Objective-C/UIKit/disk execution.
 * valid/needsMaterial inputs correspond to separately source-checked settings,
 * bytes and nil-snapshot derivations. The two decision functions themselves
 * use the verbatim production validator expressions, not a Python mirror. */
static int validator_cases(void) {
    int snapshot_a, snapshot_b;
    ICRGeneration = 17;
    ICRValidationLoading = ICRLoading = ICRReloadQueued = 0;
    ICRForeground = 0; visible_host = 1; now = 100; ICRNextValidation = 100;
    ICRCurrent = NULL;
    CHECK(!validator_blocked()); /* nil current + background visible host */
    visible_host = 0;
    CHECK(validator_blocked());
    ICRForeground = 1;
    CHECK(!validator_blocked());
    ICRForeground = 0; visible_host = 1;
    ICRValidationLoading = 1; CHECK(validator_blocked()); ICRValidationLoading = 0;
    ICRLoading = 1; CHECK(validator_blocked()); ICRLoading = 0;
    ICRReloadQueued = 1; CHECK(validator_blocked()); ICRReloadQueued = 0;
    ICRNextValidation = 102;
    CHECK(validator_blocked());
    now = 102;
    CHECK(!validator_blocked());
    /* Lost enable: previously disabled/no snapshot, new readable settings. */
    CHECK(validator_requests_reload(17, NULL, 0, 1));
    /* Temporary decode or material IO: same settings but nil current. */
    CHECK(validator_requests_reload(17, NULL, 1, 1));
    CHECK(!validator_requests_reload(17, NULL, 1, 0)); /* disabled/unselected */
    CHECK(validator_requests_reload(17, NULL, 0, 0)); /* unreadable settings */
    ICRCurrent = &snapshot_a;
    /* Lost selection, lost disable, unreadable material, or changed bytes. */
    CHECK(validator_requests_reload(17, &snapshot_a, 0, 0));
    /* Unchanged readable settings + exact material never reload. */
    for (int tick = 0; tick < 100; ++tick)
        CHECK(!validator_requests_reload(17, &snapshot_a, 1, 0));
    CHECK(!validator_requests_reload(16, &snapshot_a, 0, 0));
    CHECK(!validator_requests_reload(17, &snapshot_b, 0, 1));
    ICRCurrent = NULL;
    /* Recovery retries bounded intervals; nil/nil never schedules 40ms work.
     * The counter/deadline assignment and cache guard are source-checked. */
    for (unsigned failures = 1; failures <= 7; ++failures) {
        CHECK(!ICRSettingsChanged(0, 0, 0));
        ICRNextValidation = now + ICRRetryDelay(failures);
        CHECK(validator_blocked());
        now = ICRNextValidation - 0.01;
        CHECK(validator_blocked());
        now = ICRNextValidation;
        CHECK(!validator_blocked());
        CHECK(validator_requests_reload(17, NULL, 1, 1));
    }
    /* A later successful reload publishes frames; same next poll is a no-op. */
    ICRCurrent = &snapshot_b;
    CHECK(!validator_requests_reload(17, &snapshot_b, 1, 0));
    return 0;
}

int main(void) {
    if (presentation_cases() || retry_and_settings_cases() || validator_cases()) return 1;
    puts("PASS portable recording recovery predicates and exact validator decisions");
    return 0;
}
'''


def harness(source):
    early, publish = conditions(source)
    return ('#include <limits.h>\n#include <stdio.h>\n#include <string.h>\n' +
            portable_source(source) + r'''
static int ICRValidationLoading, ICRLoading, ICRReloadQueued, ICRForeground;
static int visible_host;
static double now, ICRNextValidation;
static unsigned long ICRGeneration;
static void *ICRCurrent;
static int ICRHasVisibleHost(void) { return visible_host; }
static double CACurrentMediaTime(void) { return now; }
static int validator_blocked(void) { return (''' + early + r'''); }
static int validator_requests_reload(unsigned long generation, void *snapshot,
                                     int valid, int needsMaterial) { return (''' + publish +
            '); }\n' + C_TESTS)


def compile_run(source, directory, label, opt, reject=False):
    cfile = directory / (label + '.c')
    exe = directory / (label + opt[-1])
    cfile.write_text(harness(source))
    compile_result = subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', opt,
                                     str(cfile), '-o', str(exe)], text=True, capture_output=True)
    require(compile_result.returncode == 0,
            'C compilation failed (' + label + ' ' + opt + '):\n' + compile_result.stderr)
    result = subprocess.run([str(exe)], text=True, capture_output=True)
    if reject:
        require(result.returncode > 0 and 'FAIL portable line' in result.stderr,
                'portable mutation escaped or crashed (' + label + ' ' + opt + '):\n' +
                result.stdout + result.stderr)
    else:
        require(result.returncode == 0,
                'portable execution failed (' + opt + '):\n' + result.stdout + result.stderr)
    print('PASS ' + ('portable mutation rejected: ' if reject else 'portable exact helper/decision execution: ') + label + ' ' + opt)


def source_mutations(source):
    """Reject intentional regressions using the SAME contracts as baseline."""
    changes = [
        ('remove presentation gate effect', 'presentation gate keeps identity and attachment independent',
         lambda s: method_replace(s, 'reconcileNow', 'if (!ICRGate(', 'if (NO && !ICRGate(')),
        ('remove last pending guard effect', 'busy revoke is pending until native setter exits',
         lambda s: method_replace(s, 'reconcileNow', 'if (ICRNeedsRestore(', 'if (NO && ICRNeedsRestore(', 1)),
        ('foreground-only gate', 'presentation gate keeps identity and attachment independent',
         lambda s: method_replace(s, 'reconcileNow',
             'ICRPresentationAllowed(ICRForeground, ICRVisible(host)), ICRVisible(host)',
             'ICRForeground, ICRVisible(host)')),
        ('identity bypass', 'presentation gate keeps identity and attachment independent',
         lambda s: method_replace(s, 'reconcileNow', 'ICRCurrent.frames != nil, identity,',
                                 'ICRCurrent.frames != nil, YES,')),
        ('attachment bypass', 'presentation gate keeps identity and attachment independent',
         lambda s: method_replace(s, 'reconcileNow',
             'ICRPresentationAllowed(ICRForeground, ICRVisible(host)), ICRVisible(host)',
             'ICRPresentationAllowed(ICRForeground, ICRVisible(host)), YES')),
        ('drop busy pending restore', 'busy revoke is pending until native setter exits',
         lambda s: method_replace(s, 'restore', 'self.pendingRestore = YES;', '')),
        ('drop last setter pending check', 'busy revoke is pending until native setter exits',
         lambda s: method_replace(s, 'reconcileNow', 'ICRNeedsRestore(self.pendingRestore,',
                                 'ICRNeedsRestore(0,', 1)),
        ('drop pending generation invalidation', 'reload retires pending generation before coalescing',
         lambda s: scoped_replace(s, 'ICRReload', '++ICRGeneration;', '')),
        ('drop pending coalescing gate', 'reload retires pending generation before coalescing',
         lambda s: scoped_replace(s, 'ICRReload', 'if (ICRReloadQueued) return;', '')),
        ('drop pending drain', 'reload is single flight and drains pending work',
         lambda s: scoped_replace(s, 'ICRStartReload', 'if (ICRReloadQueued) ICRStartReload();', '')),
        ('drop pre-read generation gate', 'pre-read and pre-decode revoke only captured generation',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'if (ICRAcceptGeneration(generation, ICRGeneration)) { ICRCurrent = nil; ICRVisit(YES); }',
             '{ ICRCurrent = nil; ICRVisit(YES); }')),
        ('drop pre-decode generation gate', 'pre-read and pre-decode revoke only captured generation',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'if (ICRAcceptGeneration(generation, ICRGeneration)) { ICRCurrent = nil; ICRVisit(YES); }',
             '{ ICRCurrent = nil; ICRVisit(YES); }', 1)),
        ('drop final generation publication gate', 'publication and retry schedule require current generation',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'if (ICRAcceptGeneration(generation, ICRGeneration)) { ICRLastSettings = finalSettings;',
             '{ ICRLastSettings = finalSettings;')),
        ('nil nil fast retry', 'fast catch-up requires two readable distinct settings',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'if (changedSettings) ICRReload();', 'if (![settings isEqual:finalSettings]) ICRReload();')),
        ('pretend unreadable settings readable', 'fast catch-up requires two readable distinct settings',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'ICRSettingsChanged(settings != nil, finalSettings != nil,', 'ICRSettingsChanged(YES, YES,')),
        ('cache invalid decoded asset', 'only validated frames enter the one-entry cache',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'if (assetValid) ICRCachedAsset = asset;', 'if (asset) ICRCachedAsset = asset;')),
        ('drop cache guard entirely', 'only validated frames enter the one-entry cache',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'if (assetValid) ICRCachedAsset = asset;', 'ICRCachedAsset = asset;')),
        ('40ms IO retry loop', 'IO and decode failures schedule bounded retry not fast reload',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'ICRNextValidation = CACurrentMediaTime() + ICRRetryDelay((unsigned)ICRReadFailures);',
             'ICRNextValidation = CACurrentMediaTime() + 0.04;')),
        ('erase failure counter', 'IO and decode failures schedule bounded retry not fast reload',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'ICRReadFailures = complete ? 0 : MIN(ICRReadFailures + 1, (NSUInteger)5);',
             'ICRReadFailures = 0;')),
        ('nil snapshot strands validator', 'validator runs with nil current and visible inactive host',
         lambda s: scoped_replace(s, 'ICRValidateMaterial',
             'if (ICRValidationLoading ||', 'if (!ICRCurrent || ICRValidationLoading ||')),
        ('background strands validator', 'validator runs with nil current and visible inactive host',
         lambda s: scoped_replace(s, 'ICRValidateMaterial',
             '!ICRPresentationAllowed(ICRForeground, ICRHasVisibleHost())', '!ICRForeground')),
    ]
    changes.extend([
        ('lost notify settings read removed', 'lost enable or selection notify recovered by reading settings without snapshot',
         lambda s: scoped_replace(s, 'ICRValidateMaterial',
             'NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;',
             'NSDictionary *settings = snapshot.settings;')),
        ('nil material failure ignored', 'temporary IO or changed bytes invalidate but unchanged material does not reload',
         lambda s: scoped_replace(s, 'ICRValidateMaterial',
             'current && [current isEqualToData:snapshot.material]', 'YES')),
        ('nil decoded snapshot never retries', 'nil snapshot after decode failure still requests selected enabled material',
         lambda s: scoped_replace(s, 'ICRValidateMaterial',
             'BOOL needsMaterial = !snapshot &&', 'BOOL needsMaterial = snapshot &&')),
        ('unchanged material always reloads', 'validator rejects stale generation and snapshot before requesting reload',
         lambda s: scoped_replace(s, 'ICRValidateMaterial', '(!valid || needsMaterial)', 'YES')),
        ('drop validator generation gate', 'validator rejects stale generation and snapshot before requesting reload',
         lambda s: scoped_replace(s, 'ICRValidateMaterial',
             'ICRAcceptGeneration(generation, ICRGeneration) && ICRCurrent == snapshot',
             'ICRCurrent == snapshot')),
        ('drop validator snapshot gate', 'validator rejects stale generation and snapshot before requesting reload',
         lambda s: scoped_replace(s, 'ICRValidateMaterial', 'ICRCurrent == snapshot &&', '')),
        ('ignore notification status', 'source notification registration status checked with polling fallback',
         lambda s: scoped_replace(s, 'ICRInstall', 'sourceStatus != NOTIFY_STATUS_OK', 'NO')),
        ('unbounded diagnostics', 'diagnostics bounded to three occurrences per fixed reason on main',
         lambda s: scoped_replace(s, 'ICRReport', 'if (count >= 3) return;', '')),
        ('private settings in diagnostic', 'diagnostics never interpolate identifiers settings paths or material',
         lambda s: scoped_replace(s, 'ICRStartReload',
             'ICRReport(@"source-read-unavailable; recovery scheduled")', 'ICRReport(finalSettings.description)')),
    ])
    for name, expected, mutate in changes:
        mutant = mutate(source)
        require(mutant != source, 'mutation made no change: ' + name)
        verdicts = contracts(mutant)
        require(expected in verdicts and not verdicts[expected], 'source mutation escaped: ' + name)
        print('PASS source mutation rejected: ' + name)
    return len(changes)


def main():
    source = SOURCE.read_text()
    checks = contracts(source)
    for name, ok in checks.items():
        print(('PASS' if ok else 'FAIL') + ' source contract: ' + name)
    require(all(checks.values()), 'recording recovery source contract failure')
    # Sanity-check extraction/normalization with comment braces and layout churn.
    fixture = 'static int probe(int x) { /* } */ const char *s="}"; if (x) { ++x; } return x; }'
    require(function(fixture, 'probe') == fixture, 'brace-aware extraction self-test')
    formatted = source.replace('ICRCurrent == snapshot', 'ICRCurrent /* } */\n ==\t snapshot')
    require(all(contracts(formatted).values()), 'contracts are whitespace/comment brittle')
    mutations = source_mutations(source)
    helper_mutants = (
        ('foreground-only', 'ICRPresentationAllowed', 'appActive || visibleHost', 'appActive && visibleHost'),
        ('drop-gate-identity', 'ICRGate', 'material && identity && foreground', 'material && (identity || !identity) && foreground'),
        ('uncapped-retry', 'ICRRetryDelay', 'failures >= 5 ? 30.0', 'failures >= 5 ? 32.0'),
        ('constant-retry', 'ICRRetryDelay', '(double)(1u << failures)', '(double)(2u + 0u * failures)'),
        ('nil-nil-change', 'ICRSettingsChanged', 'beforeReadable && afterReadable && !equal',
         '(beforeReadable || !beforeReadable) && (afterReadable || !afterReadable) && !equal'),
        ('drop-generation', 'ICRAcceptGeneration', 'captured == current',
         '(captured == current) || (captured != current)'),
        ('drop-pending', 'ICRNeedsRestore', 'pending || !sameElement',
         '(pending && !pending) || !sameElement'),
    )
    with tempfile.TemporaryDirectory(prefix='ic-recording-recovery-') as td:
        directory = Path(td)
        for opt in ('-O0', '-O2'):
            compile_run(source, directory, 'baseline', opt)
            for label, name, old, new in helper_mutants:
                mutant = scoped_replace(source, name, old, new)
                compile_run(mutant, directory, label, opt, reject=True)
    print('PASS recording recovery: {} source contracts; {} source mutations; '
          '{} portable mutation executions; baseline -O0/-O2. '
          'SOURCE/PORTABLE ONLY, not UIKit/device.'.format(len(checks), mutations, len(helper_mutants) * 2))


if __name__ == '__main__':
    main()
