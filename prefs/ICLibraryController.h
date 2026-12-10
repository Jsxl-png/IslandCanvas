// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>

/// UIKit child controller; all disk import/thumbnail work is performed off the main queue.
@interface ICLibraryController : UITableViewController
@end

/// Installs one process-lifetime Darwin observer, forwarding changes on the main queue.
FOUNDATION_EXPORT NSNotificationName const ICPrefsLibraryDidChangeNotification;
FOUNDATION_EXPORT void ICInstallPreferencesObserver(void);
