// SPDX-License-Identifier: MIT
#import <UIKit/UIKit.h>

/// UIKit child controller; all disk import/thumbnail work is performed off the main queue.
@interface ICLibraryController : UITableViewController
/// Main-thread scope flags, set before presentation: compact, generic expanded, or expanded right waveform.
@property(nonatomic) BOOL expandedSelection;
@property(nonatomic) BOOL expandedRightSelection;
@end

/// Installs one process-lifetime Darwin observer, forwarding changes on the main queue.
FOUNDATION_EXPORT NSNotificationName const ICPrefsLibraryDidChangeNotification;
FOUNDATION_EXPORT void ICInstallPreferencesObserver(void);
