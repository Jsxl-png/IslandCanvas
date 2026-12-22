// SPDX-License-Identifier: MIT
#import "ICRootListController.h"

/// Independent expanded-island preferences; inherits the safe slider and refresh lifecycle.
@interface ICExpandedListController : ICRootListController
- (void)showExpandedRuntimeStatus;
- (void)openLibrary;
- (void)openRightLibrary;
@end

@interface ICExpandedRightListController : ICExpandedListController
@end
