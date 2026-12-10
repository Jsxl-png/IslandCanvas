// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>

/// UIKit child controller; all disk import/thumbnail work is performed off the main queue.
@interface ICLibraryController : UITableViewController
/// Main-thread API. Defaults to NO (current compact island); YES selects only expandedSelectedID.
/// Configure before presentation; later changes invalidate in-flight selection reads.
@property(nonatomic) BOOL expandedSelection;
@end

/// Installs one process-lifetime Darwin observer, forwarding changes on the main queue.
FOUNDATION_EXPORT NSNotificationName const ICPrefsLibraryDidChangeNotification;
FOUNDATION_EXPORT void ICInstallPreferencesObserver(void);
