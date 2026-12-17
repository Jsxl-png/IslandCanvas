// SPDX-License-Identifier: MIT
#import "ICVideoBackgroundController.h"

@implementation ICControlCenterVideoController
- (NSString *)videoSettingsResourceName { return @"ControlCenterVideoBackground"; }
- (NSString *)videoSettingsTitle { return @"控制中心视频背景独立设置"; }
- (void)openControlCenterLibrary {
    [self.navigationController pushViewController:[[ICVideoBackgroundLibraryController alloc]
        initWithScope:ICVideoBackgroundLibraryScopeControlCenter] animated:YES];
}
- (void)openControlCenterMaterialDirectory {
    [ICVideoBackgroundLibraryController openDirectoryForScope:ICVideoBackgroundLibraryScopeControlCenter
        presentingFrom:self];
}
@end
