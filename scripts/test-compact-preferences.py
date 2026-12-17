#!/usr/bin/env python3
"""UI resource and production controller contracts, not UIKit/device execution."""
from pathlib import Path
import plistlib
import unittest
R=Path(__file__).resolve().parents[1]
def page(n):return plistlib.loads((R/'prefs/Resources'/f'{n}.plist').read_bytes())
class CompactPane(unittest.TestCase):
 def test_home_is_navigation_without_compact_keys(self):
  home=page('Root'); self.assertFalse(any('key' in x for x in home['items']))
  routes=[('Compact','右侧波形独立设置','ICCompactListController','Compact'),('Expanded','展开波形独立设置','ICExpandedListController','Expanded'),
          ('ExpandedAlbumStyle','展开专辑独立设置','ICExpandedAlbumStyleListController','ExpandedAlbumStyle'),('AlbumStyle','专辑样式独立设置','ICAlbumStyleListController','AlbumStyle'),
          ('RecordingStyle','录屏样式独立设置','ICRecordingStyleListController','RecordingStyle'),('VideoBackgroundHome','视频背景独立设置','ICVideoBackgroundHomeController','VideoBackgroundHome')]
  links=[x for x in home['items'] if x.get('cell')=='PSLinkCell']
  self.assertEqual([(x['detail'],x['label'],x['ICHomeIcon']) for x in links],
                   [(controller,title,icon) for name,title,controller,icon in routes] +
                   [('ICNotificationFlightListController','通知弹幕独立设置','NotificationFlight')])
  for name,title,controller,icon in routes:
   with self.subTest(page=name):self.assertEqual(page(name)['title'],'视频背景' if name=='VideoBackgroundHome' else title)
  nf=(R/'prefs/ICNotificationFlightListController.m').read_text()
  self.assertIn('self.title=@"通知弹幕独立设置"',nf)
  visible_literals=__import__('re').findall(r'@"([^"]*)"',nf)
  self.assertTrue(visible_literals)
  self.assertFalse(any('saoqiang' in text.lower() for text in visible_literals))
  self.assertIn('com.jsxl.islandcanvas.notificationflight',nf)
  self.assertTrue((R/'prefs/Resources/NotificationFlight/ListIcon.png').is_file())
  self.assertTrue((R/'prefs/Resources/NotificationFlight/avatar.png').is_file())
  self.assertFalse(any('ICSymbol' in x for x in home['items']))
  self.assertFalse(any('action' in x for x in home['items']))
  self.assertNotIn('视频背景素材库',str(home))
  self.assertNotIn('Filza',str(home))
  self.assertNotIn('录屏与专辑独立设置',str(home))
  self.assertFalse((R/'prefs/Resources/Decorations.plist').exists())
  self.assertEqual(home['title'],'鹏的灵动岛跳舞')
 def test_page_uses_old_keys_without_migration_or_auto_enable(self):
  p=page('Compact');self.assertEqual(p['title'],'右侧波形独立设置')
  items=[x for x in p['items'] if 'key' in x]
  original=['enabled','mode','speed','size','opacity','fitMode','showWhenPaused','rotateArtwork','rotationDuration','offsetX','offsetY']
  keys=[x['key'] for x in items]
  self.assertEqual([k for k in keys if k in original],original)
  self.assertEqual({k for k in keys if k not in original},{'albumSyncPlayback','albumHeartbeatEnabled','albumHeartbeatSpeed'})
  original_items={x['key']:x for x in items if x['key'] in original}
  self.assertEqual([original_items[k]['default'] for k in original],[False,1,1,28,1,0,False,False,8,0,0])
  self.assertEqual(items[0]['label'],'启用缩小态替换')
  self.assertIs(items[0]['default'],False)
  self.assertFalse(any(x['key'].startswith(('expanded','recording')) for x in items))
  for x in items:
   if x['key'] in original:
    self.assertNotIn('defaults',x)
   else:
    self.assertEqual(x['defaults'],'com.jsxl.islandcanvas.decorations')
   self.assertNotIn('dependsOn',x)
   self.assertEqual(x['get'],'readPreferenceValue:')
   self.assertEqual(x['set'],'setPreferenceValue:specifier:')
 def test_controller_reuses_store_and_compact_selection(self):
  s=(R/'prefs/ICRootListController.m').read_text();h=(R/'prefs/ICRootListController.h').read_text()
  self.assertIn('ICCompactListController : ICRootListController',h)
  c=s.split('@implementation ICCompactListController',1)[1]
  self.assertIn('self.title = @"右侧波形独立设置"',c)
  self.assertIn('loadSpecifiersFromPlistName:@"Compact" target:self',c)
  self.assertIn('return [super specifiers]',c)
  self.assertNotRegex(c,r'ICWriteSettings|ICWriteDecorations|setPreferenceValue:|selectedID|expandedSelection')
  lib=s.split('- (void)openLibrary {',1)[1].split('\n@end',1)[0]
  self.assertIn('library.expandedSelection = NO;',lib)
 def test_original_sliders_and_modes_not_reinterpreted_as_background(self):
  p=page('Compact');items={x['key']:x for x in p['items'] if 'key' in x}
  ranges={'speed':(.25,4),'size':(16,64),'opacity':(0,1),'rotationDuration':(2,30),'offsetX':(-120,120),'offsetY':(-60,160)}
  for k,b in ranges.items():self.assertEqual((items[k]['min'],items[k]['max']),b)
  self.assertEqual(items['mode']['validValues'],[1]);self.assertEqual(items['mode']['validTitles'],['仅原生'])
  self.assertEqual(items['fitMode']['validValues'],[0,1])
  self.assertFalse((R/'prefs/Resources/BackgroundStyle.plist').exists())
  self.assertIn('不改黑底',str(p))
 def test_resource_and_class_required_in_both_packages(self):
  s=(R/'scripts/check-package.py').read_text()
  self.assertIn("'Compact.plist'",s)
  self.assertIn("b'ICCompactListController'",s)
  self.assertIn('for binary in macho_slices(prefs.read_bytes())',s)
if __name__=='__main__':unittest.main(verbosity=2)
