#import "Store.h"

extern NSNotificationName const LCSVAppUpdateChanged;

@interface LCSVAppUpdater : NSObject
+ (instancetype)shared;
+ (void)activateAtHostStartup;
@property(nonatomic,readonly) BOOL busy, signerUnavailable;
@property(nonatomic,readonly,copy) NSString *status;
- (BOOL)canPrepareUpdate:(LCSVApp *)app;
- (NSArray<LCSVApp *> *)availableUpdates:(NSArray<LCSVApp *> *)apps;
// Batch423 (user: 删除自动更新/点击更新或者全部更新,下载完
// 后台自动安装): manual only -- nothing starts on its own.
- (void)start:(NSArray<LCSVApp *> *)apps;
// Batch421 (user: 下载,更新,为什么没有进度显示/加上/修改):
// per-app progress for the list rows. Returns
// @{@"fraction": @(-1..1), @"stage": @"下载"} or nil when the
// app has no download/update in flight. -1 = indeterminate
// (extracting/signing without a measurable fraction).
- (NSDictionary *)progressForBundleID:(NSString *)bundleID;
// Batch423: failure stays on the row (button flips back and
// the reason shows under the name), not only in the footer.
- (NSString *)failureForBundleID:(NSString *)bundleID;
// New install / history version: download once here with
// progress, then hand the local IPA to the host installer
// from our own Documents/SimpleInstalls folder (Inbox is a
// system folder -- creating it failed with no permission).
// One download only -- never pre-download + host re-download.
- (void)installApp:(LCSVApp *)app downloadURL:(NSURL *)url label:(NSString *)label;
@end
