#!/usr/bin/env python3
"""Execute production ticket predicate and verify delayed-action wiring.
Not UIKit/PhotosUI lifecycle execution; run normally and with python3 -O.
"""
from pathlib import Path
import importlib.util, subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]
SOURCE=(ROOT/'prefs/ICVideoBackgroundController.m').read_text()
spec=importlib.util.spec_from_file_location('ui_read_contract',ROOT/'scripts/test-video-config-read-ui.py')
ui=importlib.util.module_from_spec(spec);spec.loader.exec_module(ui)
method=ui.method

def validate(source):
 def require(condition,message):
  if not condition:raise AssertionError(message)
 selection=method(source,'- (void)writeSelection:')
 require('ok?ICVideoBackgroundReadSettingsWithError(&readError):nil' in selection,'selection must verify successful save')
 require('self.selectedID=snapshot[key]?:@"";' in selection,'selected ID must come from verified readback')
 require('self.selectedID=identifier' not in selection,'no optimistic selected ID')
 require('[self materialReadOnly:message]' in selection and '已保存，但无法验证选择' in selection,'save/read failure must revoke edit')
 require('queuedMaterialTicket:generation scope:scope' in selection,'queued selection revoked before write')
 deletion=method(source,'- (void)confirmDeleteItem:')
 require(deletion.count('containsMaterialID:identifier')==2,'delete confirmation rechecks membership')
 require(deletion.count('materialTicket:ticket scope:scope')==2,'delete confirmation and completion must recheck original scope')
 require('queuedMaterialTicket:ticket scope:scope] && ICVideoBackgroundDeleteMaterial' in deletion,'queue revocation before delete')
 require('ICVideoBackgroundReadSettingsWithError(&readError)' in deletion,'delete must preflight readable config')
 for signature in ('- (void)presentPhotoPicker','- (void)presentDocumentPicker'):
  block=method(source,signature)
  require('!self.settings || self.busy' in block and 'self.materialPicker=picker' in block,'picker bound to readable snapshot')
  require('self.pickerGeneration=self.generation; self.pickerScope=self.activeScope;' in block,'picker original scope captured')
 for signature in ('- (void)picker:(PHPickerViewController *)picker didFinishPicking:', '- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:'):
  block=method(source,signature)
  require('self.pickerGeneration' in block and 'self.pickerScope' in block and '==self.materialPicker' in block,'picker callback must originate from owned picker')
  require('[self materialTicket:ticket scope:scope]' in block,'picker callback must honor revocation')
 for signature in ('- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:','- (void)importStableURL:'):
  block=method(source,signature)
  require('ICVideoBackgroundReadSettingsWithError(&readError)' in block and 'queuedMaterialTicket:ticket scope:scope' in block,'import preflight and queue cancellation')
  require(block.index('queuedMaterialTicket:ticket scope:scope')<block.index('ICVideoBackgroundImportAuthorizedURL('),'authorize before import')
  require('^{return [weakSelf authorizeMaterialCommit:ticket scope:scope];}' in block,'retain lease through transcode')
 photo=method(source,'- (void)picker:(PHPickerViewController *)picker didFinishPicking:')
 require(photo.index('self.busy=YES')<photo.index('[picker dismissViewControllerAnimated:'),'acquire busy before synchronous appearance')
 commit=method(source,'- (BOOL)authorizeMaterialCommit:')
 require(commit.count('queuedMaterialTicket:ticket scope:scope')==2,'recheck ticket around configuration read')
 require('ICVideoBackgroundReadSettingsWithError(NULL)!=nil' in commit,'final commit requires readable config')
 menu=method(source,'- (void)importOptions')
 require(menu.count('materialTicket:ticket scope:scope')==3,'each deferred menu action bound to original scope')
 lifecycle=method(source,'- (void)viewDidDisappear:(BOOL)animated')
 require('ownsPicker' in lifecycle and 'if (!ownsPicker)' in lifecycle,'own picker presentation must not revoke its ticket')
 require('++self.generation; self.settings=nil;' in lifecycle,'navigation invalidates previous readable snapshot')
 readonly=method(source,'- (void)materialReadOnly:')
 require('++self.generation;' in readonly and 'self.settings=nil' in readonly,'failure revokes every previous ticket')
 require('self.materials=' not in readonly and 'self.selectedID=' not in readonly,'read-only keeps last good display')

class MaterialActionContracts(unittest.TestCase):
 def test_delayed_action_wiring(self):validate(SOURCE)
 def test_negative_mutations_of_critical_barriers(self):
  for signature,old,new in (
   ('- (void)writeSelection:','self.selectedID=snapshot[key]?:@"";','self.selectedID=identifier;'),
   ('- (void)writeSelection:','[self materialReadOnly:message];','/* unsafe failure */'),
   ('- (void)confirmDeleteItem:','![self materialTicket:ticket scope:scope]','0'),
   ('- (void)presentPhotoPicker','self.materialPicker=picker','/* no owner */'),
   ('- (void)importStableURL:','queuedMaterialTicket:ticket scope:scope','queuedMaterialTicket:self.generation scope:scope'),
   ('- (void)materialReadOnly:','++self.generation;','/* stale ticket */'),
  ):
   with self.subTest(barrier=old):
    mutated=ui.replace_in_method(SOURCE,signature,old,new)
    with self.assertRaises(AssertionError):validate(mutated)
 def test_final_import_commit_guard_and_negative_removal(self):
  shared=(ROOT/'Shared/ICVideoBackground.m').read_text()
  def check(text):
   staged=method(text,'static NSString *ICVBImportStaged(')
   self.assertEqual(staged.count('authorization && !authorization()'),2)
   self.assertLess(staged.index('authorization && !authorization()'),staged.index('ICVBOpenRoot('))
   guard=staged.index('if (valid && authorization && !authorization())')
   self.assertLess(staged.index('ICVBOptimizeMovie('),guard)
   self.assertLess(guard,staged.index('linkat(root,chosenStage'))
   self.assertIn('valid=NO;',staged[guard:staged.index('linkat(root,chosenStage')])
   self.assertIn('if(!result){(void)unlinkat(root,stage',staged)
   api=method(text,'void ICVideoBackgroundImportAuthorizedURL(')
   self.assertIn('ICVBImportStaged(stable,scope,guard,&error)',api)
  check(shared)
  broken=shared.replace('valid && authorization && !authorization()','valid && 0')
  with self.assertRaises(AssertionError):check(broken)
 def test_production_ticket_predicate_normal_and_optimized(self):
  helper=method(SOURCE,'static int ICVBMaterialTicketValid(')
  main=r'''
int main(void){
 for(int readable=0;readable<=1;readable++)for(unsigned long long generation=0;generation<5;generation++)
 for(unsigned long long ticket=0;ticket<5;ticket++)for(long scope=0;scope<7;scope++)for(long requested=0;requested<7;requested++){
  int expected=readable && generation==ticket && scope==requested;
  if(ICVBMaterialTicketValid(readable,generation,ticket,scope,requested)!=expected)return 1;
 }
 if(ICVBMaterialTicketValid(1,0,~0ULL,1,1))return 2;
 return 0;
}
'''
  with tempfile.TemporaryDirectory() as td:
   source=Path(td)/'ticket.c';source.write_text(helper+'\n'+main)
   for opt in ('-O0','-O2'):
    binary=Path(td)/('ticket'+opt[2:])
    subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,str(source),'-o',str(binary)],check=True)
    subprocess.run([str(binary)],check=True,timeout=10)
if __name__=='__main__':unittest.main(verbosity=2)
