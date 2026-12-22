#!/usr/bin/env python3
"""Focused 0.1.11 homepage regression checks; no UIKit/device execution."""
from pathlib import Path
import plistlib
import unittest
ROOT=Path(__file__).resolve().parents[1]
class Homepage011(unittest.TestCase):
    def test_nine_links_keep_existing_order_and_add_expanded_right_entry(self):
        root=plistlib.loads((ROOT/'prefs/Resources/Root.plist').read_bytes())
        links=[item for item in root['items'] if item.get('cell')=='PSLinkCell']
        self.assertEqual([x['label'] for x in links],['右侧波形独立设置','展开波形独立设置','展开态右侧音波独立设置','展开专辑独立设置','专辑样式独立设置','录屏样式独立设置','录屏右侧独立设置','视频背景独立设置','通知弹幕独立设置'])
        self.assertEqual([(x['detail'],x['ICHomeIcon']) for x in links],[('ICCompactListController','Compact'),('ICExpandedListController','Expanded'),('ICExpandedRightListController','ExpandedRight'),('ICExpandedAlbumStyleListController','ExpandedAlbumStyle'),('ICAlbumStyleListController','AlbumStyle'),('ICRecordingStyleListController','RecordingStyle'),('ICRecordingRightListController','RecordingRight'),('ICVideoBackgroundListController','VideoBackground'),('ICNotificationFlightListController','NotificationFlight')])
    def test_status_card_has_seven_live_states_not_hardcoded_green(self):
        s=(ROOT/'prefs/ICHomeStatusCell.h').read_text()
        for label in ('缩小态','展开态','展专辑','录屏点','专辑','视频背景','通知弹幕'):
            self.assertIn('@"'+label+'"',s)
        for key in ('settings[@"enabled"]','settings[@"expandedEnabled"]','d[@"albumExpandedEnabled"]','d[@"recordingEnabled"]','d[@"albumModuleEnabled"]','video[@"enabled"]','ICHomeNotificationEnabled()'):
            self.assertIn(key,s)
        self.assertIn('known?@"●":@"?"',s)
        self.assertIn('on ? UIColor.systemMintColor : UIColor.lightGrayColor',s)
        self.assertIn('@IC_BUILD_VERSION',s)
    def test_requested_footer_and_store_localization(self):
        root=plistlib.loads((ROOT/'prefs/Resources/Root.plist').read_bytes())
        footers=[x.get('footerText','') for x in root['items']]
        self.assertIn('各模块独立启用；导入或选材不会自动开启。',footers)
        self.assertIn('0.1.11 · Pgg · MIT',footers)
        control=dict(line.split(': ',1) for line in (ROOT/'control').read_text().splitlines() if ': ' in line)
        self.assertIn('灵动岛',control['Description'])
        self.assertNotIn('Custom Dynamic Island',control['Description'])
if __name__=='__main__': unittest.main(verbosity=2)
