#!/usr/bin/env python3
"""Source-level fail-closed recovery contracts for video preference UI."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
CONTROLLER=(ROOT/'prefs/ICVideoBackgroundController.m').read_text()

def method(source, signature):
    start=source.index(signature); opening=source.index('{',start); depth=0
    for pos in range(opening,len(source)):
        if source[pos]=='{': depth+=1
        elif source[pos]=='}':
            depth-=1
            if depth==0:return source[start:pos+1]
    raise AssertionError('unclosed '+signature)

def require(ok,message):
    if not ok: raise AssertionError(message)

def replace_in_method(source, signature, old, new):
    start=source.index(signature)
    block=method(source,signature)
    if old not in block: raise AssertionError('mutation target missing: '+old)
    return source[:start]+block.replace(old,new,1)+source[start+len(block):]

def validate(source):
    root=method(source,'- (void)reloadConfiguration')
    require('self.videoLoaded=NO;' in root,'read starts fail-closed')
    require('ICVideoBackgroundReadSettingsWithError(&readError)' in root,'read reports a reason')
    require('if (snapshot) {' in root and 'self.videoSnapshot=snapshot;' in root,'only successful reads replace the last-good snapshot')
    require('else {' in root and 'self.videoSnapshot=snapshot?:ICVideoBackgroundDefaults()' not in root,'failed read never fabricates defaults')
    specifiers=method(source,'- (NSMutableArray *)specifiers')
    require('self.videoLoaded' in specifiers and 'for (PSSpecifier *specifier' in specifiers,'static controls disabled until read succeeds')
    writer=method(source,'- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier')
    require('if(!self.videoLoaded)' in writer,'setter blocked while configuration unreadable')
    require('ICVideoBackgroundWriteSettings(patch,&writeError)' in writer,'writes use validated patch API')
    require('ok?ICVideoBackgroundReadSettingsWithError(&readError):nil' in writer,'successful write is separately verified')
    require('NSMutableDictionary *optimistic' not in writer,'unconfirmed settings never replace last-good state')
    require('if (!self || revision!=self.videoRevision) return;' in writer,'stale completion cannot alter UI or report stale errors')
    require('已保存，但无法验证配置' in writer and '保存失败：' in writer,'save and readback errors are distinct')
    library=method(source,'- (void)refreshMaterials')
    require('ICVideoBackgroundReadSettingsWithError(&readError)' in library,'library distinguishes configuration read')
    require('NSArray *items=settings?ICVideoBackgroundListMaterials(scope):nil;' in library,'list only attempted after settings read')
    require('if (!settings || !items)' in library,'configuration/library failures are separate from empty list')
    require('配置读取失败：' in library and '素材库读取失败' in library,'accurate error states')
    require('self.materials=items?:@[]' not in library,'failure cannot erase the last-good material list')
    require('当前只读，点右上角重试；也可返回。' in library,'failure is visible and recoverable')
    require('self.libraryError=nil;' in library and 'self.grid.backgroundView=self.materials.count?nil:[self emptyView];' in library,'only a verified empty list gets import empty-state')
    navigation=method(source,'- (void)updateNavigation')
    require('action:@selector(refreshMaterials)' in navigation and 'retry.enabled=!self.busy && !self.loadingMaterials;' in navigation,'explicit retry remains reachable')
    require('add.enabled=self.settings!=nil' in navigation,'import disabled without a verified settings snapshot')
    for signature,guard in (
        ('- (void)longPressGrid:', 'self.busy||!self.settings'),
        ('- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:', '!self.settings || self.busy'),
        ('- (void)writeSelection:', '!self.settings || self.busy'),
        ('- (void)confirmDeleteItem:', '!self.settings||self.busy')):
        require(guard in method(source,signature),signature+' is read-only until a successful refresh')

class VideoConfigReadUI(unittest.TestCase):
    def test_fail_closed_reads_keep_last_good_and_allow_retry(self):
        validate(CONTROLLER)
    def test_removing_each_critical_readonly_gate_is_rejected(self):
        mutations=(
            ('- (void)reloadConfiguration','self.videoLoaded=NO;','/* load gate removed */'),
            ('- (void)reloadConfiguration','self.videoSnapshot=snapshot;','/* last-good snapshot removed */'),
            ('- (void)refreshMaterials','if (!settings || !items)','if (0)'),
            ('- (void)updateNavigation','retry.enabled=!self.busy && !self.loadingMaterials;','retry.enabled=NO;'),
            ('- (void)writeSelection:','!self.settings || self.busy || self.editingMaterials','self.busy || self.editingMaterials'),
        )
        for signature,original,replacement in mutations:
            with self.subTest(method=signature,mutation=original):
                changed=replace_in_method(CONTROLLER,signature,original,replacement)
                with self.assertRaises(AssertionError): validate(changed)
if __name__=='__main__':unittest.main(verbosity=2)
