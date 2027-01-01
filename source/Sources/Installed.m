#import "Installed.h"
#import "Catalog.h"
#import <sys/stat.h>

@implementation LCSVInstalledVersion
@synthesize version = _version, build = _build, bundleURL = _bundleURL;
- (instancetype)initWithVersion:(NSString *)version build:(NSString *)build url:(NSURL *)url {
    if ((self = [super init])) {
        _version = [version copy];
        _build = [build copy];
        _bundleURL = [url copy];
    }
    return self;
}
- (NSString *)displayVersion { return LCSVDisplayVersion(self.version, self.build); }
- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:LCSVInstalledVersion.class]) return NO;
    LCSVInstalledVersion *other = object;
    return (self.bundleURL == other.bundleURL || [self.bundleURL isEqual:other.bundleURL]) &&
        ((self.version ?: @"") == (other.version ?: @"") || [(self.version ?: @"") isEqualToString:(other.version ?: @"")]) &&
        [(self.build ?: @"") isEqualToString:(other.build ?: @"")];
}
- (NSUInteger)hash { return self.bundleURL.hash ^ self.version.hash ^ self.build.hash; }
@end

BOOL LCSVHasUpdate(LCSVApp *app, NSArray<LCSVInstalledVersion *> *versions) {
    // No installed copy -> no update, without paying the
    // suppressed-claim key/set lookup (most rows on the app
    // page). This was 3-4 full evaluations per cell.
    if (!app || !versions.count) return NO;
    // Result cache keyed by app identity, validated against
    // every input (app version/build/download, each installed
    // version/build, suppressed-claim generation), so a stale
    // entry can never answer for changed data. The snapshot
    // strings are retained, the app itself is not.
    static NSMutableDictionary<NSValue *, NSDictionary *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSValue *key = [NSValue valueWithPointer:(__bridge void *)app];
    NSUInteger generation = LCSVSuppressedClaimsGeneration();
    @synchronized (cache) {
        NSDictionary *hit = cache[key];
        if (hit && [hit[@"generation"] unsignedIntegerValue] == generation &&
            [hit[@"version"] isEqualToString:app.version ?: @""] &&
            [hit[@"build"] isEqualToString:app.build ?: @""] &&
            [hit[@"download"] isEqualToString:app.download.absoluteString ?: @""]) {
            NSArray *snapshot = hit[@"installed"];
            if (snapshot.count == versions.count * 2) {
                BOOL same = YES;
                for (NSUInteger i = 0; i < versions.count; i++) {
                    if (![snapshot[i * 2] isEqualToString:versions[i].version ?: @""] ||
                        ![snapshot[i * 2 + 1] isEqualToString:versions[i].build ?: @""]) {
                        same = NO; break;
                    }
                }
                if (same) return [hit[@"result"] boolValue];
            }
        }
    }
    BOOL result = NO;
    if (!LCSVIsSuppressedUpdateClaim(app)) {
        for (LCSVInstalledVersion *installed in versions) {
            if ([app isUpdateForVersion:installed.version build:installed.build]) { result = YES; break; }
        }
    }
    NSMutableArray *snapshot = [NSMutableArray arrayWithCapacity:versions.count * 2];
    for (LCSVInstalledVersion *installed in versions) {
        [snapshot addObject:[installed.version ?: @"" copy]];
        [snapshot addObject:[installed.build ?: @"" copy]];
    }
    @synchronized (cache) {
        if (cache.count > 8192) [cache removeAllObjects];
        cache[key] = @{@"generation": @(generation),
                       @"version": [app.version ?: @"" copy],
                       @"build": [app.build ?: @"" copy],
                       @"download": [app.download.absoluteString ?: @"" copy],
                       @"installed": snapshot,
                       @"result": @(result)};
    }
    return result;
}

NSString *LCSVInstalledVersionText(NSArray<LCSVInstalledVersion *> *versions) {
    if (!versions.count) return nil;
    // Called per app row; cache keyed by the versions array
    // identity (retained in the entry, so the pointer cannot
    // be reused) and validated by element identity.
    static NSMutableDictionary<NSValue *, NSDictionary *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSValue *key = [NSValue valueWithPointer:(__bridge void *)versions];
    @synchronized (cache) {
        NSDictionary *hit = cache[key];
        NSArray *snapshot = hit[@"versions"];
        if (snapshot.count == versions.count) {
            BOOL same = YES;
            for (NSUInteger i = 0; i < versions.count; i++)
                if (snapshot[i] != versions[i]) { same = NO; break; }
            if (same) return hit[@"text"];
        }
    }
    NSMutableOrderedSet *labels = [NSMutableOrderedSet new];
    for (LCSVInstalledVersion *version in versions) {
        NSString *label = [version displayVersion];
        [labels addObject:label.length ? label : @"版本未知"];
    }
    NSString *text = [@"已安装 " stringByAppendingString:[labels.array componentsJoinedByString:@"、"]];
    @synchronized (cache) {
        if (cache.count > 4096) [cache removeAllObjects];
        cache[key] = @{@"versions": [versions copy], @"text": text};
    }
    return text;
}

static NSString *PlistString(id value) {
    if ([value isKindOfClass:NSNumber.class]) value = [value stringValue];
    if (![value isKindOfClass:NSString.class]) return @"";
    NSString *text = value;
    if (!text.length) return text;
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    if (![ws characterIsMember:[text characterAtIndex:0]] &&
        ![ws characterIsMember:[text characterAtIndex:text.length - 1]])
        return text;
    return [text stringByTrimmingCharactersInSet:ws];
}

// Batch424: plist parse cache keyed by bundle path, validated
// by Info.plist + LCAppInfo.plist mtime/size. Rescans (install
// polling, pull-to-refresh) no longer re-parse every plist.
static NSMutableDictionary<NSString *, NSDictionary *> *InstalledCache(void) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    return cache;
}
static NSString *FileStamp(NSString *path) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) return @"-";
    return [NSString stringWithFormat:@"%lld.%ld/%lld", (long long)st.st_mtimespec.tv_sec,
            (long)st.st_mtimespec.tv_nsec, (long long)st.st_size];
}

NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *LCSVReadInstalledApps(NSArray<NSURL *> *directories) {
    NSMutableDictionary<NSString *, NSMutableOrderedSet<LCSVInstalledVersion *> *> *byBundle = [NSMutableDictionary new];
    NSFileManager *files = NSFileManager.defaultManager;
    NSMutableDictionary *cache = InstalledCache();
    NSMutableSet *seenPaths = [NSMutableSet new];
    for (NSURL *directory in directories ?: @[]) {
        // Filter to .app first, then sort only those (same
        // resulting order, less sorting work).
        NSMutableArray *appNames = [NSMutableArray new];
        for (NSString *name in [files contentsOfDirectoryAtPath:directory.path error:NULL] ?: @[])
            if ([name.pathExtension isEqualToString:@"app"]) [appNames addObject:name];
        NSArray *names = [appNames sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *name in names) {
            if (![name.pathExtension isEqualToString:@"app"]) continue;
            NSString *path = [directory.path stringByAppendingPathComponent:name];
            [seenPaths addObject:path];
            NSString *stamp = [NSString stringWithFormat:@"%@|%@",
                FileStamp([path stringByAppendingPathComponent:@"Info.plist"]),
                FileStamp([path stringByAppendingPathComponent:@"LCAppInfo.plist"])];
            NSDictionary *hit;
            @synchronized (cache) { hit = cache[path]; }
            NSString *bundleID = nil;
            LCSVInstalledVersion *installed = nil;
            if ([hit[@"stamp"] isEqualToString:stamp]) {
                bundleID = hit[@"bundleID"] == NSNull.null ? nil : hit[@"bundleID"];
                installed = hit[@"installed"] == NSNull.null ? nil : hit[@"installed"];
            } else {
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
                if (info) {
                    NSDictionary *settings = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"LCAppInfo.plist"]];
                    id hidden = [settings objectForKey:@"isHidden"] ?: [info objectForKey:@"isHidden"];
                    if (!([hidden respondsToSelector:@selector(boolValue)] && [hidden boolValue])) {
                        // Match the original ID even when LiveContainer temporarily uses its own ID for signing.
                        bundleID = PlistString([settings objectForKey:@"LCOrignalBundleIdentifier"] ?: [info objectForKey:@"LCOrignalBundleIdentifier"]);
                        if (!bundleID.length) bundleID = PlistString([info objectForKey:@"LCBundleIdentifier"]);
                        if (!bundleID.length) bundleID = PlistString([info objectForKey:@"CFBundleIdentifier"]);
                        if (bundleID.length) {
                            NSString *version = PlistString([info objectForKey:@"CFBundleShortVersionString"]);
                            NSString *build = PlistString([info objectForKey:@"CFBundleVersion"]);
                            installed = [[LCSVInstalledVersion alloc] initWithVersion:version build:build url:[NSURL fileURLWithPath:path isDirectory:YES]];
                        } else bundleID = nil;
                    }
                }
                @synchronized (cache) {
                    if (cache.count > 4096) [cache removeAllObjects];
                    cache[path] = @{@"stamp": stamp,
                                    @"bundleID": bundleID ?: NSNull.null,
                                    @"installed": installed ?: NSNull.null};
                }
            }
            if (!bundleID.length || !installed) continue;
            NSMutableOrderedSet *versions = [byBundle objectForKey:bundleID];
            if (!versions) {
                versions = [NSMutableOrderedSet new];
                [byBundle setObject:versions forKey:bundleID];
            }
            [versions addObject:installed];
        }
    }
    @synchronized (cache) {
        if (cache.count > seenPaths.count)
            for (NSString *path in cache.allKeys.copy)
                if (![seenPaths containsObject:path]) [cache removeObjectForKey:path];
    }
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSString *bundleID in byBundle) [result setObject:[byBundle objectForKey:bundleID].array forKey:bundleID];
    return result.copy;
}

// Batch424: author-source match tightened from plain substring
// (a third-party "XX破解源" containing the app name hid real
// updates). The app/developer name must appear as a whole word
// or token sequence in the source name; CJK names may be
// followed/preceded only by source-ish affixes （官方/源/版）.
static BOOL IsASCIIAlnum(unichar c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}
static BOOL ContainsAsWord(NSString *source, NSString *key) {
    if (!source.length || key.length < 2) return NO;
    NSRange search = NSMakeRange(0, source.length);
    while (search.length) {
        NSRange found = [source rangeOfString:key options:NSCaseInsensitiveSearch range:search];
        if (found.location == NSNotFound) return NO;
        BOOL beforeOK = found.location == 0 ||
            !IsASCIIAlnum([source characterAtIndex:found.location - 1]);
        NSUInteger after = NSMaxRange(found);
        BOOL afterOK = after >= source.length || !IsASCIIAlnum([source characterAtIndex:after]);
        // CJK adjacency: only source-ish affixes may touch the name.
        // Static character sets: the old code allocated two
        // arrays and two substrings per candidate position.
        static NSCharacterSet *beforeSet, *afterSet;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            beforeSet = [NSCharacterSet characterSetWithCharactersInString:@" -_|·/()【】[]"];
            afterSet = [NSCharacterSet characterSetWithCharactersInString:@" -_|·/()【】[]官源版的"];
        });
        if (beforeOK && found.location > 0) {
            unichar prev = [source characterAtIndex:found.location - 1];
            if (![beforeSet characterIsMember:prev] &&
                ![source hasSuffix:@"官方"] &&
                ![[source substringToIndex:found.location] hasSuffix:@"官方"])
                beforeOK = NO;
        }
        if (afterOK && after < source.length) {
            unichar next = [source characterAtIndex:after];
            if (![afterSet characterIsMember:next])
                afterOK = NO;
        }
        if (beforeOK && afterOK) return YES;
        NSUInteger nextStart = found.location + 1;
        if (nextStart >= source.length) return NO;
        search = NSMakeRange(nextStart, source.length - nextStart);
    }
    return NO;
}
static BOOL LCSVIsAuthorSource(LCSVApp *app) {
    // Was recomputed 2-3x per app in every preferred/update
    // pass (trim + word scan each time). Cache by app identity,
    // validated against sourceName/name/developer snapshots.
    static NSMutableDictionary<NSValue *, NSDictionary *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSValue *key = [NSValue valueWithPointer:(__bridge void *)app];
    @synchronized (cache) {
        NSDictionary *hit = cache[key];
        if (hit &&
            [hit[@"source"] isEqualToString:app.sourceName ?: @""] &&
            [hit[@"name"] isEqualToString:app.name ?: @""] &&
            [hit[@"developer"] isEqualToString:app.developer ?: @""])
            return [hit[@"result"] boolValue];
    }
    NSString *source = [app.sourceName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    BOOL result = NO;
    if (source.length) {
        for (NSString *candidate in @[app.name ?: @"", app.developer ?: @""]) {
            NSString *k = [candidate stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (k.length >= 2 && ContainsAsWord(source, k)) { result = YES; break; }
        }
    }
    @synchronized (cache) {
        if (cache.count > 8192) [cache removeAllObjects];
        cache[key] = @{@"source": [app.sourceName ?: @"" copy],
                       @"name": [app.name ?: @"" copy],
                       @"developer": [app.developer ?: @"" copy],
                       @"result": @(result)};
    }
    return result;
}
static NSString *LCSVAppKey(LCSVApp *app) {
    return app.bundleID.length ? app.bundleID
        : [NSString stringWithFormat:@"%@|%@", app.name ?: @"", app.developer ?: @""];
}
static BOOL LCSVAppIsNewer(LCSVApp *app, LCSVApp *previous) {
    if ([app isUpdateForVersion:previous.version build:previous.build]) return YES;
    // Same version: a downloadable record beats a dead one, then
    // the newer release date wins.
    if (![previous isUpdateForVersion:app.version build:app.build]) {
        if (app.download && !previous.download) return YES;
        if (app.updateDate && (!previous.updateDate ||
            [app.updateDate compare:previous.updateDate] == NSOrderedDescending)) return YES;
    }
    return NO;
}
NSArray<LCSVApp *> *LCSVPreferredApps(NSArray<LCSVApp *> *apps) {
    if (!apps.count) return @[];
    NSMutableArray *order = [NSMutableArray new];
    NSMutableDictionary *best = [NSMutableDictionary new];
    NSMutableSet *authorKeys = [NSMutableSet new];
    // Author flag + key computed once per app, reused below.
    NSMutableArray<NSNumber *> *authorFlags = [NSMutableArray arrayWithCapacity:apps.count];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:apps.count];
    for (LCSVApp *app in apps) {
        BOOL author = LCSVIsAuthorSource(app);
        NSString *key = LCSVAppKey(app);
        [authorFlags addObject:@(author)];
        [keys addObject:key];
        if (author) [authorKeys addObject:key];
    }
    for (NSUInteger i = 0; i < apps.count; i++) {
        LCSVApp *app = apps[i];
        NSString *key = keys[i];
        if ([authorKeys containsObject:key] && !authorFlags[i].boolValue) continue;
        LCSVApp *previous = best[key];
        if (!previous) [order addObject:key];
        if (!previous || LCSVAppIsNewer(app, previous)) best[key] = app;
    }
    return [best objectsForKeys:order notFoundMarker:NSNull.null];
}
NSArray<LCSVApp *> *LCSVPreferredUpdates(NSArray<LCSVApp *> *apps, NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed) {
    NSMutableArray *order = [NSMutableArray new];
    NSMutableDictionary *best = [NSMutableDictionary new];
    NSMutableSet *authorBundles = [NSMutableSet new];
    NSMutableArray<NSNumber *> *authorFlags = [NSMutableArray arrayWithCapacity:apps.count];
    for (LCSVApp *app in apps ?: @[]) {
        BOOL author = app.bundleID.length && LCSVIsAuthorSource(app);
        [authorFlags addObject:@(author)];
        if (author) [authorBundles addObject:app.bundleID];
    }
    for (NSUInteger i = 0; i < apps.count; i++) {
        LCSVApp *app = apps[i];
        if (!app.bundleID.length) continue;
        if ([authorBundles containsObject:app.bundleID] && !authorFlags[i].boolValue) continue;
        if (!LCSVHasUpdate(app, [installed objectForKey:app.bundleID])) continue;
        LCSVApp *previous = [best objectForKey:app.bundleID];
        if (!previous) [order addObject:app.bundleID];
        if (!previous || [app isUpdateForVersion:previous.version build:previous.build])
            [best setObject:app forKey:app.bundleID];
    }
    return [best objectsForKeys:order notFoundMarker:NSNull.null];
}
NSDictionary<NSString *, NSArray<LCSVApp *> *> *LCSVUpdateCandidates(NSArray<LCSVApp *> *apps, NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed) {
    NSMutableDictionary<NSString *, NSMutableArray<LCSVApp *> *> *author = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSMutableArray<LCSVApp *> *> *other = [NSMutableDictionary new];
    // Identity dedupe: containsObject: ran LCSVApp isEqual
    // (every field) per candidate. Distinct-but-equal records
    // share a download URL and are removed by the URL dedupe
    // below, so the final candidate list is unchanged.
    NSMutableSet<NSValue *> *seenApps = [NSMutableSet new];
    for (LCSVApp *app in apps ?: @[]) {
        if (!app.bundleID.length || !app.download) continue;
        NSValue *identity = [NSValue valueWithPointer:(__bridge void *)app];
        if ([seenApps containsObject:identity]) continue;
        if (!LCSVHasUpdate(app, [installed objectForKey:app.bundleID])) continue;
        [seenApps addObject:identity];
        NSMutableDictionary *pool = LCSVIsAuthorSource(app) ? author : other;
        if (!pool[app.bundleID]) pool[app.bundleID] = [NSMutableArray new];
        [pool[app.bundleID] addObject:app];
    }
    NSComparator newestFirst = ^NSComparisonResult(LCSVApp *a, LCSVApp *b) {
        if ([a isUpdateForVersion:b.version build:b.build]) return NSOrderedAscending;
        if ([b isUpdateForVersion:a.version build:a.build]) return NSOrderedDescending;
        if (a.updateDate && b.updateDate) return [b.updateDate compare:a.updateDate];
        return NSOrderedSame;
    };
    NSMutableDictionary *result = [NSMutableDictionary new];
    NSMutableSet *bundles = [NSMutableSet setWithArray:author.allKeys];
    [bundles addObjectsFromArray:other.allKeys];
    for (NSString *bundleID in bundles) {
        NSMutableArray *ordered = [NSMutableArray new];
        [ordered addObjectsFromArray:[author[bundleID] sortedArrayWithOptions:NSSortStable usingComparator:newestFirst] ?: @[]];
        [ordered addObjectsFromArray:[other[bundleID] sortedArrayWithOptions:NSSortStable usingComparator:newestFirst] ?: @[]];
        // De-duplicate identical download URLs across sources.
        NSMutableArray *deduped = [NSMutableArray new];
        NSMutableSet *urls = [NSMutableSet new];
        for (LCSVApp *app in ordered) {
            NSString *key = app.download.absoluteString ?: @"";
            if ([urls containsObject:key]) continue;
            [urls addObject:key];
            [deduped addObject:app];
        }
        result[bundleID] = deduped;
    }
    return result;
}
