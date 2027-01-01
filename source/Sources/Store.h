#import "Catalog.h"
#import "Installed.h"

typedef void (^LCSVLoadResult)(LCSVCatalog *catalog, NSData *bytes, NSError *error);

@interface LCSVStore : NSObject
+ (instancetype)shared;
+ (void)commitAtHostStartup;
@property(nonatomic,readonly) NSArray<NSString *> *addresses;
@property(nonatomic,readonly,copy) NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed;
@property(nonatomic,readonly,getter=isScanningInstalled) BOOL scanningInstalled;
+ (BOOL)isBuiltinAddress:(NSString *)address;
- (NSString *)nameFor:(NSString *)address;
- (LCSVCatalog *)catalogFor:(NSString *)address;
- (NSString *)aliasFor:(NSString *)address;
- (NSString *)errorFor:(NSString *)address;
- (BOOL)isLoading:(NSString *)address;
- (void)load:(NSString *)address refresh:(BOOL)refresh;
// Cancel queued/in-flight fetches for a source (disabled or
// removed); a later load starts fresh.
- (void)cancelLoad:(NSString *)address;
// One synchronized snapshot {catalogs, errors, loading,
// aliases} so a rebuild does not lock + re-read defaults
// once per source.
- (NSDictionary<NSString *, id> *)stateSnapshot;
- (void)refreshInstalledApps;
// Batch427: entry path -- scan only when never scanned or an
// app-list change (install/uninstall) marked it dirty, so
// entering the source page no longer rescans every time.
- (void)refreshInstalledAppsIfNeeded;
// Batch424: completion runs on the main queue after the scan
// result has been published (never discarded), with the
// published snapshot. Callers that need a before/after baseline
// must use this instead of reading `installed` right after
// refreshInstalledApps (that read the pre-scan snapshot).
- (void)refreshInstalledAppsWithCompletion:(void (^)(NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed))completion;
- (void)check:(NSString *)address completion:(LCSVLoadResult)completion;
- (NSError *)saveOld:(NSString *)old next:(NSString *)next alias:(NSString *)alias catalog:(LCSVCatalog *)catalog bytes:(NSData *)bytes;
- (void)remove:(NSString *)address;
- (void)setAlias:(NSString *)alias for:(NSString *)address;
- (void)setOrder:(NSArray<NSString *> *)order;
@end
extern NSNotificationName const LCSVStoreChanged;
NSArray<NSURL *> *LCSVInstalledDirectories(void);
