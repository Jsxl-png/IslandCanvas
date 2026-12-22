#!/usr/bin/env python3
"""Recording compact-right source contracts and verbatim portable C checks.

These are static/portable helper tests, not UIKit, SpringBoard or device tests.
"""
from pathlib import Path
import re, subprocess, tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'src/ICRecordingDecorations.m').read_text()
RIGHT = (ROOT / 'Shared/ICRecordingRightStore.m').read_text()
PREFS = (ROOT / 'prefs/ICDecorationsListController.m').read_text()
LEGACY_STATE = SOURCE.split('@implementation ICRState', 1)[1].split('- (void)dealloc', 1)[0]
RIGHT_STATE = SOURCE.split('@implementation ICRRightState', 1)[1].split('@implementation ICRState', 1)[0]


def block(source, name):
    match = re.search(r'\b' + re.escape(name) + r'\([^;{}]*\)\s*\{', source)
    if not match:
        match = re.search(r'-\s*\([^)]*\)\s*' + re.escape(name) + r'\s*\{', source)
    if not match:
        raise ValueError(name)
    brace = source.index('{', match.start())
    depth = 0
    for token in re.finditer(r"@?\"(?:\\.|[^\"\\])*\"|//[^\n]*|/\*[\s\S]*?\*/|[{}]", source[brace:]):
        if token[0] == '{': depth += 1
        elif token[0] == '}':
            depth -= 1
            if not depth: return source[match.start():brace + token.end()]
    raise ValueError(name)


checks = {
    'legacy recording reload still reads only legacy selected material':
        'NSDictionary *settings = ICRIsActor() ? ICReadDecorations() : nil;' in block(SOURCE, 'ICRStartReload') and
        'NSString *uuid = settings[@"recordingSelectedID"];' in block(SOURCE, 'ICRStartReload') and
        'ICRightRead()' not in block(SOURCE, 'ICRStartReload'),
    'compact right has its own independent preference domain and selection':
        'com.jsxl.islandcanvas.recordingright' in RIGHT and
        'recordingRightSelectedID' in RIGHT and
        'recordingRightEnabled' in RIGHT and
        'ICRightRead()' in SOURCE and 'ICRightWrite' not in SOURCE,
    'right route is pill minimal-only and refuses aliasing left leading':
        'ICRRightCompactBinding' in SOURCE and 'ICRMatches(element, NO)' in block(SOURCE, 'ICRRightCompactBinding') and
        'minimal.host' in block(SOURCE, 'ICRRightCompactBinding') and 'leading.host == host' in block(SOURCE, 'ICRRightCompactBinding') and
        'ICRCompactRightSlot(host != nil, leading.host == host)' in block(SOURCE, 'ICRRightCompactBinding') and
        'ICRRightRefreshElement(self);' in block(SOURCE, 'ICRPillMinimal') and
        'ICRRightRefreshElement(self);' not in block(SOURCE, 'ICRSceneMinimal'),
    'control center scene hooks remain on legacy route only':
        'ICRBind(self, result, ICRLeft, &ICRLeadingKey)' in block(SOURCE, 'ICRSceneLeading') and
        'ICRBind(self, result, ICRRight, &ICRMinimalKey)' in block(SOURCE, 'ICRSceneMinimal') and
        'ICRight' not in block(SOURCE, 'ICRSceneLeading') and 'ICRight' not in block(SOURCE, 'ICRSceneMinimal'),
    'right profile requires both preexisting recording master gates':
        all(x in block(SOURCE, 'ICRRightAuthorizationAllows') for x in
            ('recordingRightEnabled', 'recording[@"enabled"]', 'recording[@"recordingEnabled"]', 'uuid.length != 0')) and
        'ICRRightSnapshotAllowed(expected)' in block(RIGHT_STATE, 'reconcileNow') and
        'ICRRoleActive(NO, ICRForeground' in block(SOURCE, 'reconcileNow'),
    'right store and material are double-read before immutable snapshot publish':
        (lambda b: b.index('ICRightRead()') < b.index('ICDecorationReadMaterial(uuid)') <
         b.index('ICDecorationPrepareAsset(uuid, data, ICRRightCachedAsset)') <
         b.index('finalRight = finalActor ? ICRightRead()') < b.index('BOOL bytesStable') <
         b.index('ICRRightCurrent = snapshot;'))(block(SOURCE, 'ICRRightStartReload')),
    'right revoke fences independent decode generation before retiring host':
        (lambda b: b.index('++ICRRightGeneration') < b.index('ICRRightCurrent = nil') < b.index('ICRRightVisit(YES)'))(
            block(SOURCE, 'ICRRightRevokeCurrent')) and
        'if (ICRAcceptGeneration(generation, ICRRightGeneration))' in block(SOURCE, 'ICRRightStartReload'),
    'right authorization check uses isolated queues and profile comparison':
        all(x in block(SOURCE, 'ICRRightCheckAuthorization') for x in
            ('ICRightRead()', 'ICReadDecorations()', 'ICRRightAuthorizationAllows', 'ICRRightGeneration', 'ICRRightCurrent == snapshot')) and
        all(x in SOURCE for x in ('ICRRightQueue = dispatch_queue_create', 'ICRRightControlQueue = dispatch_queue_create',
                                  'ICRRightValidationQueue = dispatch_queue_create')),
    'right notification and shared-library edits trigger right reload':
        'notify_register_dispatch(ICRecordingRightChangedNotification.UTF8String' in SOURCE and
        'ICRRightReload();' in block(SOURCE, 'ICRInstall') and
        'ICRecordingRightChangedNotification.UTF8String' in block(SOURCE, 'ICRInstall'),
    'same-host legacy minimal state yields to right profile':
        'if (!scene && ICRRightClaimsHost(host)) { [self restore]; return; }' in LEGACY_STATE and
        'ICRRightState *right = objc_getAssociatedObject(object, &ICRRightStateKey);' in block(SOURCE, 'ICRObservedImage'),
    'right overlay prepares before hiding and restores only its owned placeholder':
        (lambda b: b.index('self.overlay.frames = expected.frames') < b.index('host addSubview:self.overlay') <
         b.index('self.ownsImage = YES') < b.index('host).image = self.transparent'))(block(SOURCE, 'reconcileNow')) and
        '((UIImageView *)host).image == self.transparent' in block(SOURCE, 'restoreNow') and
        '((UIImageView *)host).image = self.savedImage' in block(SOURCE, 'restoreNow'),
    'right setting controls contain no left/control-center scale keys':
        all(k not in RIGHT for k in ('recordingRightShortcutScale', 'recordingRightCCLeftScale', 'recordingRightCCRightScale')) and
        '灵动岛缩小录屏右侧' in (ROOT / 'prefs/Resources/RecordingRight.plist').read_text() and
        'recordingRightSelectedID' in PREFS,
    'right collapse retry is bounded, identity-fenced, and layout-driven':
        all(x in block(SOURCE, 'ICRRightTransition') for x in
            ('static const int waits[] = {0, 32, 150, 400, 1000, 2000}',
             'ICRRightCurrent == snapshot', 'ICRRightGeneration == generation',
             'ICRRightSnapshotAllowed(snapshot)', 'ICRRightCompactBinding(currentElement, &currentBound)',
             'currentBound == currentHost')) and
        'ICRRightTransition(right);' in block(SOURCE, 'ICRObservedLayout') and
        'ICRRightTransition(right);' in block(SOURCE, 'ICRObservedMove') and
        'ICRRightCancelTransition(state);' in block(SOURCE, 'ICRRightRetire'),
}
for name, ok in checks.items(): print(('PASS' if ok else 'FAIL') + ': ' + name)
if not all(checks.values()): raise SystemExit('right recording runtime contracts failed')

helpers = re.search(r'// BEGIN PORTABLE RECORDING HELPERS\n([\s\S]*?)// END PORTABLE RECORDING HELPERS', SOURCE)
if not helpers: raise SystemExit('portable helpers missing')
harness = '#include <assert.h>\n#include <math.h>\n#include <string.h>\n' + helpers.group(1) + r'''
int main(void) {
 assert(ICRCompactRightSlot(1,0));
 assert(!ICRCompactRightSlot(0,0));
 assert(!ICRCompactRightSlot(1,1));
 assert(ICRRightDirection(1,0)==1);
 assert(ICRRightDirection(0,1)==-1);
 assert(ICRRightDirection(1,1)==-1);
 assert(ICRRightDirection(0,0)==0);
 assert(ICRCaptureImage(1,1,0)==0);
 assert(ICRCaptureImage(1,0,0)==1);
 assert(ICRAcceptGeneration(8,8));
 assert(!ICRAcceptGeneration(8,9));
 return 0;
}
'''
with tempfile.TemporaryDirectory(prefix='ic-recording-right-') as td:
    src = Path(td) / 'test.c'; src.write_text(harness)
    for opt in ('-O0','-O2'):
        exe = Path(td) / ('test' + opt[-1])
        subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror','-Wno-unused-function',opt,str(src),'-lm','-o',str(exe)],check=True)
        subprocess.run([str(exe)],check=True)
        print('PASS portable right helpers ' + opt)
print(f'PASS {len(checks)} right runtime source contracts')
