#import "Store.h"
#import "HiwikiSource.h"
#import <CommonCrypto/CommonDigest.h>
#import <zlib.h>
#import <UIKit/UIKit.h>

static NSString *const hostKey = @"SimpleSourceURLs";
// Batch381 integration: host-added sources live in
// LCAltStoreSourceURLs; merge both on read, write both on
// save/remove so neither list loses a source.
static NSString *const hostNativeKey = @"LCAltStoreSourceURLs";
static NSString *const settingsKey = @"LCSourceView.settings";
// Batch419 (user: 进入源页24小时后台刷新一次,其他进入手动
// 刷新,24小时为每天晚上24点,只一次,失败不重试): automatic
// refresh is calendar based, not a rolling 24h timer. The first
// entry on a new day (after 24:00) refreshes each source once in
// the background; the attempt day is recorded up front, so a
// failure does not retry that day and later entries that day use
// the cache until the user refreshes manually. Manual refresh
// also records the day. Per-source, so a source added/enabled
// later still gets its first load.
static NSString *const autoRefreshDaysKey = @"SimpleSourceAutoRefreshDays";
static NSString *TodayStamp(void) {
    // Cached per calendar day; the formatter only runs on
    // the first call after midnight.
    static NSDateFormatter *f;
    static NSString *stamp;
    static NSDate *stampDate;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"yyyy-MM-dd";
    });
    @synchronized (f) {
        NSDate *now = NSDate.date;
        if (!stamp || ![NSCalendar.currentCalendar isDate:stampDate inSameDayAsDate:now]) {
            stamp = [f stringFromDate:now];
            stampDate = now;
        }
        return stamp;
    }
}
// --- Debounced defaults writes (validators / refresh days /
// saved names): updated in memory immediately, persisted in
// one batch shortly after; flushed on background/terminate
// so the loss window is a hard crash only, and even then the
// consequence is one extra conditional fetch.
static NSMutableDictionary *PendingDefaultsWrites(void) {
    static NSMutableDictionary *pending;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pending = [NSMutableDictionary new];
        void (^flush)(NSNotification *) = ^(NSNotification *note) {
            NSDictionary *batch;
            @synchronized (pending) {
                batch = pending.copy;
                [pending removeAllObjects];
            }
            for (NSString *key in batch) {
                id value = batch[key];
                if (value == NSNull.null)
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
                else
                    [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
            }
        };
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:nil usingBlock:flush];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillTerminateNotification
            object:nil queue:nil usingBlock:flush];
    });
    return pending;
}
static void QueueDefaultsWrite(NSString *key, id value) {
    NSMutableDictionary *pending = PendingDefaultsWrites();
    BOOL schedule;
    @synchronized (pending) {
        schedule = pending.count == 0;
        pending[key] = value ?: NSNull.null;
    }
    if (!schedule) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        NSDictionary *batch;
        @synchronized (pending) {
            batch = pending.copy;
            [pending removeAllObjects];
        }
        for (NSString *pendingKey in batch) {
            id pendingValue = batch[pendingKey];
            if (pendingValue == NSNull.null)
                [NSUserDefaults.standardUserDefaults removeObjectForKey:pendingKey];
            else
                [NSUserDefaults.standardUserDefaults setObject:pendingValue forKey:pendingKey];
        }
    });
}
// Refresh-day stamps live in memory; defaults is only the
// persistence layer (was: full dictionary read per source
// per rebuild, full write per source per refresh).
static NSMutableDictionary *RefreshDays(void) {
    static NSMutableDictionary *days;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        days = [[NSUserDefaults.standardUserDefaults
                 dictionaryForKey:autoRefreshDaysKey] mutableCopy]
               ?: [NSMutableDictionary new];
    });
    return days;
}
static BOOL AutoRefreshDue(NSString *address) {
    @synchronized (RefreshDays()) {
        return ![RefreshDays()[address] isEqualToString:TodayStamp()];
    }
}
// Batch420 (user: 进源页缓存不刷新不然会卡,只有手动刷新一起
// 刷新,刷新只刷新更新的,后台自动/全自动): entry shows the
// disk cache immediately and never blocks on the network. The
// once-a-day background refresh is judged by the cache file's
// date, not only by the stamp: a cache already from today means
// no fetch (upgrading no longer triggers a full refresh), a
// cache from before today (crossed 24:00) fetches once in the
// background, failure is stamped up front and not retried that
// day. Manual refresh fetches every enabled source together.
// Fetches are conditional (ETag/Last-Modified): 304 or identical
// bytes keep the existing cache untouched.
static NSString *const validatorsKey = @"SimpleSourceValidators";
static NSMutableDictionary *AllValidators(void) {
    static NSMutableDictionary *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        all = [[NSUserDefaults.standardUserDefaults
                dictionaryForKey:validatorsKey] mutableCopy]
              ?: [NSMutableDictionary new];
    });
    return all;
}
static NSDictionary *ValidatorsFor(NSString *address) {
    @synchronized (AllValidators()) { return AllValidators()[address]; }
}
static void SaveValidators(NSString *address, NSHTTPURLResponse *http) {
    NSString *etag = http.allHeaderFields[@"ETag"] ?: http.allHeaderFields[@"Etag"];
    NSString *modified = http.allHeaderFields[@"Last-Modified"];
    if (!etag.length && !modified.length) return;
    NSMutableDictionary *entry = [NSMutableDictionary new];
    if (etag.length) entry[@"etag"] = etag;
    if (modified.length) entry[@"modified"] = modified;
    NSDictionary *snapshot;
    @synchronized (AllValidators()) {
        if ([AllValidators()[address] isEqualToDictionary:entry]) return;
        AllValidators()[address] = entry;
        snapshot = AllValidators().copy;
    }
    QueueDefaultsWrite(validatorsKey, snapshot);
}
static void ClearValidators(NSString *address) {
    NSDictionary *snapshot;
    @synchronized (AllValidators()) {
        if (!AllValidators()[address]) return;
        [AllValidators() removeObjectForKey:address];
        snapshot = AllValidators().copy;
    }
    QueueDefaultsWrite(validatorsKey, snapshot);
}
static BOOL IsToday(NSDate *date) {
    return date && [NSCalendar.currentCalendar isDateInToday:date];
}
static void MarkRefreshedToday(NSString *address) {
    NSString *today = TodayStamp();
    NSDictionary *snapshot;
    @synchronized (RefreshDays()) {
        if ([RefreshDays()[address] isEqualToString:today]) return;
        RefreshDays()[address] = today;
        snapshot = RefreshDays().copy;
    }
    QueueDefaultsWrite(autoRefreshDaysKey, snapshot);
}
static void ClearRefreshedDay(NSString *address) {
    NSDictionary *snapshot;
    @synchronized (RefreshDays()) {
        if (!RefreshDays()[address]) return;
        [RefreshDays() removeObjectForKey:address];
        snapshot = RefreshDays().copy;
    }
    QueueDefaultsWrite(autoRefreshDaysKey, snapshot);
}
NSNotificationName const LCSVStoreChanged = @"LCSourceView.storeChanged";

@interface NSObject (LCSVHostAppGroup)
+ (NSURL *)appGroupPath;
@end

static NSUserDefaults *Defaults(void) { return NSUserDefaults.standardUserDefaults; }
static NSDictionary *Settings(void) {
    // aliasFor: used to re-read + copy this dictionary for
    // every source in every signature/rebuild. The raw value
    // is still read fresh each time and compared, so a host
    // write is never masked; only the downstream churn is cut.
    static NSDictionary *cached;
    static id cachedRaw;
    id raw = [Defaults() dictionaryForKey:settingsKey];
    @synchronized (Defaults()) {
        if (raw == cachedRaw && cached) return cached;
        if (cached && [raw isEqualToDictionary:cached]) {
            cachedRaw = raw;
            return cached;
        }
        cachedRaw = raw;
        cached = raw ?: @{};
        return cached;
    }
}
static NSString *const lastSyncedKey = @"SimpleSourceLastSynced";
// Batch424: dual-key merge with deletion-wins. The host UI
// edits LCAltStoreSourceURLs, Simple writes both. Union-merge
// resurrected sources the host deleted. Now: an address in the
// last-synced set missing from either list was deleted there
// and stays deleted (tombstone in settings); an address in
// only one list that was never synced is a fresh add from that
// side. Re-adding in Simple clears the tombstone. Hiwiki is
// exempt (built-in, always written back).
static NSArray *Tombstones(void) {
    return Settings()[@"deletedSources"] ?: @[];
}
static NSArray *HostAddresses(void) {
    NSArray *own = [Defaults() stringArrayForKey:hostKey] ?: @[];
    NSArray *native = [Defaults() stringArrayForKey:hostNativeKey] ?: @[];
    NSArray *synced = [Defaults() stringArrayForKey:lastSyncedKey];
    // addresses is read several times per rebuild; the merge
    // below (with its write-back checks) only reruns when one
    // of its inputs actually changed. Inputs are read fresh
    // and compared, so host edits are picked up immediately.
    static NSArray *cachedInputs, *cachedResult;
    NSArray *inputs = @[own, native, synced ?: NSNull.null, Tombstones()];
    @synchronized (Defaults()) {
        if (cachedResult && [cachedInputs isEqualToArray:inputs])
            return cachedResult.copy;
    }
    NSMutableOrderedSet *live = [NSMutableOrderedSet new];
    if (!synced) {
        [live addObjectsFromArray:own];
        [live addObjectsFromArray:native];
    } else {
        NSSet *ownSet = [NSSet setWithArray:own], *nativeSet = [NSSet setWithArray:native];
        NSSet *syncedSet = [NSSet setWithArray:synced];
        for (NSString *address in own) {
            if ([syncedSet containsObject:address] && ![nativeSet containsObject:address]) continue;
            [live addObject:address];
        }
        for (NSString *address in native) {
            if ([syncedSet containsObject:address] && ![ownSet containsObject:address]) continue;
            [live addObject:address];
        }
    }
    NSMutableArray *tombstones = Tombstones().mutableCopy;
    NSSet *tombstoneSet = [NSSet setWithArray:tombstones];
    BOOL tombChanged = NO;
    for (NSString *address in live.array.copy) {
        if ([address containsString:@"git.hiwiki.org"]) continue;   // built-in exempt
        if ([tombstoneSet containsObject:address]) [live removeObject:address];
    }
    // Deletions discovered by reconciliation become tombstones
    // so a stale write-back of either list cannot resurrect.
    if (synced) {
        for (NSString *address in synced) {
            if (![address containsString:@"git.hiwiki.org"] &&
                ![live containsObject:address] && ![tombstoneSet containsObject:address]) {
                [tombstones addObject:address]; tombChanged = YES;
            }
        }
    }
    NSArray *result = live.array;
    if (![own isEqualToArray:result] || ![native isEqualToArray:result] ||
        ![synced isEqualToArray:result]) {
        [Defaults() setObject:result forKey:hostKey];
        [Defaults() setObject:result forKey:hostNativeKey];
        [Defaults() setObject:result forKey:lastSyncedKey];
    }
    if (tombChanged) {
        NSMutableDictionary *settings = Settings().mutableCopy;
        settings[@"deletedSources"] = tombstones;
        [Defaults() setObject:settings forKey:settingsKey];
    }
    @synchronized (Defaults()) {
        // Cache against the post-write inputs so the next read
        // hits even though this call reconciled the lists.
        cachedInputs = @[result, result, result,
                         tombChanged ? tombstones : Tombstones()];
        cachedResult = result;
    }
    return result;
}
static void HostAddressesSave(NSArray *urls) {
    [Defaults() setObject:urls forKey:hostKey];
    [Defaults() setObject:urls forKey:hostNativeKey];
    [Defaults() setObject:urls forKey:lastSyncedKey];
}
static void SetTombstone(NSString *address, BOOL deleted) {
    NSMutableDictionary *settings = Settings().mutableCopy;
    NSMutableArray *tombstones = [settings[@"deletedSources"] mutableCopy] ?: [NSMutableArray new];
    if (deleted) { if (![tombstones containsObject:address]) [tombstones addObject:address]; }
    else [tombstones removeObject:address];
    settings[@"deletedSources"] = tombstones;
    [Defaults() setObject:settings forKey:settingsKey];
}
// Batch417: the Hiwiki iOS directory page itself is a source
// link in Simple. The page is HTML, not an AltStore feed, so
// its converted catalog (168 apps, 2026-12-30) is embedded and
// served for this address instead of fetching the page.
// Batch418 (user: 把这个源内置,不可删除): it is a built-in
// source -- always present in addresses, remove: refuses it,
// and its address cannot be edited away.
static NSString *const hiwikiAddress = @"https://git.hiwiki.org/zh-CN/platform/ios";
static BOOL IsHiwikiAddress(NSString *address) {
    NSString *text = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    while ([text hasSuffix:@"/"]) text = [text substringToIndex:text.length - 1];
    return [text isEqualToString:hiwikiAddress] ||
           [text isEqualToString:@"https://git.hiwiki.org/en/platform/ios"];
}
static NSData *HiwikiCatalogData(void) {
    static NSData *data;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableData *out = [NSMutableData dataWithLength:262144];
        uLongf outLen = out.length;
        if (uncompress(out.mutableBytes, &outLen, kSimpleHiwikiZ, sizeof kSimpleHiwikiZ) == Z_OK) {
            out.length = outLen;
            data = out;
        }
    });
    return data;
}

static NSString *SystemVersion(void) {
    NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
    return [NSString stringWithFormat:@"%ld.%ld.%ld", (long)version.majorVersion, (long)version.minorVersion, (long)version.patchVersion];
}

NSArray<NSURL *> *LCSVInstalledDirectories(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *documents = [files URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSMutableArray *directories = [NSMutableArray new];
    if (documents) [directories addObject:[documents URLByAppendingPathComponent:@"Applications" isDirectory:YES]];
    Class sharedUtils = NSClassFromString(@"LCSharedUtils");
    NSURL *group = [sharedUtils respondsToSelector:@selector(appGroupPath)] ? [sharedUtils appGroupPath] : nil;
    if (!group) group = [files containerURLForSecurityApplicationGroupIdentifier:@"group.com.SideStore.SideStore"];
    if (group) [directories addObject:[group URLByAppendingPathComponent:@"LiveContainer/Applications" isDirectory:YES]];
    return directories;
}

static NSURL *CacheURL(NSString *address, BOOL native) {
    NSData *utf8 = [address dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(utf8.bytes, (CC_LONG)utf8.length, hash);
    NSMutableString *name = [NSMutableString string];
    for (unsigned i = 0; i < sizeof hash; i++) [name appendFormat:@"%02x", hash[i]];
    NSURL *root = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [root URLByAppendingPathComponent:native ? @"AltStoreSourceCache" : @"LCSourceView"];
    return [dir URLByAppendingPathComponent:[name stringByAppendingString:@".json"]];
}

static NSString *DataHash(NSData *data) {
    if (!data.length) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *text = [NSMutableString stringWithCapacity:sizeof hash * 2];
    for (unsigned i = 0; i < sizeof hash; i++) [text appendFormat:@"%02x", hash[i]];
    return text;
}
// A feed larger than this is treated as a failed refresh
// (cache kept), instead of being buffered + parsed whole.
static const NSUInteger LCSVMaxFeedBytes = 64 * 1024 * 1024;

// Batch424 thread contract: every mutable dictionary/set/flag
// below is touched only under @synchronized(self) (getters
// included, so background readers in AppUpdater are safe);
// notifications are posted on the main queue. Catalog decode
// runs on a concurrent queue (one big source no longer blocks
// the rest); cache writes stay on a serial queue.
@interface LCSVStore () <NSURLSessionDataDelegate>
@property(nonatomic,strong) NSMutableDictionary *catalogs, *errors, *inflight, *nameCache;
// address -> @{hash, catalog}: bytes that produced the
// catalog, for the identical-bytes decode short-circuit.
@property(nonatomic,strong) NSMutableDictionary *catalogHashes;
@property(nonatomic,strong) NSMutableSet *diskAttempted, *pendingRefresh;
@property(nonatomic,strong) NSMutableArray *scanCompletions;
// Decode concurrency capped at 2 (was: unbounded concurrent
// queue -- every source parsing at once on entry/refresh).
@property(nonatomic,strong) NSOperationQueue *decodeQueue;
@property(nonatomic,strong) dispatch_queue_t writeQueue;
// Fetch concurrency capped at 3 with a FIFO queue (manual
// checks jump ahead of background refreshes); tasks are
// cancellable per source and capped by LCSVMaxFeedBytes.
@property(nonatomic,strong) NSURLSession *fetchSession;
@property(nonatomic,strong) NSMutableArray *fetchQueue;
@property(nonatomic,strong) NSMutableDictionary *activeFetches;
@property(nonatomic) NSTimeInterval lastScanFinished;
@property(nonatomic,copy) NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed;
@property(nonatomic,getter=isScanningInstalled) BOOL scanningInstalled;
@property(nonatomic) BOOL rescanInstalled;
@property(nonatomic) BOOL installedDirty, installedScanned;
- (void)cancelFetchesForAddress:(NSString *)address;
- (void)check:(NSString *)address previous:(LCSVCatalog *)previous
  conditional:(BOOL)conditional priority:(BOOL)priority
   completion:(LCSVLoadResult)completion;
@end

@implementation LCSVStore
+ (instancetype)shared {
    static LCSVStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [self new]; });
    return store;
}
- (instancetype)init {
    if ((self = [super init])) {
        _catalogs = [NSMutableDictionary new];
        _errors = [NSMutableDictionary new];
        _inflight = [NSMutableDictionary new];
        _catalogHashes = [NSMutableDictionary new];
        _diskAttempted = [NSMutableSet new];
        _pendingRefresh = [NSMutableSet new];
        _nameCache = [NSMutableDictionary new];
        _scanCompletions = [NSMutableArray new];
        _fetchQueue = [NSMutableArray new];
        _activeFetches = [NSMutableDictionary new];
        _installed = @{};
        _installedDirty = YES;
        // Batch427 (user: 卸载后不会实时刷新): host posts this on
        // every install/uninstall/visibility change, and Simple's
        // own uninstall posts it too. Nobody listened before, so
        // source cards kept 已安装/更新 until the page was
        // re-entered. Rescan (debounced, coalesced) and announce;
        // a hidden browser marks dirty and applies on return.
        [NSNotificationCenter.defaultCenter addObserver:self
            selector:@selector(appListDidChange:)
            name:@"LCUIAppListDidChangeNotification" object:nil];
        _decodeQueue = [NSOperationQueue new];
        _decodeQueue.name = @"LCSourceView.decode";
        _decodeQueue.maxConcurrentOperationCount = 2;
        _decodeQueue.qualityOfService = NSQualityOfServiceUtility;
        _writeQueue = dispatch_queue_create("LCSourceView.write", DISPATCH_QUEUE_SERIAL);
        NSOperationQueue *fetchDelegateQueue = [NSOperationQueue new];
        fetchDelegateQueue.name = @"LCSourceView.fetch";
        fetchDelegateQueue.maxConcurrentOperationCount = 1;
        NSURLSessionConfiguration *fetchConfig =
            NSURLSessionConfiguration.defaultSessionConfiguration;
        fetchConfig.HTTPMaximumConnectionsPerHost = 3;
        _fetchSession = [NSURLSession sessionWithConfiguration:fetchConfig
            delegate:self delegateQueue:fetchDelegateQueue];
        // Batch418: built-in source -- always persisted in both
        // host lists (canonical zh address; the en variant is
        // folded into it), re-added on launch if removed
        // outside Simple. The Batch417 one-time seed flag is
        // gone: deletion no longer sticks.
        {
            NSMutableArray *own = HostAddresses().mutableCopy;
            BOOL changed = NO;
            for (NSString *address in own.copy) {
                if (IsHiwikiAddress(address) && ![address isEqualToString:hiwikiAddress]) {
                    [own removeObject:address]; changed = YES;
                }
            }
            if (![own containsObject:hiwikiAddress]) { [own addObject:hiwikiAddress]; changed = YES; }
            if (changed) HostAddressesSave(own);
        }
    }
    return self;
}
+ (void)commitAtHostStartup {
    // Called from Simple.m at host startup (cannot be deleted
    // from here): reconcile the dual source lists and write
    // back the built-in source before any UI reads addresses.
    (void)[self shared].addresses;
}
+ (BOOL)isBuiltinAddress:(NSString *)address { return IsHiwikiAddress(address); }
- (NSArray *)addresses {
    NSDictionary *settings = Settings();
    // Batch418: the built-in source is always present, even if
    // both host lists lost it (deleted in the host's own UI);
    // the en variant folds into the canonical address.
    NSMutableOrderedSet *live = [NSMutableOrderedSet new];
    for (NSString *address in HostAddresses())
        [live addObject:IsHiwikiAddress(address) ? hiwikiAddress : address];
    [live addObject:hiwikiAddress];
    NSMutableOrderedSet *order = [NSMutableOrderedSet new];
    for (NSString *address in settings[@"order"] ?: @[])
        [order addObject:IsHiwikiAddress(address) ? hiwikiAddress : address];
    [order intersectOrderedSet:live];
    [order unionOrderedSet:live];
    return order.array;
}
- (LCSVCatalog *)catalogFor:(NSString *)address { @synchronized (self) { return self.catalogs[address]; } }
- (NSString *)errorFor:(NSString *)address { @synchronized (self) { return self.errors[address]; } }
- (NSString *)aliasFor:(NSString *)address { return Settings()[@"aliases"][address]; }
- (NSString *)nameFor:(NSString *)address {
    if (!address.length) return @"";
    NSString *n = [self aliasFor:address] ?: [self catalogFor:address].name;
    if (n.length) {
        // Batch424: was writing defaults on every render.
        NSString *key = [@"SimpleSourceName." stringByAppendingString:address];
        @synchronized (self) {
            if (![self.nameCache[address] isEqualToString:n]) {
                self.nameCache[address] = n;
                QueueDefaultsWrite(key, n);
            }
        }
        return n;
    }
    // Batch418: built-in source never shows its URL/host.
    if (IsHiwikiAddress(address)) return @"GitHub Store iOS (Hiwiki)";
    @synchronized (self) { if (self.nameCache[address]) return self.nameCache[address]; }
    NSString *saved = [Defaults() stringForKey:[@"SimpleSourceName." stringByAppendingString:address]];
    if (saved.length) @synchronized (self) { self.nameCache[address] = saved; }
    return saved ?: [NSURL URLWithString:address].host ?: address;
}
- (void)announce {
    if (NSThread.isMainThread) {
        [NSNotificationCenter.defaultCenter postNotificationName:LCSVStoreChanged object:self];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:LCSVStoreChanged object:self];
        });
    }
}
- (NSDictionary *)installed { @synchronized (self) { return _installed; } }
- (BOOL)isScanningInstalled { @synchronized (self) { return _scanningInstalled; } }
- (void)appListDidChange:(NSNotification *)note {
    @synchronized (self) { _installedDirty = YES; }
    [NSObject cancelPreviousPerformRequestsWithTarget:self
        selector:@selector(refreshInstalledApps) object:nil];
    [self performSelector:@selector(refreshInstalledApps)
               withObject:nil afterDelay:0.35];
}
- (void)refreshInstalledApps { [self refreshInstalledAppsWithCompletion:nil]; }
- (void)refreshInstalledAppsIfNeeded {
    @synchronized (self) {
        if (_installedScanned && !_installedDirty) return;
    }
    [self refreshInstalledApps];
}
- (void)refreshInstalledAppsWithCompletion:(void (^)(NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *))completion {
    NSDictionary *freshSnapshot = nil;
    @synchronized (self) {
        if (_scanningInstalled) {
            if (completion) [self.scanCompletions addObject:[completion copy]];
            // Only a real app-list change during the scan earns
            // a second round; a duplicate call (foreground +
            // entry + manual refresh in one burst) is served
            // by the scan already running.
            if (_installedDirty) _rescanInstalled = YES;
            return;
        }
        // Burst coalescing: a scan that finished moments ago
        // with no intervening change is still current.
        if (_installedScanned && !_installedDirty &&
            NSDate.date.timeIntervalSince1970 - _lastScanFinished < 2.0) {
            freshSnapshot = _installed;
        } else {
            if (completion) [self.scanCompletions addObject:[completion copy]];
            _scanningInstalled = YES;
            _installedDirty = NO;   // a change mid-scan re-dirties
        }
    }
    if (freshSnapshot) {
        if (completion) {
            NSDictionary *snapshot = freshSnapshot;
            dispatch_async(dispatch_get_main_queue(), ^{ completion(snapshot); });
        }
        return;
    }
    NSArray *directories = LCSVInstalledDirectories();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *installed = LCSVReadInstalledApps(directories);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSArray *completions;
            BOOL rescan;
            @synchronized (self) {
                // Batch424: the finished scan is always
                // published (was discarded when a rescan was
                // queued, losing the newest result and leaving
                // waiters with a stale baseline).
                // Batch427: unchanged scan keeps the old snapshot
                // pointer, so the browser can tell nothing moved
                // and skip the full rebuild/recompute on entry.
                if (![_installed isEqualToDictionary:installed ?: @{}])
                    _installed = installed ?: @{};
                _installedScanned = YES;
                _scanningInstalled = NO;
                _lastScanFinished = NSDate.date.timeIntervalSince1970;
                rescan = _rescanInstalled && _installedDirty;
                _rescanInstalled = NO;
                if (rescan && self.scanCompletions.count) {
                    completions = @[];   // waiters get the rescan result
                } else {
                    completions = self.scanCompletions.copy;
                    [self.scanCompletions removeAllObjects];
                }
            }
            [self announce];
            NSDictionary *published = self.installed;
            for (void (^done)(NSDictionary *) in completions) done(published);
            if (rescan) {
                // Re-arm with the held completions.
                @synchronized (self) { _rescanInstalled = NO; }
                [self refreshInstalledAppsWithCompletion:nil];
            }
        });
    });
}
- (void)writeCache:(NSData *)data address:(NSString *)address {
    if (!data.length) return;
    dispatch_async(self.writeQueue, ^{
        // Hash on the write queue, never on the caller's
        // (usually main) thread.
        NSString *hash = DataHash(data);
        NSString *knownHash;
        @synchronized (self) { knownHash = self.catalogHashes[address][@"hash"]; }
        NSURL *file = CacheURL(address, NO);
        // Unchanged content: keep the existing cache file as
        // is, without reading it back to compare.
        if ([hash isEqualToString:knownHash] &&
            [NSFileManager.defaultManager fileExistsAtPath:file.path]) return;
        NSData *existing = [NSData dataWithContentsOfURL:file];
        if ([existing isEqualToData:data]) return;
        [NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:nil];
        [data writeToURL:file options:NSDataWritingAtomic error:nil];
    });
}
- (void)touchCache:(NSString *)address {
    // 304: stamp the cache as checked today without rewriting
    // its content, so the next entry today does no request.
    dispatch_async(self.writeQueue, ^{
        for (NSNumber *native in @[@NO, @YES]) {
            NSURL *file = CacheURL(address, native.boolValue);
            if ([NSFileManager.defaultManager fileExistsAtPath:file.path])
                [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: NSDate.date}
                                              ofItemAtPath:file.path error:nil];
        }
    });
    MarkRefreshedToday(address);
}
- (void)clearCachedState:(NSString *)address {
    // Batch424: deleting/editing away a source clears its cache
    // files, validators, refresh stamp and saved name, so
    // re-adding the same address does not read stale data.
    // (Built-in source never reaches here.)
    [self cancelFetchesForAddress:address];
    @synchronized (self) {
        [self.catalogs removeObjectForKey:address];
        [self.errors removeObjectForKey:address];
        [self.inflight removeObjectForKey:address];
        [self.catalogHashes removeObjectForKey:address];
        [self.diskAttempted removeObject:address];
        [self.pendingRefresh removeObject:address];
        [self.nameCache removeObjectForKey:address];
    }
    ClearValidators(address);
    ClearRefreshedDay(address);
    QueueDefaultsWrite([@"SimpleSourceName." stringByAppendingString:address], nil);
    dispatch_async(self.writeQueue, ^{
        [NSFileManager.defaultManager removeItemAtURL:CacheURL(address, NO) error:nil];
        [NSFileManager.defaultManager removeItemAtURL:CacheURL(address, YES) error:nil];
    });
}
// Decode with the identical-bytes short-circuit: when the
// bytes hash to exactly what produced `previous`, the parse
// (the expensive part) is skipped and previous is returned.
// Runs on the decode operation queue (max 2 concurrent).
- (void)decodeData:(NSData *)data address:(NSString *)address url:(NSURL *)url
          previous:(LCSVCatalog *)previous http:(NSHTTPURLResponse *)http
             error:(NSError *)error completion:(LCSVLoadResult)completion {
    [self.decodeQueue addOperationWithBlock:^{
        NSError *problem = error;
        LCSVCatalog *catalog = nil;
        if (data && !problem) {
            if (data.length > LCSVMaxFeedBytes) {
                problem = LCSVError(@"源数据过大，已保留缓存。");
            } else {
                NSString *hash = DataHash(data);
                NSDictionary *known;
                @synchronized (self) { known = self.catalogHashes[address]; }
                if (previous && known[@"catalog"] == previous &&
                    [known[@"hash"] isEqualToString:hash]) {
                    catalog = previous;
                } else {
                    catalog = [LCSVCatalog decode:data address:url
                                  systemVersion:SystemVersion() error:&problem];
                    if (catalog && hash) {
                        @synchronized (self) {
                            self.catalogHashes[address] =
                                @{@"hash": hash, @"catalog": catalog};
                        }
                    }
                }
            }
        }
        if (!catalog && !problem) problem = LCSVError(@"未收到源数据。");
        // Batch424: validators are stored only after a
        // successful decode. Storing them first poisoned
        // the cache: bad JSON + new ETag meant later 304s
        // kept serving the old catalog forever.
        if (catalog && http) SaveValidators(address, http);
        LCSVCatalog *result = catalog && [catalog hasSameContentAs:previous] ? previous : catalog;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(result, data, problem); });
    }];
}
- (NSDictionary<NSString *, id> *)stateSnapshot {
    NSDictionary *catalogs, *errors;
    NSSet *loading;
    @synchronized (self) {
        catalogs = self.catalogs.copy;
        errors = self.errors.copy;
        loading = [NSSet setWithArray:self.inflight.allKeys];
    }
    return @{@"catalogs": catalogs, @"errors": errors,
             @"loading": loading,
             @"aliases": Settings()[@"aliases"] ?: @{}};
}
// --- Fetch queue: at most 3 sources download at once (was:
// every source in parallel on entry/manual refresh).
// Priority states (manual check/refresh) jump queued
// background refreshes; nothing is dropped, so manual
// refresh still refreshes every enabled source.
- (void)enqueueFetch:(NSMutableDictionary *)state {
    NSMutableArray *toStart = [NSMutableArray new];
    @synchronized (self) {
        if ([state[@"priority"] boolValue]) {
            NSUInteger i = 0;
            while (i < self.fetchQueue.count &&
                   [self.fetchQueue[i][@"priority"] boolValue]) i++;
            [self.fetchQueue insertObject:state atIndex:i];
        } else {
            [self.fetchQueue addObject:state];
        }
        while (self.activeFetches.count < 3 && self.fetchQueue.count) {
            NSMutableDictionary *next = self.fetchQueue.firstObject;
            [self.fetchQueue removeObjectAtIndex:0];
            // Placeholder until the task exists, so the slot
            // is counted before the lock is released.
            self.activeFetches[[NSValue valueWithPointer:(__bridge void *)next]] = next;
            [toStart addObject:next];
        }
    }
    for (NSMutableDictionary *next in toStart) [self startFetch:next];
}
- (void)startFetch:(NSMutableDictionary *)state {
    // Batch424: background-task protection so switching away
    // does not suspend the fetch mid-flight; always ended.
    __block UIBackgroundTaskIdentifier bgTask = UIBackgroundTaskInvalid;
    void (^endBG)(void) = ^{
        if (bgTask != UIBackgroundTaskInvalid) {
            [UIApplication.sharedApplication endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
    };
    bgTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"SimpleSourceFetch"
        expirationHandler:^{ endBG(); }];
    NSURLSessionDataTask *task =
        [self.fetchSession dataTaskWithRequest:state[@"request"]];
    @synchronized (self) {
        state[@"endBG"] = [endBG copy];
        state[@"task"] = task;
        [self.activeFetches removeObjectForKey:
            [NSValue valueWithPointer:(__bridge void *)state]];
        self.activeFetches[@(task.taskIdentifier)] = state;
    }
    [task resume];
}
- (void)cancelFetchesForAddress:(NSString *)address {
    NSMutableArray *queued = [NSMutableArray new];
    NSMutableArray *tasks = [NSMutableArray new];
    @synchronized (self) {
        for (NSMutableDictionary *state in self.fetchQueue.copy) {
            if ([state[@"address"] isEqualToString:address]) {
                [queued addObject:state];
                [self.fetchQueue removeObject:state];
            }
        }
        for (NSMutableDictionary *state in self.activeFetches.allValues)
            if ([state[@"address"] isEqualToString:address] && state[@"task"])
                [tasks addObject:state[@"task"]];
    }
    for (NSURLSessionDataTask *task in tasks) [task cancel];
    // Queued checks never start; their callers still get a
    // completion so no spinner/editor waits forever.
    for (NSMutableDictionary *state in queued) {
        LCSVLoadResult completion = state[@"completion"];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, nil, LCSVError(@"已取消。"));
        });
    }
}
- (void)cancelLoad:(NSString *)address {
    if (!address.length) return;
    @synchronized (self) {
        [self.inflight removeObjectForKey:address];
        [self.pendingRefresh removeObject:address];
    }
    [self cancelFetchesForAddress:address];
    [self announce];
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSMutableDictionary *state;
    @synchronized (self) { state = self.activeFetches[@(task.taskIdentifier)]; }
    if (state) {
        state[@"http"] = response;
        if (response.expectedContentLength > (long long)LCSVMaxFeedBytes)
            state[@"tooLarge"] = @YES;
    }
    completionHandler(state[@"tooLarge"] ? NSURLSessionResponseCancel
                                         : NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveData:(NSData *)data {
    NSMutableDictionary *state;
    @synchronized (self) { state = self.activeFetches[@(task.taskIdentifier)]; }
    if (!state) return;
    NSMutableData *buffer = state[@"data"];
    if (!buffer) { buffer = [NSMutableData new]; state[@"data"] = buffer; }
    [buffer appendData:data];
    if (buffer.length > LCSVMaxFeedBytes) {
        state[@"tooLarge"] = @YES;
        [task cancel];
    }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    NSMutableDictionary *state;
    NSMutableArray *toStart = [NSMutableArray new];
    @synchronized (self) {
        state = self.activeFetches[@(task.taskIdentifier)];
        [self.activeFetches removeObjectForKey:@(task.taskIdentifier)];
        while (self.activeFetches.count < 3 && self.fetchQueue.count) {
            NSMutableDictionary *next = self.fetchQueue.firstObject;
            [self.fetchQueue removeObjectAtIndex:0];
            self.activeFetches[[NSValue valueWithPointer:(__bridge void *)next]] = next;
            [toStart addObject:next];
        }
    }
    for (NSMutableDictionary *next in toStart) [self startFetch:next];
    if (!state) return;
    void (^endBG)(void) = state[@"endBG"];
    NSString *address = state[@"address"];
    NSURL *url = state[@"url"];
    LCSVCatalog *previous = state[@"previous"];
    LCSVLoadResult completion = state[@"completion"];
    NSHTTPURLResponse *http = state[@"http"];
    NSData *data = state[@"data"];
    if (state[@"tooLarge"]) {
        if (endBG) endBG();
        [self decodeData:nil address:address url:url previous:previous http:nil
                   error:LCSVError(@"源数据过大，已保留缓存。") completion:completion];
        return;
    }
    if (!error && http.statusCode == 304) {
        [self touchCache:address];
        if (previous) {
            if (endBG) endBG();
            dispatch_async(dispatch_get_main_queue(), ^{ completion(previous, nil, nil); });
            return;
        }
        // Cold 304: serve the disk cache the validators
        // belong to; if it is gone, retry unconditionally.
        BOOL priority = [state[@"priority"] boolValue];
        [self.decodeQueue addOperationWithBlock:^{
            LCSVCatalog *cached = nil;
            for (NSNumber *native in @[@NO, @YES]) {
                NSData *bytes = [NSData dataWithContentsOfURL:CacheURL(address, native.boolValue)];
                if (bytes && bytes.length <= LCSVMaxFeedBytes)
                    cached = [LCSVCatalog decode:bytes address:url systemVersion:SystemVersion() error:nil];
                if (cached) {
                    NSString *hash = DataHash(bytes);
                    if (hash) @synchronized (self) {
                        self.catalogHashes[address] = @{@"hash": hash, @"catalog": cached};
                    }
                    break;
                }
            }
            if (endBG) endBG();
            if (cached) {
                dispatch_async(dispatch_get_main_queue(), ^{ completion(cached, nil, nil); });
            } else {
                ClearValidators(address);
                [self check:address previous:nil conditional:NO priority:priority completion:completion];
            }
        }];
        return;
    }
    if (!error && (http.statusCode < 200 || http.statusCode >= 300))
        error = LCSVError([NSString stringWithFormat:@"HTTP %ld", (long)http.statusCode]);
    if (endBG) endBG();
    [self decodeData:data address:address url:url previous:previous
                http:error ? nil : http error:error completion:completion];
}
- (void)check:(NSString *)address completion:(LCSVLoadResult)completion {
    [self check:address previous:[self catalogFor:address] conditional:YES
       priority:YES completion:completion];
}
- (void)check:(NSString *)address previous:(LCSVCatalog *)previous conditional:(BOOL)conditional completion:(LCSVLoadResult)completion {
    [self check:address previous:previous conditional:conditional
       priority:NO completion:completion];
}
- (void)check:(NSString *)address previous:(LCSVCatalog *)previous conditional:(BOOL)conditional priority:(BOOL)priority completion:(LCSVLoadResult)completion {
    NSURL *url = LCSVAddress(address);
    if (!url) {
        [self decodeData:nil address:address url:nil previous:previous http:nil
                   error:LCSVError(@"订阅地址无效。") completion:completion];
        return;
    }
    if (IsHiwikiAddress(address)) {
        [self decodeData:HiwikiCatalogData() address:address url:url previous:previous
                    http:nil error:nil completion:completion];
        return;
    }
    if (url.isFileURL) {
        [self.decodeQueue addOperationWithBlock:^{
            NSError *error = nil;
            NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&error];
            [self decodeData:data address:address url:url previous:previous
                        http:nil error:error completion:completion];
        }];
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    // Conditional fetch whenever validators are persisted --
    // including a cold-start manual refresh with no in-memory
    // catalog (was: full download every cold manual refresh).
    if (conditional) {
        NSDictionary *validators = ValidatorsFor(address);
        if (validators[@"etag"]) [request setValue:validators[@"etag"] forHTTPHeaderField:@"If-None-Match"];
        if (validators[@"modified"]) [request setValue:validators[@"modified"] forHTTPHeaderField:@"If-Modified-Since"];
    }
    NSMutableDictionary *state = [@{@"address": address, @"url": url,
        @"request": request, @"completion": [completion copy],
        @"priority": @(priority)} mutableCopy];
    if (previous) state[@"previous"] = previous;
    [self enqueueFetch:state];
}
- (BOOL)isLoading:(NSString *)address { @synchronized (self) { return self.inflight[address] != nil; } }
- (void)load:(NSString *)address refresh:(BOOL)refresh {
    if (!address.length) return;
    // Rebuild calls this for every enabled source every time;
    // the common case (cached, already checked today) exits
    // before allocating a ticket or touching the fetch queue.
    BOOL due = AutoRefreshDue(address);
    if (!refresh && !due) {
        @synchronized (self) {
            if (self.inflight[address] || self.catalogs[address] ||
                self.errors[address] ||
                [self.diskAttempted containsObject:address]) return;
        }
    }
    NSObject *ticket = [NSObject new];
    @synchronized (self) {
        if (self.inflight[address]) {
            // Batch424: a manual refresh colliding with the
            // background refresh was silently swallowed. Queue
            // it; it runs as soon as the current load finishes.
            if (refresh) [self.pendingRefresh addObject:address];
            return;
        }
        if (!refresh && !due && (self.catalogs[address] || self.errors[address] ||
                                 [self.diskAttempted containsObject:address])) return;
        self.inflight[address] = ticket;
    }
    __weak LCSVStore *weakSelf = self;
    void (^finish)(void) = ^{
        LCSVStore *strongSelf = weakSelf;
        BOOL again = NO;
        @synchronized (strongSelf) {
            if (strongSelf.inflight[address] == ticket)
                [strongSelf.inflight removeObjectForKey:address];
            again = [strongSelf.pendingRefresh containsObject:address];
            [strongSelf.pendingRefresh removeObject:address];
        }
        if (again) [strongSelf load:address refresh:YES];
    };
    void (^fetch)(void) = ^{
        MarkRefreshedToday(address);
        [self check:address previous:[self catalogFor:address] conditional:YES
           priority:refresh
         completion:^(LCSVCatalog *catalog, NSData *data, NSError *error) {
            @synchronized (self) {
                if (self.inflight[address] != ticket) return;
                if (catalog && catalog.apps.count) {
                    self.catalogs[address] = catalog;
                    [self writeCache:data address:address];
                    [self.errors removeObjectForKey:address];
                } else if (catalog && !catalog.apps.count && self.catalogs[address]) {
                    // Empty result never overwrites a good cache.
                    self.errors[address] = @"源返回空应用列表，已保留缓存。";
                } else if (catalog) {
                    self.catalogs[address] = catalog;
                    [self writeCache:data address:address];
                    [self.errors removeObjectForKey:address];
                } else {
                    // Failure keeps the cached catalog on screen;
                    // the reason stays visible for the row.
                    self.errors[address] = error.localizedDescription ?: @"刷新失败";
                }
            }
            [self announce];
            finish();
        }];
    };
    if (refresh) { fetch(); return; }
    // Entry: disk cache first, shown immediately; network only
    // for the one background refresh after 24:00 (cache older
    // than today and not yet attempted today), or a source with
    // no cache at all that has not failed today.
    [self.decodeQueue addOperationWithBlock:^{
        NSURL *native = CacheURL(address, YES), *local = CacheURL(address, NO);
        NSDate *hostDate = nil, *localDate = nil;
        [native getResourceValue:&hostDate forKey:NSURLContentModificationDateKey error:nil];
        [local getResourceValue:&localDate forKey:NSURLContentModificationDateKey error:nil];
        NSArray *paths = localDate && (!hostDate || [localDate compare:hostDate] == NSOrderedDescending)
                         ? @[local, native] : @[native, local];
        LCSVCatalog *cached = nil;
        NSDate *cachedDate = nil;
        for (NSURL *path in paths) {
            NSData *data = [NSData dataWithContentsOfURL:path];
            if (!data || data.length > LCSVMaxFeedBytes) continue;
            // Identical bytes to the in-memory catalog: reuse
            // it instead of re-parsing the disk cache.
            NSString *hash = DataHash(data);
            NSDictionary *known;
            LCSVCatalog *existing;
            @synchronized (self) {
                known = self.catalogHashes[address];
                existing = self.catalogs[address];
            }
            if (existing && known[@"catalog"] == existing &&
                [known[@"hash"] isEqualToString:hash]) {
                cached = existing;
            } else {
                cached = [LCSVCatalog decode:data address:LCSVAddress(address) systemVersion:SystemVersion() error:nil];
                if (cached && hash) @synchronized (self) {
                    self.catalogHashes[address] = @{@"hash": hash, @"catalog": cached};
                }
            }
            if (cached) { cachedDate = [path isEqual:local] ? localDate : hostDate; break; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL shouldFetch = NO;
            @synchronized (self) {
                if (self.inflight[address] != ticket) return;
                [self.diskAttempted addObject:address];
                if (cached && !self.catalogs[address]) self.catalogs[address] = cached;
                if (cached && IsToday(cachedDate)) {
                    MarkRefreshedToday(address);
                } else if (due) {
                    shouldFetch = YES;   // background; cache stays on screen
                } else if (!cached && !self.errors[address]) {
                    self.errors[address] = @"刷新失败";
                }
            }
            if (cached) [self announce];
            if (shouldFetch) fetch(); else finish();
        });
    }];
}
- (NSError *)saveOld:(NSString *)old next:(NSString *)next alias:(NSString *)alias catalog:(LCSVCatalog *)catalog bytes:(NSData *)bytes {
    // Batch418: built-in source -- address cannot be edited
    // away or added twice; renaming (alias) still works.
    if (IsHiwikiAddress(old)) {
        if (!IsHiwikiAddress(next)) return LCSVError(@"内置源不可删除或修改地址。");
        old = hiwikiAddress;
        next = hiwikiAddress;
    } else if (IsHiwikiAddress(next)) {
        return LCSVError(@"此地址已经订阅。");
    }
    if (!next.length) return LCSVError(@"订阅地址无效。");
    NSArray *current = self.addresses;
    BOOL changed = ![next isEqualToString:old];
    if (old && ![current containsObject:old]) return LCSVError(@"这个订阅已被移除，请返回列表。");
    if (changed && [current containsObject:next]) return LCSVError(@"此地址已经订阅。");
    if (changed && (!catalog || !bytes)) return LCSVError(@"请先检查新地址。");
    NSMutableDictionary *settings = Settings().mutableCopy;
    NSMutableDictionary *aliases = [settings[@"aliases"] mutableCopy] ?: [NSMutableDictionary new];
    NSMutableArray *order = current.mutableCopy;
    if (old) [aliases removeObjectForKey:old];
    if (alias.length) aliases[next] = alias;
    settings[@"aliases"] = aliases;
    if (changed) {
        NSMutableArray *own = HostAddresses().mutableCopy;
        if (old) { NSUInteger i = [own indexOfObject:old]; if (i != NSNotFound) own[i] = next; else [own addObject:next]; }
        else [own addObject:next];
        HostAddressesSave(own);
        NSUInteger orderIndex = old ? [order indexOfObject:old] : NSNotFound;
        if (orderIndex != NSNotFound) order[orderIndex] = next;
        else if (![order containsObject:next]) [order addObject:next];
        settings[@"order"] = order;
    }
    [Defaults() setObject:settings forKey:settingsKey];
    if (changed) {
        SetTombstone(next, NO);          // explicit (re-)add wins
        if (old && !IsHiwikiAddress(old)) {
            SetTombstone(old, YES);
            [self clearCachedState:old];
        }
    }
    if (catalog) {
        @synchronized (self) {
            [self.inflight removeObjectForKey:next];
            [self.errors removeObjectForKey:next];
            self.catalogs[next] = catalog;
        }
        if (bytes) dispatch_async(self.writeQueue, ^{
            NSString *hash = DataHash(bytes);
            if (hash) @synchronized (self) {
                if (self.catalogs[next] == catalog)
                    self.catalogHashes[next] =
                        @{@"hash": hash, @"catalog": catalog};
            }
        });
        MarkRefreshedToday(next);   // Batch419: checked/saved manually today
        [self writeCache:bytes address:next];
    }
    [self announce];
    return nil;
}
- (void)remove:(NSString *)address {
    // Batch418: built-in source cannot be deleted.
    if (IsHiwikiAddress(address)) { [self announce]; return; }
    if (!address.length) return;
    NSMutableDictionary *settings = Settings().mutableCopy;
    NSMutableArray *own = HostAddresses().mutableCopy;
    [own removeObject:address];
    HostAddressesSave(own);
    NSMutableDictionary *aliases = [settings[@"aliases"] mutableCopy] ?: [NSMutableDictionary new];
    [aliases removeObjectForKey:address];
    settings[@"aliases"] = aliases;
    NSMutableArray *order = self.addresses.mutableCopy;
    [order removeObject:address];
    settings[@"order"] = order;
    [Defaults() setObject:settings forKey:settingsKey];
    SetTombstone(address, YES);
    [self clearCachedState:address];
    [self announce];
}
- (void)setAlias:(NSString *)alias for:(NSString *)address {
    NSMutableDictionary *settings = Settings().mutableCopy;
    NSMutableDictionary *aliases = [settings[@"aliases"] mutableCopy] ?: [NSMutableDictionary new];
    if (alias.length) aliases[address] = alias; else [aliases removeObjectForKey:address];
    settings[@"aliases"] = aliases;
    [Defaults() setObject:settings forKey:settingsKey];
    [self announce];
}
- (void)setOrder:(NSArray *)input {
    NSMutableArray *order = input.mutableCopy;
    NSMutableDictionary *settings = Settings().mutableCopy;
    settings[@"order"] = order;
    [Defaults() setObject:settings forKey:settingsKey];
}
@end
