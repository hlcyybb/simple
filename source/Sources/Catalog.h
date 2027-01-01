#import <Foundation/Foundation.h>

@interface LCSVApp : NSObject {
    NSString *_name, *_bundleID, *_version, *_build, *_releaseNotes, *_summary, *_fullDescription, *_developer;
    NSString *_category, *_resolvedCategory;
    NSURL *_download, *_icon;
    NSDate *_updateDate;
    NSNumber *_size;
    NSArray<NSURL *> *_screenshots;
    NSArray<NSDictionary *> *_history;
@public
    // Perf caches, each validated against a snapshot of the
    // fields it was built from (apps are mutated during decode
    // merge, so a bare cached value could go stale).
    NSString *_searchHaystack, *_searchName, *_searchBundleID, *_searchDeveloper;
    NSString *_displayVersionCache, *_displayVersionVersion, *_displayVersionBuild;
    NSString *_suppressedKeyCache, *_suppressedKeyBundleID, *_suppressedKeyVersion, *_suppressedKeyBuild, *_suppressedKeyDownload;
}
@property(nonatomic,copy) NSString *name, *bundleID, *version, *summary, *fullDescription, *developer, *sourceName;
@property(nonatomic,copy) NSString *category;   // Batch395: source-provided category, may be empty
// Batch395: FD-style app category. Source field wins; otherwise
// keyword inference over name/bundleID/summary, cached per app.
- (NSString *)resolvedCategory;
@property(nonatomic,copy) NSString *build, *releaseNotes;
@property(nonatomic,strong) NSURL *download, *icon;
@property(nonatomic,copy) NSDate *updateDate;
@property(nonatomic,copy) NSNumber *size;
@property(nonatomic,copy) NSArray<NSURL *> *screenshots;
@property(nonatomic,copy) NSArray<NSDictionary *> *history;
- (NSComparisonResult)compareNewestFirst:(LCSVApp *)other;
- (BOOL)matches:(NSString *)query;
- (BOOL)isUpdateForVersion:(NSString *)version build:(NSString *)build;
- (NSString *)displayVersion;
@end

@interface LCSVCatalog : NSObject {
    NSString *_name;
    NSURL *_icon;
    NSArray<LCSVApp *> *_apps;
}
@property(nonatomic,copy) NSString *name;
@property(nonatomic,strong) NSURL *icon;
@property(nonatomic,copy) NSArray<LCSVApp *> *apps;
- (BOOL)hasSameContentAs:(LCSVCatalog *)other;
+ (instancetype)decode:(NSData *)data address:(NSURL *)address systemVersion:(NSString *)systemVersion error:(NSError **)error;
@end

NSError *LCSVError(NSString *message);
NSURL *LCSVAddress(NSString *input);
BOOL LCSVCompareVersions(NSString *left, NSString *right, NSComparisonResult *result);
NSString *LCSVDisplayVersion(NSString *version, NSString *build);
// Batch425 (user: 刚下载完马上提示更新/又更新不了): a feed
// claim (bundleID+version+build+download URL) proven false --
// the IPA inside is older than claimed, its ID differs, the
// link is dead (404), or the host cannot patch it (encrypted
// appex) -- is recorded once and never offered as an update
// again. A changed version or URL is a new claim and shows.
BOOL LCSVIsSuppressedUpdateClaim(LCSVApp *app);
// Bumped whenever a claim is suppressed, so result caches
// keyed on HasUpdate can tell their entry went stale.
NSUInteger LCSVSuppressedClaimsGeneration(void);
void LCSVSuppressUpdateClaim(LCSVApp *app);
