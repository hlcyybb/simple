#import "Installed.h"

NSDictionary *LCSVReadUpdatePlist(NSURL *url);
BOOL LCSVWriteUpdatePlist(NSDictionary *plist, NSURL *url, NSError **error);
NSDictionary *LCSVTargetSnapshot(NSURL *target);
NSDictionary *LCSVUpdateSettings(NSDictionary *snapshot);
NSURL *LCSVUpdateWorkspace(NSURL *applications);
// Batch424: same activation, with the rejection reason recorded
// (identity/inode mismatch detail) instead of a bare NO.
BOOL LCSVActivateUpdateWithReason(NSURL *work, NSURL *applications, NSDictionary *receipt, NSString **reason);
