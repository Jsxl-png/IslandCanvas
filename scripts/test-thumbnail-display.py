#!/usr/bin/env python3
"""Display handoff contracts + actual C admission/identity timelines, not UIKit execution."""
from pathlib import Path
import subprocess, tempfile, unittest
R = Path(__file__).resolve().parents[1]

class ThumbnailDisplay(unittest.TestCase):
    def test_both_controllers_bind_on_display_and_visible_refill(self):
        for name, cell, assets, request in [
            ('ICLibraryController.m','ICCoverCell','assets','requestThumbnailForAsset'),
            ('ICDecorationMaterialController.m','ICDMMaterialCell','materials','requestThumbnail')]:
            with self.subTest(controller=name):
                s=(R/'prefs'/name).read_text()
                start=s.index('- (void)bindThumbnailToCell:')
                end=s.index('\n- (void)',start+1)
                bind=s[start:end]
                for fragment in [f'isKindOfClass:{cell}.class','[cell.representedID isEqualToString:uuid]',
                                 '[self.thumbnails objectForKey:uuid]', 'cell.cover.image = image',
                                 '[cell setNeedsLayout]', f'[self {request}:asset]']:
                    self.assertIn(fragment,bind)
                self.assertLess(bind.index('cell.representedID'),bind.index('cell.cover.image'))
                start=s.index('- (void)tableView:(UITableView *)tableView willDisplayCell:')
                display=s[start:s.index('\n- (void)',start+1)]
                for fragment in ['tableView != self.tableView', 'path.section != 1',
                                 f'(NSUInteger)path.row >= self.{assets}.count', 'bindThumbnailToCell:']:
                    self.assertIn(fragment,display)
                start=s.index('- (void)requestVisibleThumbnails {')
                refill=s[start:s.index('\n- (void)',start+1)]
                self.assertIn('indexPathsForVisibleRows',refill)
                self.assertIn('bindThumbnailToCell:',refill)
                self.assertNotIn('reloadData',bind+display+refill)
                self.assertNotIn('ICWriteSettings',bind+display+refill)
    def test_existing_c_helpers_under_display_timelines(self):
        source=r'''
#include "ICLibraryLoadingLogic.h"
#include <stdio.h>
#include <stdlib.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"line %d\n",__LINE__); exit(1); } } while(0)
static int display(int row, int represented, int cached) {
    return cached && ICLLVisibleCellIdentityMatches(row==represented, row==represented, 1);
}
int main(void) {
    // Retained prepared cell: completion is offscreen, display receives cache hit.
    CHECK(!ICLLVisibleCellIdentityMatches(1,1,0)); CHECK(display(4,4,1));
    // Reused cell must never receive a previous UUID's image.
    CHECK(!display(4,8,1)); CHECK(!display(4,4,0));
    for (size_t limit=12;limit<=16;limit+=4) {
        CHECK(!ICLLCanScheduleThumbnail(1,limit,limit));
        CHECK(ICLLCanScheduleThumbnail(1,limit-1,limit));
        CHECK(!ICLLCanScheduleThumbnail(0,0,limit));
        // More rows than each NSCache hint; evicted rows must be admitted again.
        for(int row=0;row<320;row++) {
            CHECK(display(row,row,1)); CHECK(!display(row,row+1,1));
            CHECK(ICLLCanScheduleThumbnail(1,0,limit));
        }
    }
    int old=1, current=2;
    CHECK(ICLLThumbnailTicketIsCurrent(3,3,&current,&current,1));
    CHECK(!ICLLThumbnailTicketIsCurrent(2,3,&old,&current,1));
    CHECK(!ICLLThumbnailTicketIsCurrent(3,3,&current,&current,0));
    CHECK(!ICLLThumbnailRetryDue(10,12)); CHECK(ICLLThumbnailRetryDue(12,12));
    puts("display/admission/reuse timelines PASS (C helpers, not UIKit)");
}
'''
        with tempfile.TemporaryDirectory() as d:
            p=Path(d);(p/'probe.c').write_text(source)
            for opt in ('-O0','-O2'):
                subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror',opt,
                                '-I'+str(R/'prefs'),str(p/'probe.c'),'-o',str(p/'probe')],check=True)
                subprocess.run([str(p/'probe')],check=True)

if __name__ == '__main__': unittest.main()
