#import "Catalog.h"

static NSString *StringValue(id value) {
    if (![value isKindOfClass:NSString.class]) return @"";
    NSString *text = value;
    // Fast path: most feed strings need no trim; trimming
    // allocated a copy for every field of every app.
    if (!text.length) return text;
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    if (![ws characterIsMember:[text characterAtIndex:0]] &&
        ![ws characterIsMember:[text characterAtIndex:text.length - 1]])
        return text;
    return [text stringByTrimmingCharactersInSet:ws];
}

NSError *LCSVError(NSString *message) {
    return [NSError errorWithDomain:@"LCSourceView" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

// Batch424: spaces / non-ASCII in feed URLs are percent-encoded
// instead of silently dropping the entry. http:// is kept (not
// silently dropped, not force-upgraded): many live sources are
// http-only and ATS exceptions are the host's business; dropping
// them hid real apps/updates with no error shown.
static NSString *EncodedURLText(NSString *text) {
    if (!text.length) return text;
    // Character sets built once (was: two set allocations per
    // URL -- icon/screenshot/history of every app), and text
    // that is already fully allowed is returned untouched.
    static NSCharacterSet *allowed, *disallowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSMutableCharacterSet alphanumericCharacterSet];
        [set addCharactersInString:@"-._~:/?#[]@!$&'()*+,;=%"];
        allowed = [set copy];
        disallowed = [allowed invertedSet];
    });
    if ([text rangeOfCharacterFromSet:disallowed].location == NSNotFound)
        return text;
    return [text stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

NSURL *LCSVAddress(NSString *input) {
    NSString *text = StringValue(input);
    if (!text.length) return nil;
    if ([text hasPrefix:@"/"]) return [NSURL fileURLWithPath:text];
    NSURL *url = [NSURL URLWithString:EncodedURLText(text)];
    if (!url.scheme.length) url = [NSURL URLWithString:EncodedURLText([@"https://" stringByAppendingString:text])];
    if (url.isFileURL) return url;
    if (![@[@"http", @"https"] containsObject:url.scheme.lowercaseString] || !url.host.length) return nil;
    return url;
}

static NSURL *ResourceURL(id value, NSURL *base) {
    NSString *string = StringValue(value);
    if (!string.length) return nil;
    NSURL *url = [NSURL URLWithString:EncodedURLText(string)];
    if (!url.scheme.length) url = [NSURL URLWithString:EncodedURLText(string) relativeToURL:base].absoluteURL.standardizedURL;
    if (base.isFileURL && url.isFileURL) return url;
    if (url.host.length && [@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) return url;
    return nil;
}

// Formatters are shared process-wide (NSDateFormatter is
// thread-safe); creating three per decode was pure waste.
// The formatters argument is kept for the existing call site.
static NSDate *ReleaseDate(id value, NSMutableDictionary<NSString *, NSDateFormatter *> *formatters) {
    NSString *text = StringValue(value);
    if (!text.length) return nil;
    NSString *format = @"yyyy-MM-dd";
    if (text.length != 10) {
        format = [text containsString:@"."] ? @"yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : @"yyyy-MM-dd'T'HH:mm:ssXXXXX";
    }
    static NSMutableDictionary<NSString *, NSDateFormatter *> *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [NSMutableDictionary new]; });
    NSDateFormatter *formatter;
    @synchronized (shared) {
        formatter = shared[format];
        if (!formatter) {
            formatter = [NSDateFormatter new];
            formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
            formatter.dateFormat = format;
            formatter.lenient = NO;
            shared[format] = formatter;
        }
    }
    return [formatter dateFromString:text];
}

// Batch424: tokenised version compare. The old dotted-numeric
// only check returned "incomparable" for 1.0a / 2.0-beta3 /
// 2024.01.01-style feeds and isUpdate then reported no update.
// Tokens alternate number/string across ., -, _, + and space
// separators: numbers compare numerically (no overflow), a
// trailing string token is a prerelease (1.0-beta < 1.0), and
// strings compare case-insensitively (alpha < beta < rc).
static NSArray *VersionTokensUncached(NSString *value) {
    NSString *text = StringValue(value);
    if ([text hasPrefix:@"v"] || [text hasPrefix:@"V"]) text = [text substringFromIndex:1];
    if (!text.length) return nil;
    NSMutableArray *tokens = [NSMutableArray new];
    NSUInteger i = 0;
    while (i < text.length) {
        unichar c = [text characterAtIndex:i];
        if (c == '.' || c == '-' || c == '_' || c == '+' || c == ' ') { i++; continue; }
        BOOL digit = c >= '0' && c <= '9';
        NSUInteger j = i;
        while (j < text.length) {
            unichar d = [text characterAtIndex:j];
            if (d == '.' || d == '-' || d == '_' || d == '+' || d == ' ') break;
            if ((d >= '0' && d <= '9') != digit) break;
            j++;
        }
        [tokens addObject:@{@"n": @(digit), @"v": [text substringWithRange:NSMakeRange(i, j - i)]}];
        i = j;
    }
    return tokens.count ? tokens : nil;
}
// Tokenising the same version strings inside sort comparators
// and per-cell HasUpdate was the hottest repeated parse.
// NSCache is thread-safe and self-evicting under pressure.
static NSArray *VersionTokens(NSString *value) {
    if (!value.length) return nil;
    static NSCache<NSString *, id> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 8192;
    });
    id hit = [cache objectForKey:value];
    if (hit) return hit == NSNull.null ? nil : hit;
    NSArray *tokens = VersionTokensUncached(value);
    [cache setObject:tokens ?: NSNull.null forKey:value];
    return tokens;
}
static NSComparisonResult CompareNumberToken(NSString *x, NSString *y) {
    NSUInteger xs = 0, ys = 0;
    while (xs + 1 < x.length && [x characterAtIndex:xs] == '0') xs++;
    while (ys + 1 < y.length && [y characterAtIndex:ys] == '0') ys++;
    NSUInteger xl = x.length - xs, yl = y.length - ys;
    if (xl != yl) return xl > yl ? NSOrderedDescending : NSOrderedAscending;
    for (NSUInteger i = 0; i < xl; i++) {
        unichar a = [x characterAtIndex:xs + i], b = [y characterAtIndex:ys + i];
        if (a != b) return a > b ? NSOrderedDescending : NSOrderedAscending;
    }
    return NSOrderedSame;
}
BOOL LCSVCompareVersions(NSString *left, NSString *right, NSComparisonResult *result) {
    NSArray *a = VersionTokens(left), *b = VersionTokens(right);
    if (!a || !b || !result) return NO;
    for (NSUInteger i = 0; i < MAX(a.count, b.count); i++) {
        if (i >= a.count || i >= b.count) {
            NSDictionary *extra = i < a.count ? a[i] : b[i];
            BOOL leftLonger = i < a.count;
            if (![extra[@"n"] boolValue]) {   // prerelease tail: shorter is newer
                *result = leftLonger ? NSOrderedAscending : NSOrderedDescending;
                return YES;
            }
            if (CompareNumberToken(extra[@"v"], @"0") == NSOrderedSame) continue;
            *result = leftLonger ? NSOrderedDescending : NSOrderedAscending;
            return YES;
        }
        NSDictionary *x = a[i], *y = b[i];
        BOOL xn = [x[@"n"] boolValue], yn = [y[@"n"] boolValue];
        if (xn && yn) {
            *result = CompareNumberToken(x[@"v"], y[@"v"]);
        } else if (!xn && !yn) {
            *result = [x[@"v"] compare:y[@"v"] options:NSCaseInsensitiveSearch];
        } else {
            *result = xn ? NSOrderedDescending : NSOrderedAscending;   // release > prerelease
        }
        if (*result != NSOrderedSame) return YES;
    }
    *result = NSOrderedSame;
    return YES;
}

static BOOL IsCompatible(NSDictionary *release, NSString *systemVersion) {
    NSComparisonResult result;
    if (LCSVCompareVersions(systemVersion, StringValue([release objectForKey:@"minOSVersion"]), &result) && result == NSOrderedAscending) return NO;
    if (LCSVCompareVersions(systemVersion, StringValue([release objectForKey:@"maxOSVersion"]), &result) && result == NSOrderedDescending) return NO;
    return YES;
}

NSString *LCSVDisplayVersion(NSString *version, NSString *build) {
    if (!build.length || [version isEqualToString:build]) return version ?: @"";
    return version.length ? [NSString stringWithFormat:@"%@ (%@)", version, build]
                          : [NSString stringWithFormat:@"构建 %@", build];
}

static NSMutableSet<NSString *> *SuppressedClaims(void);
static NSString *SuppressedClaimKey(LCSVApp *app) {
    if (!app.bundleID.length || !app.version.length || !app.download) return nil;
    // Formatted on every HasUpdate call before; cache on the
    // app, validated against the fields it was built from.
    @synchronized (app) {
        if (app->_suppressedKeyCache &&
            [app->_suppressedKeyBundleID isEqualToString:app.bundleID] &&
            [app->_suppressedKeyVersion isEqualToString:app.version] &&
            [app->_suppressedKeyBuild isEqualToString:app.build ?: @""] &&
            [app->_suppressedKeyDownload isEqualToString:app.download.absoluteString ?: @""])
            return app->_suppressedKeyCache;
        NSString *key = [NSString stringWithFormat:@"%@|%@|%@|%@",
                app.bundleID, app.version, app.build ?: @"",
                app.download.absoluteString ?: @""];
        app->_suppressedKeyCache = key;
        app->_suppressedKeyBundleID = [app.bundleID copy];
        app->_suppressedKeyVersion = [app.version copy];
        app->_suppressedKeyBuild = [app.build ?: @"" copy];
        app->_suppressedKeyDownload = [app.download.absoluteString ?: @"" copy];
        return key;
    }
}
static NSUInteger suppressedGeneration;
NSUInteger LCSVSuppressedClaimsGeneration(void) {
    @synchronized (SuppressedClaims()) { return suppressedGeneration; }
}
static NSMutableSet<NSString *> *SuppressedClaims(void) {
    static NSMutableSet *claims;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        claims = [NSMutableSet new];
        id saved = [NSUserDefaults.standardUserDefaults
                    arrayForKey:@"SimpleSuppressedUpdateClaims"];
        for (id key in [saved isKindOfClass:NSArray.class] ? saved : @[])
            if ([key isKindOfClass:NSString.class]) [claims addObject:key];
    });
    return claims;
}
BOOL LCSVIsSuppressedUpdateClaim(LCSVApp *app) {
    NSString *key = SuppressedClaimKey(app);
    if (!key) return NO;
    @synchronized (SuppressedClaims()) {
        return [SuppressedClaims() containsObject:key];
    }
}
void LCSVSuppressUpdateClaim(LCSVApp *app) {
    NSString *key = SuppressedClaimKey(app);
    if (!key) return;
    NSMutableSet *claims = SuppressedClaims();
    @synchronized (claims) {
        if ([claims containsObject:key]) return;
        [claims addObject:key];
        suppressedGeneration++;
        NSMutableArray *saved = [NSMutableArray arrayWithArray:
            [NSUserDefaults.standardUserDefaults
             arrayForKey:@"SimpleSuppressedUpdateClaims"] ?: @[]];
        [saved removeObject:key];
        [saved addObject:key];
        while (saved.count > 512) [saved removeObjectAtIndex:0];
        [NSUserDefaults.standardUserDefaults
         setObject:saved forKey:@"SimpleSuppressedUpdateClaims"];
    }
}

static BOOL EqualValues(id a, id b) { return a == b || [a isEqual:b]; }

@implementation LCSVApp
@synthesize name = _name, bundleID = _bundleID, version = _version, summary = _summary;
@synthesize fullDescription = _fullDescription, developer = _developer, download = _download, icon = _icon;
@synthesize size = _size, screenshots = _screenshots, history = _history;
@synthesize build = _build, releaseNotes = _releaseNotes, updateDate = _updateDate;
@synthesize category = _category;
- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:LCSVApp.class]) return NO;
    LCSVApp *other = object;
    return EqualValues(self.bundleID, other.bundleID) && EqualValues(self.name, other.name) &&
        EqualValues(self.version, other.version) && EqualValues(self.build, other.build) &&
        EqualValues(self.download, other.download) && EqualValues(self.icon, other.icon) &&
        EqualValues(self.summary, other.summary) && EqualValues(self.fullDescription, other.fullDescription) &&
        EqualValues(self.updateDate, other.updateDate) && EqualValues(self.releaseNotes, other.releaseNotes) && EqualValues(self.developer, other.developer) &&
        EqualValues(self.category, other.category) && EqualValues(self.history, other.history) &&
        EqualValues(self.size, other.size) && EqualValues(self.screenshots, other.screenshots) &&
        EqualValues(self.sourceName, other.sourceName);
}
- (NSUInteger)hash { return self.bundleID.hash; }
- (NSComparisonResult)compareNewestFirst:(LCSVApp *)other {
    if (!self.updateDate) return other.updateDate ? NSOrderedDescending : NSOrderedSame;
    if (!other.updateDate) return NSOrderedAscending;
    return [other.updateDate compare:self.updateDate];
}
- (BOOL)matches:(NSString *)query {
    if (!query.length) return YES;
    // Precomputed joined haystack for the three short fields
    // (one scan, no per-call array); summary -- which can be
    // the full description -- is only scanned on a miss, and
    // is never copied into the haystack. The separator cannot
    // appear in a typed query; if it somehow does, fall back
    // to exact per-field matching so results never change.
    NSString *haystack;
    @synchronized (self) {
        if (!_searchHaystack ||
            ![_searchName isEqualToString:self.name ?: @""] ||
            ![_searchBundleID isEqualToString:self.bundleID ?: @""] ||
            ![_searchDeveloper isEqualToString:self.developer ?: @""]) {
            _searchName = [self.name ?: @"" copy];
            _searchBundleID = [self.bundleID ?: @"" copy];
            _searchDeveloper = [self.developer ?: @"" copy];
            _searchHaystack = [[@[ _searchName, _searchBundleID, _searchDeveloper ]
                componentsJoinedByString:@"\x01"] copy];
        }
        haystack = _searchHaystack;
    }
    if ([query rangeOfString:@"\x01"].location == NSNotFound) {
        if ([haystack rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)
            return YES;
    } else {
        for (NSString *value in @[self.name ?: @"", self.bundleID ?: @"", self.developer ?: @""])
            if (value.length && [value rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)
                return YES;
    }
    NSString *summary = self.summary;
    return summary.length &&
        [summary rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound;
}
- (BOOL)isUpdateForVersion:(NSString *)version build:(NSString *)build {
    if (!self.download || !self.version.length) return NO;
    NSComparisonResult result;
    // Batch425: unknown installed version/build proves nothing.
    // Offering the feed build looped forever when the IPA also
    // lacked that field (update validation then always failed).
    if (!version.length) return NO;
    if (![self.version isEqualToString:version]) {
        if (LCSVCompareVersions(self.version, version, &result)) {
            if (result != NSOrderedSame) return result == NSOrderedDescending;
        } else return NO;
    }
    if (!self.build.length) return NO;
    if (!build.length) return NO;
    if ([self.build isEqualToString:build]) return NO;
    return LCSVCompareVersions(self.build, build, &result) && result == NSOrderedDescending;
}
// Batch395: FD-style categories (FD filters server-side by
// category id; AltStore feeds carry no standard category, so a
// source-provided field wins and the rest is keyword inference
// over name/bundleID/summary only -- never the long description,
// so classifying a 10k-app source stays cheap; cached per app).
- (NSString *)resolvedCategory {
    @synchronized (self) { if (_resolvedCategory) return _resolvedCategory; }
    NSString *raw = [self.category.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Rule tables built once process-wide, not per app.
    static NSDictionary *known;
    static NSArray *rules;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
    known = @{
        @"games": @"游戏", @"game": @"游戏", @"arcade": @"游戏", @"游戏": @"游戏",
        @"social media": @"社交", @"social networking": @"社交", @"social": @"社交", @"社交": @"社交",
        @"entertainment": @"影音", @"movies": @"影音", @"video": @"影音", @"影音": @"影音", @"影视": @"影音",
        @"utilities": @"工具", @"productivity": @"工具", @"tools": @"工具", @"工具": @"工具",
        @"music": @"影音", @"音乐": @"影音",
        @"photo & video": @"影音", @"photography": @"影音", @"摄影": @"影音",
        @"ai tools": @"工具", @"ai": @"工具", @"人工智能": @"工具",
        @"emulators": @"游戏", @"emulator": @"游戏", @"模拟器": @"游戏",
    };
    // Order matters: specific buckets before generic ones.
    rules = @[
        @[@"游戏", @[@"模拟器", @"emulator", @"ppsspp", @"dolphin", @"retroarch", @"aethersx2", @"flycast", @"provenance", @"delta -", @"ignited"]],
        @[@"工具", @[@"chatgpt", @"人工智能", @"大模型", @" ai ", @"ai助手", @"ai聊天", @"gpt", @"gemini", @"claude", @"deepseek", @"豆包", @"文心", @"通义"]],
        @[@"游戏", @[@"游戏", @"game", @"gaming", @"王者荣耀", @"和平精英", @"原神", @"minecraft", @"roblox", @"pubg", @"fortnite", @"hacked", @"hack -", @"mod menu", @"破解版游戏"]],
        @[@"社交", @[@"社交", @"聊天", @"微信", @"wechat", @"telegram", @"whatsapp", @"instagram", @"facebook", @"twitter", @"discord", @"messenger", @"signal", @"qq", @"微博", @"小红书", @"social"]],
        @[@"影音", @[@"影音", @"影视", @"视频", @"播放器", @"直播", @"短剧", @"youtube", @"netflix", @"bilibili", @"哔哩", @"抖音", @"tiktok", @"快手", @"video", @"movie", @"player", @"stream"]],
        @[@"影音", @[@"音乐", @"听歌", @"music", @"spotify", @"soundcloud", @"酷狗", @"酷我", @"网易云音乐"]],
        @[@"影音", @[@"摄影", @"相机", @"修图", @"photo", @"camera", @"图片编辑", @"滤镜"]],
        @[@"工具", @[@"工具", @"文件管理", @"file manager", @"浏览器", @"browser", @"下载器", @"vpn", @"代理", @"proxy", @"tool", @"utility", @"utilities", @"清理", @"备份", @"签名", @"注入"]],
    ];
    });
    NSString *resolved = nil;
    if (raw.length) {
        resolved = known[raw] ?: @"工具";   // Batch403: only 游戏/社交/影音/工具
    } else {
        NSString *hay = [[@[self.name ?: @"", self.bundleID ?: @"", self.summary ?: @""]
            componentsJoinedByString:@" "] lowercaseString];
        for (NSArray *rule in rules) {
            for (NSString *word in rule[1]) {
                if ([hay containsString:word]) { resolved = rule[0]; break; }
            }
            if (resolved) break;
        }
        if (!resolved) resolved = @"工具";   // Batch403: no 其他 bucket
    }
    @synchronized (self) {
        if (!_resolvedCategory) _resolvedCategory = resolved;
        return _resolvedCategory;
    }
}
- (NSString *)displayVersion {
    @synchronized (self) {
        if (_displayVersionCache &&
            [_displayVersionVersion isEqualToString:self.version ?: @""] &&
            [_displayVersionBuild isEqualToString:self.build ?: @""])
            return _displayVersionCache;
        _displayVersionVersion = [self.version ?: @"" copy];
        _displayVersionBuild = [self.build ?: @"" copy];
        _displayVersionCache = [LCSVDisplayVersion(self.version, self.build) copy];
        return _displayVersionCache;
    }
}
@end

// History sort keys precomputed once per entry instead of
// splitting the version string on every comparison.
static void SortHistoryNewestFirst(NSMutableArray *history) {
    if (history.count < 2) return;
    NSMutableArray *decorated = [NSMutableArray arrayWithCapacity:history.count];
    for (NSDictionary *entry in history) {
        NSString *version = [entry[@"version"] componentsSeparatedByString:@" ("].firstObject ?: @"";
        [decorated addObject:@{@"entry": entry, @"version": version}];
    }
    [decorated sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult r;
        if (LCSVCompareVersions(a[@"version"], b[@"version"], &r) && r != NSOrderedSame)
            return r == NSOrderedDescending ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    [history removeAllObjects];
    for (NSDictionary *item in decorated) [history addObject:item[@"entry"]];
}

@implementation LCSVCatalog
@synthesize name = _name, icon = _icon, apps = _apps;
- (BOOL)hasSameContentAs:(LCSVCatalog *)other {
    return self == other || (other && EqualValues(self.name, other.name) &&
        EqualValues(self.icon, other.icon) && EqualValues(self.apps, other.apps));
}
+ (instancetype)decode:(NSData *)data address:(NSURL *)address systemVersion:(NSString *)systemVersion error:(NSError **)error {
    if (!data.length) { if (error) *error = LCSVError(@"未收到源数据。"); return nil; }
    id feed = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (!feed) return nil;
    if (![feed isKindOfClass:NSDictionary.class] || !StringValue([feed objectForKey:@"name"]).length ||
        ![[feed objectForKey:@"apps"] isKindOfClass:NSArray.class]) {
        if (error) *error = LCSVError(@"源格式无效，需要名称和应用列表。");
        return nil;
    }
    // Batch424: an empty apps list is an error, never a catalog:
    // it must not overwrite a good cache (Store keeps the old one).
    if (![[feed objectForKey:@"apps"] count]) {
        if (error) *error = LCSVError(@"源返回空应用列表，已保留缓存。");
        return nil;
    }
    LCSVCatalog *catalog = [self new];
    catalog.name = StringValue([feed objectForKey:@"name"]);
    catalog.icon = ResourceURL([feed objectForKey:@"iconURL"], address);
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableDictionary *dateFormatters = [NSMutableDictionary new];
    for (id row in [feed objectForKey:@"apps"]) {
        if (![row isKindOfClass:NSDictionary.class]) continue;
        if (!StringValue([row objectForKey:@"name"]).length || !StringValue([row objectForKey:@"bundleIdentifier"]).length) continue;
        LCSVApp *app = [LCSVApp new];
        app.name = StringValue([row objectForKey:@"name"]);
        app.bundleID = StringValue([row objectForKey:@"bundleIdentifier"]);
        app.developer = StringValue([row objectForKey:@"developerName"]);
        // Batch395: category is not in the AltStore spec, but some
        // feeds carry it under one of these keys (string, first
        // array element, or a {name:…} dict).
        static NSArray *categoryKeys;
        static dispatch_once_t categoryOnce;
        dispatch_once(&categoryOnce, ^{
            categoryKeys = @[@"category", @"categories", @"genre", @"genres",
                             @"primaryGenre", @"primaryGenreName", @"appCategory"];
        });
        for (NSString *key in categoryKeys) {
            id value = [row objectForKey:key];
            if ([value isKindOfClass:NSArray.class]) value = [(NSArray *)value firstObject];
            if ([value isKindOfClass:NSDictionary.class]) value = [(NSDictionary *)value objectForKey:@"name"];
            app.category = StringValue(value);
            if (app.category.length) break;
        }
        app.icon = ResourceURL([row objectForKey:@"iconURL"], address);
        if (!catalog.icon) catalog.icon = app.icon;
        app.fullDescription = StringValue([row objectForKey:@"localizedDescription"]);
        if (!app.fullDescription.length) app.fullDescription = StringValue([row objectForKey:@"versionDescription"]);
        app.summary = StringValue([row objectForKey:@"subtitle"]);
        if (!app.summary.length) app.summary = app.fullDescription;
        app.version = StringValue([row objectForKey:@"version"]);
        app.build = StringValue([row objectForKey:@"buildVersion"]);
        app.releaseNotes = StringValue([row objectForKey:@"versionDescription"]);
        BOOL compatibleLegacy = IsCompatible(row, systemVersion);
        app.download = compatibleLegacy ? ResourceURL([row objectForKey:@"downloadURL"], address) : nil;
        id date = compatibleLegacy ? [row objectForKey:@"versionDate"] : nil;
        if ([row objectForKey:@"size"] && [[row objectForKey:@"size"] isKindOfClass:NSNumber.class])
            app.size = [row objectForKey:@"size"];
        NSMutableArray *shots = [NSMutableArray array];
        id shotList = [row objectForKey:@"screenshotURLs"] ?: [row objectForKey:@"app_screenshots"] ?: [row objectForKey:@"screenshots"];
        if ([shotList isKindOfClass:NSArray.class]) {
            for (id shot in shotList) {
                NSURL *url = ResourceURL(shot, address);
                if (!url && [shot isKindOfClass:NSDictionary.class]) url = ResourceURL([shot objectForKey:@"imageURL"] ?: [shot objectForKey:@"url"], address);
                if (url) [shots addObject:url];
            }
        }
        app.screenshots = shots;
        // Batch424: one pass over versions[] (was three). The
        // latest release is chosen by version/build/date order,
        // not by feed position, and size/notes/date come from
        // that same entry. History is every downloadable
        // release, newest first, de-duplicated.
        NSMutableArray *history = [NSMutableArray array];
        if ([[row objectForKey:@"versions"] isKindOfClass:NSArray.class] &&
            [[row objectForKey:@"versions"] count]) {
            NSDictionary *best = nil, *bestAny = nil;
            NSMutableSet *seenHistory = [NSMutableSet set];
            for (id release in [row objectForKey:@"versions"]) {
                if (![release isKindOfClass:NSDictionary.class]) continue;
                NSURL *url = ResourceURL([release objectForKey:@"downloadURL"], address);
                NSString *version = StringValue([release objectForKey:@"version"]);
                if (!version.length) continue;
                NSString *build = StringValue([release objectForKey:@"buildVersion"]);
                if (url) {
                    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", version, build, url.absoluteString];
                    if (![seenHistory containsObject:key]) {
                        [seenHistory addObject:key];
                        [history addObject:@{@"version": LCSVDisplayVersion(version, build), @"url": url}];
                    }
                }
                NSMutableDictionary *entry = [@{@"version": version, @"build": build} mutableCopy];
                if (url) entry[@"url"] = url;
                if ([[release objectForKey:@"size"] isKindOfClass:NSNumber.class]) entry[@"size"] = [release objectForKey:@"size"];
                NSString *notes = StringValue([release objectForKey:@"localizedDescription"]);
                if (notes.length) entry[@"notes"] = notes;
                if (StringValue([release objectForKey:@"date"]).length) entry[@"date"] = [release objectForKey:@"date"];
                BOOL newerAny = !bestAny;
                if (bestAny) {
                    NSComparisonResult r;
                    if (LCSVCompareVersions(version, bestAny[@"version"], &r) && r != NSOrderedSame)
                        newerAny = r == NSOrderedDescending;
                    else if (LCSVCompareVersions(build, bestAny[@"build"], &r) && r != NSOrderedSame)
                        newerAny = r == NSOrderedDescending;
                }
                if (newerAny) bestAny = entry;
                if (!url || !IsCompatible(release, systemVersion)) continue;
                BOOL newer = !best;
                if (best) {
                    NSComparisonResult r;
                    if (LCSVCompareVersions(version, best[@"version"], &r) && r != NSOrderedSame)
                        newer = r == NSOrderedDescending;
                    else if (LCSVCompareVersions(build, best[@"build"], &r) && r != NSOrderedSame)
                        newer = r == NSOrderedDescending;
                }
                if (newer) best = entry;
            }
            NSDictionary *chosen = best ?: bestAny;
            if (chosen) {
                BOOL matchesLegacy = [app.version isEqualToString:chosen[@"version"]] &&
                    (!app.build.length || [app.build isEqualToString:chosen[@"build"]]);
                app.version = chosen[@"version"];
                app.build = chosen[@"build"];
                app.download = best ? best[@"url"] : nil;   // none compatible: display only
                if (chosen[@"size"]) app.size = chosen[@"size"];
                if (chosen[@"notes"]) app.releaseNotes = chosen[@"notes"];
                else if (!matchesLegacy) app.releaseNotes = @"";
                date = chosen[@"date"] ?: (matchesLegacy ? [row objectForKey:@"versionDate"] : nil);
            } else {
                app.download = nil;
                date = nil;
            }
            SortHistoryNewestFirst(history);
        } else if (app.download && app.version.length) {
            [history addObject:@{@"version": app.displayVersion, @"url": app.download}];
        }
        app.history = history;
        app.updateDate = ReleaseDate(date, dateFormatters);
        [apps addObject:app];
    }
    // Batch418: flat feeds (e.g. AppTesters) list every release
    // as its own apps[] row with the same bundleIdentifier and
    // no nested versions[]; the old rows were dropped by the
    // bundleID dedup downstream, so history read as empty.
    // Merge same-bundleID rows here at decode: newest row is
    // the app, every row's version/download joins its history.
    {
        NSMutableArray *merged = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSMutableArray<LCSVApp *> *> *groups = [NSMutableDictionary dictionary];
        NSMutableArray<NSString *> *order = [NSMutableArray array];
        for (LCSVApp *app in apps) {
            NSString *key = app.bundleID.length ? app.bundleID : app.name;
            if (!groups[key]) { groups[key] = [NSMutableArray array]; [order addObject:key]; }
            [groups[key] addObject:app];
        }
        NSComparator newestFirst = ^NSComparisonResult(LCSVApp *a, LCSVApp *b) {
            NSComparisonResult r;
            if (LCSVCompareVersions(a.version, b.version, &r) && r != NSOrderedSame)
                return r == NSOrderedDescending ? NSOrderedAscending : NSOrderedDescending;
            if (LCSVCompareVersions(a.build, b.build, &r) && r != NSOrderedSame)
                return r == NSOrderedDescending ? NSOrderedAscending : NSOrderedDescending;
            if (a.updateDate && b.updateDate) return [b.updateDate compare:a.updateDate];
            if (a.updateDate) return NSOrderedAscending;
            if (b.updateDate) return NSOrderedDescending;
            return NSOrderedSame;
        };
        for (NSString *key in order) {
            NSArray<LCSVApp *> *group = groups[key];
            if (group.count == 1) { [merged addObject:group.firstObject]; continue; }
            NSArray<LCSVApp *> *sorted = [group sortedArrayWithOptions:NSSortStable usingComparator:newestFirst];
            LCSVApp *main = sorted.firstObject;
            // Prefer the newest downloadable row as the app when
            // the newest row itself has no compatible download.
            if (!main.download) {
                for (LCSVApp *candidate in sorted) if (candidate.download) { main = candidate; break; }
            }
            NSMutableArray *history = [NSMutableArray array];
            NSMutableSet *seen = [NSMutableSet set];
            void (^addEntry)(NSString *, NSURL *) = ^(NSString *version, NSURL *url) {
                if (!version.length || !url) return;
                NSString *entryKey = [NSString stringWithFormat:@"%@|%@", version, url.absoluteString];
                if ([seen containsObject:entryKey]) return;
                [seen addObject:entryKey];
                [history addObject:@{@"version": version, @"url": url}];
            };
            for (LCSVApp *row in sorted) {
                addEntry(row.displayVersion, row.download);
                for (NSDictionary *entry in row.history) addEntry(entry[@"version"], entry[@"url"]);
                // Fill gaps on the main row from older rows.
                if (!main.icon) main.icon = row.icon;
                if (!main.screenshots.count) main.screenshots = row.screenshots;
                if (!main.developer.length) main.developer = row.developer;
                if (!main.category.length) main.category = row.category;
                if (!main.size) main.size = row.size;
                if (!main.fullDescription.length) main.fullDescription = row.fullDescription;
                if (!main.summary.length) main.summary = row.summary;
            }
            SortHistoryNewestFirst(history);
            main.history = history;
            [merged addObject:main];
        }
        apps = merged;
    }
    if (!apps.count) {
        if (error) *error = LCSVError(@"源应用列表为空，已保留缓存。");
        return nil;
    }
    for (LCSVApp *app in apps) app.sourceName = catalog.name;
    catalog.apps = apps;
    return catalog;
}
@end

