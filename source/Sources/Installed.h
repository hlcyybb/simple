#import <Foundation/Foundation.h>

@class LCSVApp;

@interface LCSVInstalledVersion : NSObject {
    NSString *_version, *_build;
    NSURL *_bundleURL;
}
@property(nonatomic,copy,readonly) NSString *version, *build;
@property(nonatomic,readonly,copy) NSURL *bundleURL;
- (NSString *)displayVersion;
@end

NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *LCSVReadInstalledApps(NSArray<NSURL *> *directories);
NSString *LCSVInstalledVersionText(NSArray<LCSVInstalledVersion *> *versions);
BOOL LCSVHasUpdate(LCSVApp *app, NSArray<LCSVInstalledVersion *> *versions);

// Batch419 (user: 应用页只显示最新版一个应用,全部页有作者源
// 只显示作者源): one record per bundle -- author-source records
// win outright when present, latest version/build within the
// winning pool.
NSArray<LCSVApp *> *LCSVPreferredApps(NSArray<LCSVApp *> *apps);
NSArray<LCSVApp *> *LCSVPreferredUpdates(NSArray<LCSVApp *> *apps, NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed);
// Batch424: ordered fallback candidates per bundleID for updates
// (author-source pool first, then other sources, newest first
// within each pool). AppUpdater retries the next candidate with
// the same version/build when a download 404s or fails checks;
// the preferred/display choice above is unchanged.
NSDictionary<NSString *, NSArray<LCSVApp *> *> *LCSVUpdateCandidates(NSArray<LCSVApp *> *apps, NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed);
