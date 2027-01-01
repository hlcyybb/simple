#import "AppCell.h"
#import <ImageIO/ImageIO.h>
#import <math.h>

// Shared in-flight icon/screenshot loader: same URL+resolution
// downloads once for all rows (was one whole-package data task
// per cell), response headers over the cap cancel before the
// body arrives, and accumulated data is capped while streaming.
@interface LCSVIconLoadEntry : NSObject
@property(nonatomic,copy) NSString *key;
@property(nonatomic,strong) NSMutableData *data;
@property(nonatomic,strong) NSMutableArray<void (^)(NSData *)> *waiters;
@property(nonatomic,strong) NSURLSessionDataTask *task;
@property(nonatomic) BOOL failed;
@end
@implementation LCSVIconLoadEntry
@end
@interface LCSVIconLoader : NSObject <NSURLSessionDataDelegate>
@property(nonatomic,strong) NSURLSession *session;
@property(nonatomic,strong) NSMutableDictionary<NSString *, LCSVIconLoadEntry *> *byKey;
@property(nonatomic,strong) NSMutableDictionary<NSNumber *, LCSVIconLoadEntry *> *byTask;
@end
@implementation LCSVIconLoader
+ (instancetype)shared {
    static LCSVIconLoader *loader;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        loader = [self new];
        loader.byKey = [NSMutableDictionary new];
        loader.byTask = [NSMutableDictionary new];
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 1;   // delegate state serial; network stays parallel
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.defaultSessionConfiguration;
        config.HTTPMaximumConnectionsPerHost = 6;
        loader.session = [NSURLSession sessionWithConfiguration:config delegate:loader delegateQueue:queue];
    });
    return loader;
}
+ (NSString *)keyForURL:(NSURL *)url full:(BOOL)full {
    return full ? [url.absoluteString stringByAppendingString:@"#full"] : url.absoluteString;
}
// Returns the waiter token for cancelWaiter:forKey:.
- (id)loadURL:(NSURL *)url full:(BOOL)full waiter:(void (^)(NSData *))waiter {
    void (^token)(NSData *) = [waiter copy];
    NSString *key = [LCSVIconLoader keyForURL:url full:full];
    NSURLSessionDataTask *task = nil;
    @synchronized (self) {
        LCSVIconLoadEntry *entry = self.byKey[key];
        if (entry) {
            [entry.waiters addObject:token];
            return token;
        }
        entry = [LCSVIconLoadEntry new];
        entry.key = key;
        entry.data = [NSMutableData new];
        entry.waiters = [NSMutableArray arrayWithObject:token];
        entry.task = [self.session dataTaskWithURL:url];
        self.byKey[key] = entry;
        self.byTask[@(entry.task.taskIdentifier)] = entry;
        task = entry.task;
    }
    [task resume];
    return token;
}
- (void)cancelWaiter:(id)token forKey:(NSString *)key {
    if (!token || !key) return;
    NSURLSessionDataTask *task = nil;
    @synchronized (self) {
        LCSVIconLoadEntry *entry = self.byKey[key];
        [entry.waiters removeObject:token];
        if (entry && !entry.waiters.count) {
            [self.byKey removeObjectForKey:key];
            [self.byTask removeObjectForKey:@(entry.task.taskIdentifier)];
            task = entry.task;
        }
    }
    [task cancel];   // last waiter gone: stop the download
}
- (LCSVIconLoadEntry *)entryForTask:(NSURLSessionTask *)task {
    @synchronized (self) { return self.byTask[@(task.taskIdentifier)]; }
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    LCSVIconLoadEntry *entry = [self entryForTask:task];
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
        ? ((NSHTTPURLResponse *)response).statusCode : 200;
    int64_t expected = response.expectedContentLength;
    if (!entry || status < 200 || status >= 300 || expected > 32 * 1024 * 1024) {
        entry.failed = YES;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveData:(NSData *)data {
    LCSVIconLoadEntry *entry = [self entryForTask:task];
    if (!entry || entry.failed) return;
    [entry.data appendData:data];
    if (entry.data.length > 32 * 1024 * 1024) {
        entry.failed = YES;
        [task cancel];
    }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    LCSVIconLoadEntry *entry = nil;
    NSArray<void (^)(NSData *)> *waiters = nil;
    @synchronized (self) {
        entry = self.byTask[@(task.taskIdentifier)];
        if (entry) {
            [self.byTask removeObjectForKey:@(task.taskIdentifier)];
            if (self.byKey[entry.key] == entry) [self.byKey removeObjectForKey:entry.key];
            waiters = entry.waiters.copy;
        }
    }
    if (!entry) return;
    NSData *data = (!error && !entry.failed && entry.data.length) ? entry.data : nil;
    // Decode off the serial delegate queue so one screenshot
    // thumbnail cannot stall every other icon's callbacks.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (void (^waiter)(NSData *) in waiters) waiter(data);
    });
}
@end

@implementation LCSVIconView {
    NSURL *_url;
    NSString *_loadKey;
    id _loadToken;
    void (^_completion)(UIImage *);
    BOOL _loaded;              // 当前显示的是真图（不是占位图）
    BOOL _loading;             // 在途（含读盘阶段，_task 还没建）
    BOOL _loadedFull;          // 真图对应的 fullResolution 档位
    NSUInteger _generation;    // 换地址/复用后旧任务回调作废
    NSDate *_failedAt;         // 最近一次失败时间（同地址冷却防重试风暴）
    NSURL *_failedURL;
}

/// 图标与截图分开限额：图标小而多，截图大而少，
/// 都按解码后字节数计费，220 张大图也不会爆内存。
static NSCache *LCSVIconMemoryCache(BOOL fullResolution) {
    static NSCache *icons, *shots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        icons = [NSCache new];
        icons.countLimit = 220;
        icons.totalCostLimit = 24 * 1024 * 1024;
        shots = [NSCache new];
        shots.countLimit = 20;
        shots.totalCostLimit = 48 * 1024 * 1024;
    });
    return fullResolution ? shots : icons;
}

- (void)cancelLoad {
    _generation++;
    [LCSVIconLoader.shared cancelWaiter:_loadToken forKey:_loadKey];
    _loadToken = nil;
    _loadKey = nil;
    _url = nil;
    _completion = nil;
    _loaded = NO;
    _loading = NO;
    self.image = nil;
}

- (void)load:(NSURL *)url placeholder:(NSString *)symbol {
    [self load:url placeholder:symbol completion:nil];
}

- (void)load:(NSURL *)url placeholder:(NSString *)symbol completion:(void (^)(UIImage *))completion {
    BOOL full = self.fullResolution;
    if (_url && [_url isEqual:url] && _loadedFull == full) {
        if (_loaded && self.image) {
            // 真图已在显示：立刻回调真图。
            if (completion) completion(self.image);
            return;
        }
        if (_loading) {
            // 还在读盘/下载：只登记回调，绝不拿占位图当真图回调，
            // 也不重复发起同一地址的加载。
            _completion = [completion copy];
            return;
        }
        if (_failedAt && [_failedURL isEqual:url] &&
            -_failedAt.timeIntervalSinceNow < 30) {
            // 刚失败过：冷却期内不重试、不回调，避免滚动时反复打网络。
            _completion = [completion copy];
            return;
        }
        // 冷却已过或状态异常：落到下面重新加载。
    }
    [LCSVIconLoader.shared cancelWaiter:_loadToken forKey:_loadKey];
    _loadToken = nil;
    _loadKey = nil;
    _generation++;
    NSUInteger generation = _generation;
    _url = url;
    _loaded = NO;
    _loading = YES;
    _loadedFull = full;
    _completion = [completion copy];

    NSCache *cache = LCSVIconMemoryCache(full);
    id cacheKey = url ? (full ? [url.absoluteString stringByAppendingString:@"#full"] : (id)url) : nil;
    UIImage *cached = cacheKey ? [cache objectForKey:cacheKey] : nil;
    if (cached) self.image = cached;
    else {
        static NSMutableDictionary<NSString *, UIImage *> *placeholders;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ placeholders = [NSMutableDictionary new]; });
        UIImage *placeholder = symbol ? placeholders[symbol] : nil;
        if (!placeholder && symbol) {
            placeholder = [UIImage systemImageNamed:symbol];
            if (placeholder) placeholders[symbol] = placeholder;
        }
        self.image = placeholder;
    }
    if (cached) {
        _loaded = YES;
        _loading = NO;
        _failedAt = nil;
        _failedURL = nil;
        if (completion) completion(cached);
        return;
    }
    if (!url) { _loading = NO; return; }

    __weak LCSVIconView *weakSelf = self;
    // 解码成功返回 YES。只在后台调用；显示与回调切回主线程，
    // 且必须仍是同一代次/同一地址才生效（防复用错位）。
    BOOL (^display)(NSData *) = ^BOOL(NSData *data) {
        if (!data.length || data.length > 32 * 1024 * 1024) return NO;
        UIImage *already = cacheKey ? [cache objectForKey:cacheKey] : nil;
        if (already) {
            dispatch_async(dispatch_get_main_queue(), ^{
                LCSVIconView *view = weakSelf;
                if (!view || view->_generation != generation ||
                    ![view->_url isEqual:url]) return;
                view->_loaded = YES;
                view->_loading = NO;
                view->_loadToken = nil;
                view->_loadKey = nil;
                view->_failedAt = nil;
                view->_failedURL = nil;
                view.image = already;
                void (^done)(UIImage *) = view->_completion;
                view->_completion = nil;
                if (done) done(already);
            });
            return YES;
        }
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source) return NO;
        NSDictionary *options = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
            (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@(full ? 1600 : 126),
            (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES};
        CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        CFRelease(source);
        if (!thumb) return NO;
        UIImage *image = [UIImage imageWithCGImage:thumb];
        NSUInteger cost = CGImageGetWidth(thumb) * CGImageGetHeight(thumb) * 4;
        CGImageRelease(thumb);
        if (!image) return NO;
        if (cacheKey) [cache setObject:image forKey:cacheKey cost:cost];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCSVIconView *view = weakSelf;
            if (!view || view->_generation != generation ||
                ![view->_url isEqual:url]) return;
            view->_loaded = YES;
            view->_loading = NO;
            view->_loadToken = nil;
            view->_loadKey = nil;
            view->_failedAt = nil;
            view->_failedURL = nil;
            view.image = image;
            void (^done)(UIImage *) = view->_completion;
            view->_completion = nil;
            if (done) done(image);
        });
        return YES;
    };
    void (^markFailed)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            LCSVIconView *view = weakSelf;
            if (!view || view->_generation != generation ||
                ![view->_url isEqual:url]) return;
            view->_loadToken = nil;
            view->_loadKey = nil;
            view->_loading = NO;
            view->_failedAt = [NSDate date];
            view->_failedURL = url;
            // 失败不回调：占位图继续显示，取色保持兜底色。
        });
    };
    void (^startDownload)(void) = ^{
        LCSVIconView *view = weakSelf;
        if (!view || view->_generation != generation ||
            ![view->_url isEqual:url]) return;
        // Batch420 (user: 只缓存图标,没加载过的不缓存): only
        // icons touch the disk cache. Screenshots/preview
        // (fullResolution) are memory-only and never written to
        // disk; nothing is pre-cached before it is shown.
        BOOL diskCache = !full;
        view->_loadKey = [LCSVIconLoader keyForURL:url full:full];
        view->_loadToken = [LCSVIconLoader.shared loadURL:url full:full
            waiter:^(NSData *data) {
            // HTTP 状态/超限已在 loader 的响应头阶段验过。
            if (!data.length) { markFailed(); return; }
            // 先解码验证，能解出图才落盘，坏数据不污染缓存。
            if (display(data)) {
                if (diskCache) LCSVCacheImageData(data, url);
            } else {
                markFailed();
            }
        }];
    };

    if (url.isFileURL) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (!display([NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil])) markFailed();
        });
    } else if (full) {
        startDownload();
    } else {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSData *disk = LCSVCachedImageData(url);
            if (disk.length && display(disk)) return;
            // 坏缓存失效后走网络，不让它永久顶着真图标。
            if (disk.length) LCSVInvalidateCachedImageData(url);
            dispatch_async(dispatch_get_main_queue(), startDownload);
        });
    }
}
- (void)dealloc { [LCSVIconLoader.shared cancelWaiter:_loadToken forKey:_loadKey]; }
@end

#pragma mark - 普通列表行

@implementation LCSVAppCell {
    LCSVIconView *_icon;
    UILabel *_name, *_meta, *_summary;
    UIButton *_button;
    UIProgressView *_progress;
    NSLayoutConstraint *_iconWidth, *_iconHeight;
    BOOL _actionEnabled;
    LCSVApp *_app;
    void (^_install)(LCSVApp *);
    // 已显示配置签名：进度 tick 时同签名只走 updateProgressOnly。
    NSArray *_shownInstalled;
    NSString *_shownAction, *_shownFailure, *_shownBaseSummary;
    NSString *_shownName, *_shownSummary, *_shownDisplayVersion;
    NSString *_shownNameOverride;
    NSURL *_shownIcon, *_shownIconOverride, *_seededIconURL;
    BOOL _shownUpdate, _shownEnabled, _hasShown;
    NSString *_progressTitle;
}

static UILabel *RowLabel(UIFontTextStyle style, UIColor *color) {
    UILabel *label = [UILabel new];
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    // Batch425 (user: 移位): name/meta wrapping to a second
    // line changed the row height and shifted every row
    // below (long version text, failure text). One line,
    // truncated -- row height is now constant.
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:identifier])) return nil;

    _icon = [LCSVIconView new];
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    _icon.layer.cornerRadius = 9;
    _icon.layer.cornerCurve = kCACornerCurveContinuous;
    _icon.clipsToBounds = YES;
    _iconWidth = [_icon.widthAnchor constraintEqualToConstant:LCSVScaledSide(48)];
    _iconHeight = [_icon.heightAnchor constraintEqualToConstant:LCSVScaledSide(48)];
    _iconWidth.active = YES;
    _iconHeight.active = YES;

    _name = RowLabel(UIFontTextStyleSubheadline, UIColor.labelColor);
    _meta = RowLabel(UIFontTextStyleCaption2, UIColor.secondaryLabelColor);
    _summary = RowLabel(UIFontTextStyleCaption2, UIColor.secondaryLabelColor);

    UIStackView *titles = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _meta, _summary]];
    titles.axis = UILayoutConstraintAxisVertical;
    titles.spacing = 2;

    _button = [UIButton buttonWithType:UIButtonTypeSystem];
    // Batch526: text on a state-coloured pill, same as pair cards.
    UIButtonConfiguration *buttonStyle = UIButtonConfiguration.plainButtonConfiguration;
    buttonStyle.buttonSize = UIButtonConfigurationSizeSmall;
    buttonStyle.contentInsets = NSDirectionalEdgeInsetsMake(4, 12, 4, 12);
    buttonStyle.background.cornerRadius = 13;
    buttonStyle.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) { NSMutableDictionary *m = [attrs mutableCopy]; m[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]; return m; };
    _button.configuration = buttonStyle;
    [_button addTarget:self action:@selector(installApp) forControlEvents:UIControlEventTouchUpInside];
    // Fixed minimum width: state icon and 100% both
    // fit, so state/percent changes never shift the row.
    [_button.widthAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    [_button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    // Batch397: button out of the head stack so its centre
    // aligns with the version (meta) line, same as pair cards.
    UIStackView *head = [[UIStackView alloc] initWithArrangedSubviews:@[_icon, titles]];
    head.alignment = UIStackViewAlignmentCenter;
    head.spacing = 12;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[head]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 5;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    _button.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cardView addSubview:stack];
    [self.cardView addSubview:_button];
    // Batch421 (user: 进度条显示方案/根据现在出方案): thin bar
    // along the card's bottom edge, same card, no height change;
    // the pill button shows the percent (see showApp:).
    _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progress.translatesAutoresizingMaskIntoConstraints = NO;
    _progress.hidden = YES;
    _progress.trackTintColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.25];
    [self.cardView addSubview:_progress];
    [NSLayoutConstraint activateConstraints:@[
        [_progress.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor constant:14],
        [_progress.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor constant:-14],
        [_progress.bottomAnchor constraintEqualToAnchor:self.cardView.bottomAnchor constant:-5],
        [_progress.heightAnchor constraintEqualToConstant:3]
    ]];

    UILayoutGuide *m = self.cardView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:_button.leadingAnchor constant:-12],
        [stack.topAnchor constraintEqualToAnchor:m.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:m.bottomAnchor],
        [_button.trailingAnchor constraintEqualToAnchor:m.trailingAnchor constant:8],
        [_button.centerYAnchor constraintEqualToAnchor:_meta.centerYAnchor]  // Batch413: 跟版本号同行
    ]];
    return self;
}

- (void)updateProgressOnly:(NSDictionary *)progress {
    double fraction = progress ? [progress[@"fraction"] doubleValue] : -2;
    if (!isfinite(fraction)) fraction = -1;
    _actionEnabled = _shownEnabled && !progress;
    NSString *title = progress
        ? (fraction >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)lround(MIN(1, fraction) * 100)]
                         : (progress[@"stage"] ?: @"处理中"))
        : _shownAction;
    if (![title isEqualToString:_progressTitle]) {
        _progressTitle = [title copy];
        UIButtonConfiguration *style = _button.configuration;
        style.title = title;
        style.image = nil;
        _button.configuration = style;
    }
    NSString *summary = _shownBaseSummary;
    if (progress) {
        NSString *stage = progress[@"stage"] ?: @"";
        summary = fraction >= 0
            ? [NSString stringWithFormat:@"%@中 %ld%%", stage, (long)lround(MIN(1, fraction) * 100)]
            : [stage stringByAppendingString:@"中…"];
    }
    if (![summary isEqualToString:_summary.text]) _summary.text = summary;
    BOOL hidden = !progress;
    if (_progress.hidden != hidden) _progress.hidden = hidden;
    float value = (float)MAX(0, MIN(1, fraction));
    if (fabsf(_progress.progress - value) > 0.001f)
        [_progress setProgress:value animated:NO];
}

- (void)showApp:(LCSVApp *)app installed:(NSArray<LCSVInstalledVersion *> *)installed
         update:(BOOL)update title:(NSString *)action enabled:(BOOL)enabled
       progress:(NSDictionary *)progress failure:(NSString *)failure
        install:(void (^)(LCSVApp *))install {
    if (!app) return;
    // Progress tick reconfigure: same app/config as last show --
    // only the progress parts change. Full reconfigure (labels,
    // button colours, icon load + colour seed) runs once per row
    // content, not per percent.
    if (_hasShown && _app == app && _shownInstalled == installed &&
        _shownUpdate == update && _shownEnabled == enabled &&
        [_shownAction isEqualToString:action] &&
        ((_shownFailure == failure) || [_shownFailure isEqualToString:failure]) &&
        ((_shownNameOverride == self.displayNameOverride) ||
         [_shownNameOverride isEqualToString:self.displayNameOverride]) &&
        ((_shownIconOverride == self.iconOverride) ||
         [_shownIconOverride isEqual:self.iconOverride]) &&
        ((_shownName == app.name) || [_shownName isEqualToString:app.name]) &&
        ((_shownSummary == app.summary) || [_shownSummary isEqualToString:app.summary]) &&
        ((_shownIcon == app.icon) || [_shownIcon isEqual:app.icon]) &&
        [_shownDisplayVersion isEqualToString:[app displayVersion]]) {
        _install = [install copy];
        [self updateProgressOnly:progress];
        return;
    }
    _app = app;
    _install = [install copy];
    _hasShown = YES;
    _shownInstalled = installed;
    _shownUpdate = update;
    _shownEnabled = enabled;
    _shownAction = [action copy];
    _shownFailure = [failure copy];
    _shownName = [app.name copy];
    _shownSummary = [app.summary copy];
    _shownIcon = app.icon;
    _shownNameOverride = [self.displayNameOverride copy];
    _shownIconOverride = self.iconOverride;
    _name.text = self.displayNameOverride.length ? self.displayNameOverride : app.name;
    NSString *target = [app displayVersion];
    _shownDisplayVersion = [target copy];
    NSString *local = LCSVInstalledVersionText(installed);
    if (local && target.length) {
        _meta.text = [NSString stringWithFormat:@"%@ · %@ %@", local, update ? @"可更新至" : @"源版本", target];
    } else {
        _meta.text = local ?: (target.length ? target : app.bundleID);
    }
    // Summary line always reserved (blank when empty):
    // progress/failure appearing must not grow the row.
    _shownBaseSummary = failure.length ? failure
        : (app.summary.length ? app.summary : @" ");
    _summary.hidden = NO;
    // Batch421 (user: 颜色都变了/禁用什么): never set
    // enabled=NO -- the system greys the icon.
    // Keep the state colour; taps are gated in installApp.
    _button.enabled = YES;
    UIButtonConfiguration *style = _button.configuration;
    style.image = nil;
    // Batch526: 安装蓝/更新橙/已安装绿/待重启灰 pill, white text.
    UIColor *state = [action isEqualToString:@"更新"] ? UIColor.systemOrangeColor
        : ([action isEqualToString:@"已安装"] ? UIColor.systemGreenColor
        : ([action isEqualToString:@"待重启"] ? UIColor.systemGrayColor : UIColor.systemBlueColor));
    style.background.backgroundColor = state;
    style.baseForegroundColor = UIColor.whiteColor;
    _button.configuration = style;
    _progressTitle = nil;   // force title apply in updateProgressOnly
    _button.alpha = 1;   // Batch421: no grey wash while busy
    _progress.progressTintColor = state;
    _button.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", action, app.name];
    [self updateProgressOnly:progress];
    NSURL *iconURL = self.iconOverride ?: app.icon;
    __weak typeof(self) weakCell = self;
    [_icon load:iconURL placeholder:@"app" completion:^(UIImage *image) {
        __strong typeof(weakCell) strongCell = weakCell;
        if (!strongCell || !image || strongCell.plainGroupBackground) return;
        if ([strongCell->_seededIconURL isEqual:iconURL]) return;
        strongCell->_seededIconURL = iconURL;
        // 用已显示的图标后台算色（取色本身不下载）；复用换行后不刷旧色。
        LCSVSeedGroupColors(image, iconURL, ^{
            __strong typeof(weakCell) cell = weakCell;
            if (cell && [cell.groupIcon isEqual:iconURL])
                [cell refreshGroupAppearance];
        });
    }];
}

- (void)installApp { if (_actionEnabled && _install && _app.download) _install(_app); }

- (void)prepareForReuse {
    [super prepareForReuse];
    self.displayNameOverride = nil;
    self.iconOverride = nil;
    _install = nil;
    _app = nil;
    _hasShown = NO;
    _shownInstalled = nil;
    _seededIconURL = nil;
    _progressTitle = nil;
    _actionEnabled = NO;
    [_icon cancelLoad];            // 取消旧任务、清旧图，复用不闪上一行
    _name.text = nil;
    _meta.text = nil;
    _summary.text = nil;
    _progress.hidden = YES;
    [_progress setProgress:0 animated:NO];
    _button.accessibilityLabel = nil;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.preferredContentSizeCategory !=
        self.traitCollection.preferredContentSizeCategory) {
        _iconWidth.constant = LCSVScaledSide(48);
        _iconHeight.constant = LCSVScaledSide(48);
    }
}
@end
