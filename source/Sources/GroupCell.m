#import "GroupCell.h"
#import <QuartzCore/QuartzCore.h>
#import <CommonCrypto/CommonDigest.h>
#import <math.h>
#import <ImageIO/ImageIO.h>

static CGFloat const LCSVGroupRadius = 26.0;   // only used in this file

#pragma mark - 图片磁盘缓存

static NSURL *LCSVImageCacheDirectory(void) {
    static NSURL *directory;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *root = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        directory = [root URLByAppendingPathComponent:@"SimpleIconCache" isDirectory:YES];
        // Batch420 (user: 历史后台清理/只缓存图标): icons live in
        // their own cache; the old mixed icon+screenshot cache is
        // removed in the background on first use, so historical
        // screenshots do not stay on disk. Shown icons re-cache once.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [NSFileManager.defaultManager removeItemAtURL:
                [root URLByAppendingPathComponent:@"SimpleImageCache" isDirectory:YES] error:nil];
        });
    });
    return directory;
}
static NSURL *LCSVImageCacheFile(NSURL *url) {
    if (!url.absoluteString.length || url.isFileURL) return nil;
    NSData *utf8 = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8.length) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(utf8.bytes, (CC_LONG)utf8.length, hash);
    static const char hex[] = "0123456789abcdef";
    char name[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (unsigned i = 0; i < sizeof hash; i++) {
        name[i * 2] = hex[hash[i] >> 4];
        name[i * 2 + 1] = hex[hash[i] & 0x0f];
    }
    name[sizeof name - 1] = 0;
    return [LCSVImageCacheDirectory() URLByAppendingPathComponent:
            [NSString stringWithUTF8String:name]];
}
// URLs already written this launch: merged icon loads and repeated
// cell displays must not rewrite the same file over and over.
static NSMutableSet<NSString *> *LCSVImageCacheWritten(void) {
    static NSMutableSet *written;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ written = [NSMutableSet new]; });
    return written;
}
NSData *LCSVCachedImageData(NSURL *url) {
    NSURL *file = LCSVImageCacheFile(url);
    // Mapped: decoding a 126px thumbnail must not copy the whole file.
    return file ? [NSData dataWithContentsOfURL:file
                                        options:NSDataReadingMappedIfSafe error:nil] : nil;
}
void LCSVCacheImageData(NSData *data, NSURL *url) {
    NSURL *file = LCSVImageCacheFile(url);
    // 图标不该有几十 MB；超限多半不是图标，不落盘防缓存污染/爆盘。
    if (!file || !data.length || data.length > 32 * 1024 * 1024) return;
    @synchronized (LCSVImageCacheWritten()) {
        if ([LCSVImageCacheWritten() containsObject:file.path]) return;
        if (LCSVImageCacheWritten().count > 4096) [LCSVImageCacheWritten() removeAllObjects];
        [LCSVImageCacheWritten() addObject:file.path];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:nil];
        if (![data writeToURL:file options:NSDataWritingAtomic error:nil]) {
            @synchronized (LCSVImageCacheWritten()) {
                [LCSVImageCacheWritten() removeObject:file.path];
            }
            return;
        }
        // Prune once per launch: keep the cache under 50MB,
        // oldest first. Attributes are fetched once per file
        // into entries; the sort/delete passes reuse them
        // (was getResourceValue inside the comparator: O(n log n)
        // attribute lookups).
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSURL *dir = file.URLByDeletingLastPathComponent;
            NSArray<NSURL *> *files = [NSFileManager.defaultManager
                contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[NSURLContentModificationDateKey, NSURLFileSizeKey]
                options:0 error:nil];
            NSMutableArray<NSArray *> *entries = [NSMutableArray arrayWithCapacity:files.count];
            unsigned long long total = 0;
            for (NSURL *f in files) {
                NSDictionary *values = [f resourceValuesForKeys:
                    @[NSURLContentModificationDateKey, NSURLFileSizeKey] error:nil];
                unsigned long long size = [values[NSURLFileSizeKey] unsignedLongLongValue];
                total += size;
                [entries addObject:@[f, @(size),
                                     values[NSURLContentModificationDateKey] ?: NSDate.distantPast]];
            }
            if (total <= 50ULL * 1024 * 1024) return;
            [entries sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
                return [a[2] compare:b[2]];
            }];
            for (NSArray *entry in entries) {
                if (total <= 40ULL * 1024 * 1024) break;
                unsigned long long size = [entry[1] unsignedLongLongValue];
                if ([NSFileManager.defaultManager removeItemAtURL:entry[0] error:nil])
                    total = size >= total ? 0 : total - size;
            }
        });
    });
}

void LCSVInvalidateCachedImageData(NSURL *url) {
    NSURL *file = LCSVImageCacheFile(url);
    if (!file) return;
    @synchronized (LCSVImageCacheWritten()) {
        [LCSVImageCacheWritten() removeObject:file.path];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
    });
}

#pragma mark - 取色

static NSCache *LCSVGroupColorCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 240;
    });
    return cache;
}

static void LCSVRGBToHSL(CGFloat r, CGFloat g, CGFloat b, CGFloat *h, CGFloat *s, CGFloat *l) {
    CGFloat max = MAX(r, MAX(g, b));
    CGFloat min = MIN(r, MIN(g, b));
    CGFloat delta = max - min;
    CGFloat hue = 0;
    if (delta > 0.00001) {
        if (max == r) hue = fmod((g - b) / delta, 6.0);
        else if (max == g) hue = (b - r) / delta + 2.0;
        else hue = (r - g) / delta + 4.0;
        hue *= 60.0;
        if (hue < 0) hue += 360.0;
    }
    CGFloat light = (max + min) / 2.0;
    CGFloat sat = delta == 0 ? 0 : delta / (1.0 - fabs(2.0 * light - 1.0));
    *h = hue;
    *s = MIN(MAX(sat, 0.0), 1.0);
    *l = light;
}

static void LCSVHSLToRGB(CGFloat h, CGFloat s, CGFloat l, CGFloat *r, CGFloat *g, CGFloat *b) {
    CGFloat c = (1.0 - fabs(2.0 * l - 1.0)) * s;
    CGFloat x = c * (1.0 - fabs(fmod(h / 60.0, 2.0) - 1.0));
    CGFloat m = l - c / 2.0;
    CGFloat rr = 0, gg = 0, bb = 0;
    if (h < 60)       { rr = c; gg = x; }
    else if (h < 120) { rr = x; gg = c; }
    else if (h < 180) { gg = c; bb = x; }
    else if (h < 240) { gg = x; bb = c; }
    else if (h < 300) { rr = x; bb = c; }
    else              { rr = c; bb = x; }
    *r = rr + m; *g = gg + m; *b = bb + m;
}

/// 缩到 8×8 取加权平均色：跳过透明像素和近黑像素，按
/// 「饱和度 × 明度」加权。深/浅 × 底色/强调色四种组合只差
/// HSL 派生，平均色只算一次（原四次整图绘制）。
static BOOL LCSVAverageColor(UIImage *image, CGFloat *outR, CGFloat *outG, CGFloat *outB) {
    if (!image.CGImage) return NO;
    const size_t side = 8;
    unsigned char pixels[8 * 8 * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!context) return NO;
    CGContextSetInterpolationQuality(context, kCGInterpolationLow);
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), image.CGImage);
    CGContextRelease(context);

    CGFloat totalR = 0, totalG = 0, totalB = 0, weight = 0;
    for (size_t i = 0; i < side * side; i++) {
        CGFloat alpha = pixels[i * 4 + 3] / 255.0;
        if (alpha < 0.4) continue;
        CGFloat r = pixels[i * 4] / 255.0;
        CGFloat g = pixels[i * 4 + 1] / 255.0;
        CGFloat b = pixels[i * 4 + 2] / 255.0;
        CGFloat high = MAX(r, MAX(g, b));
        CGFloat low = MIN(r, MIN(g, b));
        if (high < 0.08) continue;                        // 纯黑不算颜色
        CGFloat saturation = high > 0 ? (high - low) / high : 0;
        CGFloat w = alpha * (0.25 + saturation) * (0.4 + high);
        totalR += r * w;
        totalG += g * w;
        totalB += b * w;
        weight += w;
    }
    if (weight <= 0) return NO;
    *outR = totalR / weight; *outG = totalG / weight; *outB = totalB / weight;
    return YES;
}
static UIColor *LCSVDerivedColor(CGFloat r, CGFloat g, CGFloat b, BOOL dark, BOOL accent) {
    CGFloat h = 0, s = 0, l = 0;
    LCSVRGBToHSL(r, g, b, &h, &s, &l);
    CGFloat outS = accent ? MIN(MAX(s, 0.45), 0.85) : MIN(MAX(s, 0.30), 0.70);
    CGFloat outL = accent ? (dark ? 0.62 : 0.50) : (dark ? 0.20 : 0.88);
    LCSVHSLToRGB(h, outS, outL, &r, &g, &b);
    return [UIColor colorWithRed:r green:g blue:b alpha:accent ? 1.0 : 0.92];
}

static NSString *LCSVGroupColorKey(NSURL *icon, BOOL dark, BOOL accent) {
    return [NSString stringWithFormat:@"%d|%d|%@", dark ? 1 : 0, accent ? 1 : 0, icon.absoluteString];
}

/// 在途取色的等待者：同一图标只算一次，多个单元格共享结果。
/// 只在主线程增删（resolve/seed 入口与完成回调都在主线程）。
static NSMutableDictionary<NSString *, NSMutableArray<void (^)(void)> *> *LCSVGroupColorWaiters(void) {
    static NSMutableDictionary *waiters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ waiters = [NSMutableDictionary new]; });
    return waiters;
}

/// 失败负缓存：无缓存图标/坏图/无色图 60 秒内不再重复读盘解码；
/// 图标真正显示后 seed 会清掉负缓存重新算。只在主线程增删。
static NSMutableDictionary<NSString *, NSDate *> *LCSVGroupColorFailures(void) {
    static NSMutableDictionary *failures;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ failures = [NSMutableDictionary new]; });
    return failures;
}
static BOOL LCSVGroupColorRecentlyFailed(NSString *key) {
    NSDate *failedAt = LCSVGroupColorFailures()[key];
    return failedAt && -failedAt.timeIntervalSinceNow < 60;
}

/// 后台算色、主线程回填。成功才回调 ready；失败记负缓存、
/// 不回调、不重试——调用方保持兜底色，图标真正显示后由
/// LCSVSeedGroupColors 再触发上色，不形成网络/刷新循环。
static void LCSVFinishGroupColors(NSArray<NSString *> *keys, UIImage *image) {
    // keys 形如 "dark|accent|url"；平均色只算一次，四种组合派生。
    CGFloat r = 0, g = 0, b = 0;
    BOOL ok = LCSVAverageColor(image, &r, &g, &b);
    NSMutableDictionary<NSString *, UIColor *> *colors = [NSMutableDictionary new];
    if (ok) {
        for (NSString *key in keys) {
            BOOL dark = [key hasPrefix:@"1|"];
            BOOL accent = key.length > 2 && [key characterAtIndex:2] == '1';
            colors[key] = LCSVDerivedColor(r, g, b, dark, accent);
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray<void (^)(void)> *ready = [NSMutableArray new];
        for (NSString *key in keys) {
            [ready addObjectsFromArray:LCSVGroupColorWaiters()[key] ?: @[]];
            [LCSVGroupColorWaiters() removeObjectForKey:key];
            if (colors[key]) {
                [LCSVGroupColorCache() setObject:colors[key] forKey:key];
                [LCSVGroupColorFailures() removeObjectForKey:key];
            } else {
                if (LCSVGroupColorFailures().count > 512)
                    [LCSVGroupColorFailures() removeAllObjects];
                LCSVGroupColorFailures()[key] = NSDate.date;
            }
        }
        if (colors.count) for (void (^block)(void) in ready) block();
    });
}

/// 只用已缓存的图标取色：内存颜色缓存命中直接返回；否则后台读
/// 已落盘的图标缓存（或本地文件图标）解码算色，先返回 nil 让
/// 调用方用持久化/指纹兜底色。绝不自行下载——没显示过的图标
/// 不发请求、不落盘，也不会与图标加载重复下载。
/// 解码只取 32px 缩略图，不整图解码。
static UIImage *LCSVThumbnail32(CGImageSourceRef source) {
    if (!source) return nil;
    NSDictionary *options = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@32,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES};
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumb) return nil;
    UIImage *image = [UIImage imageWithCGImage:thumb];
    CGImageRelease(thumb);
    return image;
}
static UIColor *LCSVResolveGroupColor(NSURL *icon, BOOL dark, BOOL accent, void (^ready)(void)) {
    if (!icon.absoluteString.length) return nil;
    NSString *key = LCSVGroupColorKey(icon, dark, accent);
    UIColor *cached = [LCSVGroupColorCache() objectForKey:key];
    if (cached) return cached;
    if (LCSVGroupColorRecentlyFailed(key)) return nil;

    NSMutableArray<void (^)(void)> *waiters = LCSVGroupColorWaiters()[key];
    if (waiters) {
        if (ready) [waiters addObject:[ready copy]];
        return nil;
    }
    LCSVGroupColorWaiters()[key] = ready ? [NSMutableArray arrayWithObject:[ready copy]]
                                         : [NSMutableArray new];
    BOOL fileURL = icon.isFileURL;
    NSString *path = icon.path;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        UIImage *image = nil;
        if (fileURL) {
            image = path.length ? LCSVThumbnail32(CGImageSourceCreateWithURL(
                        (__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL)) : nil;
        } else {
            NSData *disk = LCSVCachedImageData(icon);
            image = disk.length ? LCSVThumbnail32(CGImageSourceCreateWithData(
                        (__bridge CFDataRef)disk, NULL)) : nil;
            // 坏缓存（404 页面等）删掉，不让它永久顶着真图标。
            if (disk.length && !image) LCSVInvalidateCachedImageData(icon);
        }
        LCSVFinishGroupColors(@[key], image);
    });
    return nil;
}

void LCSVSeedGroupColors(UIImage *image, NSURL *icon, void (^ready)(void)) {
    if (!image.CGImage || !icon.absoluteString.length) return;
    NSMutableArray<NSString *> *keys = [NSMutableArray new];
    NSString *waitingKey = nil;
    for (int dark = 0; dark <= 1; dark++) {
        for (int accent = 0; accent <= 1; accent++) {
            NSString *key = LCSVGroupColorKey(icon, dark == 1, accent == 1);
            // 真图已显示：清负缓存，以这次为准重新算。
            [LCSVGroupColorFailures() removeObjectForKey:key];
            if ([LCSVGroupColorCache() objectForKey:key]) continue;
            if (LCSVGroupColorWaiters()[key]) {
                if (!waitingKey) waitingKey = key;
            } else {
                LCSVGroupColorWaiters()[key] = [NSMutableArray new];
                [keys addObject:key];
            }
        }
    }
    if (!keys.count) {
        // 都已缓存：直接通知刷新；还在途：挂到在途等待者上，
        // 算完一起刷新（原直接回调会让这一行停在兜底色）。
        if (ready && waitingKey) [LCSVGroupColorWaiters()[waitingKey] addObject:[ready copy]];
        else if (ready) dispatch_async(dispatch_get_main_queue(), ready);
        return;
    }
    if (ready) {
        // ready 挂到第一个 key 上，算完回调一次；其余 key 静默入缓存。
        [LCSVGroupColorWaiters()[keys.firstObject] addObject:[ready copy]];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LCSVFinishGroupColors(keys, image);
    });
}

#pragma mark - 持久化取色

static uint64_t LCSVFingerprint(const char *bytes) {
    uint64_t h = 1469598103934665603ULL;                 // FNV-1a：跨进程稳定
    for (size_t i = 0; bytes && bytes[i]; i++) { h ^= (unsigned char)bytes[i]; h *= 1099511628211ULL; }
    return h;
}

static NSString *LCSVDiskKey(NSString *sourceKey, BOOL dark, BOOL accent) {
    return [NSString stringWithFormat:@"LCSV.group.%llu.%d.%d",
            LCSVFingerprint(sourceKey.UTF8String), dark ? 1 : 0, accent ? 1 : 0];
}

static NSCache<NSString *, UIColor *> *LCSVStoredColorCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 240; });
    return cache;
}
static UIColor *LCSVStoredColor(NSString *key) {
    UIColor *cached = [LCSVStoredColorCache() objectForKey:key];
    if (cached) return cached;
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:key];
    if (!value.length) return nil;
    NSArray<NSString *> *parts = [value componentsSeparatedByString:@","];
    if (parts.count != 4) return nil;
    CGFloat rgba[4];
    for (int i = 0; i < 4; i++) {
        double v = parts[i].doubleValue;
        if (!isfinite(v)) return nil;
        rgba[i] = MIN(MAX(v, 0.0), 1.0);
    }
    UIColor *color = [UIColor colorWithRed:rgba[0] green:rgba[1] blue:rgba[2] alpha:rgba[3]];
    [LCSVStoredColorCache() setObject:color forKey:key];
    return color;
}

static void LCSVStoreColor(NSString *key, UIColor *color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) return;
    NSString *value = [NSString stringWithFormat:@"%.4f,%.4f,%.4f,%.4f", r, g, b, a];
    // 每次显示都走到这里：值没变绝不重写 Defaults。
    if ([[NSUserDefaults.standardUserDefaults stringForKey:key] isEqualToString:value]) {
        [LCSVStoredColorCache() setObject:color forKey:key];
        return;
    }
    [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
    [LCSVStoredColorCache() setObject:color forKey:key];
}

/// 图标还没到手时用的兜底色：同一个 sourceKey 永远同一个色相，柔和、不与别人撞。
static UIColor *LCSVFingerprintColor(NSString *sourceKey, BOOL dark, BOOL accent) {
    CGFloat hue = (CGFloat)(LCSVFingerprint(sourceKey.UTF8String) % 3600) / 10.0;
    CGFloat sat = accent ? 0.58 : 0.40;
    CGFloat light = accent ? (dark ? 0.62 : 0.50) : (dark ? 0.22 : 0.88);
    CGFloat r = 0, g = 0, b = 0;
    LCSVHSLToRGB(hue, sat, light, &r, &g, &b);
    return [UIColor colorWithRed:r green:g blue:b alpha:accent ? 1.0 : 0.92];
}

static UIColor *LCSVColorForSource(NSString *sourceKey, NSURL *icon, BOOL dark, BOOL accent, void (^ready)(void)) {
    NSString *sid = sourceKey.length ? sourceKey : icon.absoluteString;
    if (!sid.length) return accent ? UIColor.systemBlueColor
                                   : (dark ? [UIColor colorWithWhite:1.0 alpha:0.08] : [UIColor colorWithWhite:1.0 alpha:0.78]);
    NSString *key = LCSVDiskKey(sid, dark, accent);

    UIColor *resolved = LCSVResolveGroupColor(icon, dark, accent, ^{
        if (ready) ready();
    });
    if (resolved) {
        LCSVStoreColor(key, resolved);            // 算出来就落盘，下次进入直接命中
        return resolved;
    }

    UIColor *stored = LCSVStoredColor(key);
    if (stored) return stored;                    // 图标还没到，但上次的颜色已经在磁盘上
    return LCSVFingerprintColor(sid, dark, accent);   // 从没算过：先用稳定指纹色顶上
}

UIColor *LCSVGroupBackgroundForSource(NSString *sourceKey, NSURL *icon, BOOL dark, void (^ready)(void)) {
    return LCSVColorForSource(sourceKey, icon, dark, NO, ready);
}

UIColor *LCSVGroupAccentForSource(NSString *sourceKey, NSURL *icon, BOOL dark, void (^ready)(void)) {
    return LCSVColorForSource(sourceKey, icon, dark, YES, ready);
}

CGFloat LCSVScaledSide(CGFloat base) {
    CGFloat scaled = [UIFontMetrics.defaultMetrics scaledValueForValue:base];
    return MIN(MAX(scaled, base), base * 1.35);
}

#pragma mark - 胶囊组单元格

static const CGFloat LCSVCardInset = 4.0;   // 每块胶囊上下各留 4pt，行与行之间就有 8pt 缝

@interface LCSVGroupCell ()
@property(nonatomic,strong,readwrite) UIView *cardView;
@end

@implementation LCSVGroupCell {
    NSUInteger _colorGeneration;   // 复用/换图标后旧的异步取色回调作废
    NSString *_appliedColorKey;    // 已应用状态：同参数重复刷新直接早退
    UIColor *_appliedColor;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:identifier])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    self.contentView.layoutMargins = UIEdgeInsetsMake(12, 14, 12, 14);
    self.contentView.clipsToBounds = NO;
    self.selectionStyle = UITableViewCellSelectionStyleNone;   // 高亮只作用在卡片上
    self.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);   // 系统分隔线关掉

    // 卡片本体：圆角、底色、分隔线都画在它身上；上下各留 LCSVCardInset，
    // 这样同一节里相邻两行天然分开成两块独立胶囊。
    _cardView = [UIView new];
    _cardView.translatesAutoresizingMaskIntoConstraints = NO;
    _cardView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    _cardView.layer.cornerRadius = LCSVGroupRadius;
    _cardView.layer.cornerCurve = kCACornerCurveContinuous;
    _cardView.clipsToBounds = YES;
    _cardView.layoutMargins = UIEdgeInsetsMake(12, 14, 12, 14);
    [self.contentView addSubview:_cardView];
    [NSLayoutConstraint activateConstraints:@[
        [_cardView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [_cardView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [_cardView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:LCSVCardInset],
        [_cardView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-LCSVCardInset]
    ]];

    return self;
}

- (void)setGroupIcon:(NSURL *)groupIcon {
    if (_groupIcon == groupIcon || [_groupIcon isEqual:groupIcon]) return;
    _groupIcon = groupIcon;
    [self refreshGroupAppearance];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.transform = CGAffineTransformIdentity;   // 拖动时的位移不能带到复用的行上
    self.layer.zPosition = 0;
    self.cardView.alpha = 1.0;
    _colorGeneration++;                 // 在途取色回调全部作废，防旧色串行
    _groupIcon = nil;
    _groupSourceKey = nil;
    _plainGroupBackground = NO;
    _appliedColorKey = nil;
    _appliedColor = nil;
    _cardView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    [super setHighlighted:highlighted animated:animated];
    [UIView animateWithDuration:animated ? 0.14 : 0 animations:^{
        self.cardView.alpha = highlighted ? 0.85 : 1.0;
    }];
}

- (void)setGroupSourceKey:(NSString *)groupSourceKey {
    if (_groupSourceKey == groupSourceKey ||
        [_groupSourceKey isEqualToString:groupSourceKey]) return;
    _groupSourceKey = [groupSourceKey copy];
    [self refreshGroupAppearance];
}

- (void)setPlainGroupBackground:(BOOL)plainGroupBackground {
    if (_plainGroupBackground == plainGroupBackground) return;
    _plainGroupBackground = plainGroupBackground;
    [self refreshGroupAppearance];
}

- (void)refreshGroupAppearance {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    NSURL *icon = _groupIcon;
    NSString *sourceKey = _groupSourceKey;
    NSString *appliedKey = [NSString stringWithFormat:@"%d|%d|%@|%@",
        _plainGroupBackground ? 1 : 0, dark ? 1 : 0,
        sourceKey ?: @"", icon.absoluteString ?: @""];
    if ([appliedKey isEqualToString:_appliedColorKey] && _appliedColor &&
        [_cardView.backgroundColor isEqual:_appliedColor]) {
        // 已应用同一状态：普通底色直接早退；取色底色若真色已算好
        // 且与已应用不同才继续（异步回调正是走这条），真色未到
        // 时首个 waiter 仍在途/负缓存中，不重复登记回调。
        if (_plainGroupBackground) return;
        UIColor *resolved = icon.absoluteString.length
            ? [LCSVGroupColorCache() objectForKey:LCSVGroupColorKey(icon, dark, NO)] : nil;
        if (!resolved || [resolved isEqual:_appliedColor]) return;
    }
    _colorGeneration++;
    if (_plainGroupBackground) {
        // Batch416 (user: 更新页背景取消渲染): plain grouped
        // background, same as the app page pair cards -- no
        // icon-derived tint, no async color callback repaint.
        _cardView.backgroundColor = UIColor.systemGroupedBackgroundColor;
        _appliedColorKey = appliedKey;
        _appliedColor = _cardView.backgroundColor;
        return;
    }
    NSUInteger generation = _colorGeneration;
    __weak typeof(self) weakSelf = self;
    _cardView.backgroundColor = LCSVGroupBackgroundForSource(sourceKey, icon, dark, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        // 复用/换源/换外观后旧回调直接丢弃，不把上一行的颜色刷上来。
        if (!strongSelf || strongSelf->_colorGeneration != generation) return;
        if (![strongSelf->_groupIcon isEqual:icon] &&
            strongSelf->_groupIcon != icon) return;
        if (![strongSelf->_groupSourceKey isEqualToString:sourceKey] &&
            strongSelf->_groupSourceKey != sourceKey) return;
        [strongSelf refreshGroupAppearance];
    });
    _appliedColorKey = appliedKey;
    _appliedColor = _cardView.backgroundColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle ||
        previousTraitCollection.preferredContentSizeCategory != self.traitCollection.preferredContentSizeCategory) {
        [self refreshGroupAppearance];
    }
}

@end
