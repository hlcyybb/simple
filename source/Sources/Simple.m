// Simple: framework + LC iPad identification (host body only).
// APP page: privacy fixed left, overflow fixed right (add app /
// wallpaper / edit desktop), root page only; fixed group 100pt,
// transparent, wallpaper gradient fade. Privacy order: fixed
// group, hidden group, divider, normal apps.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <PhotosUI/PhotosUI.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

// Perf: resolved host classes are cached for the process;
// a miss is negative-cached with a short backoff so a
// not-yet-loaded class cannot make every cell/tick rescan
// the whole class list, yet install retries still land.
static Class SimpleHostClass(NSString *name) {
    static NSMutableDictionary<NSString *, NSValue *> *cache;
    static NSMutableDictionary<NSString *, NSNumber *> *missAt;
    if (!cache) {
        cache = [NSMutableDictionary dictionary];
        missAt = [NSMutableDictionary dictionary];
    }
    NSValue *hit = cache[name];
    if (hit) return (Class)hit.nonretainedObjectValue;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    NSNumber *missed = missAt[name];
    if (missed && now - missed.doubleValue < 0.5) return Nil;
    Class cls = NSClassFromString(
        [@"LiveContainerSwiftUI." stringByAppendingString:name]) ?:
        NSClassFromString(
            [@"LiveContainer." stringByAppendingString:name]) ?:
        NSClassFromString(name);
    if (!cls) {
        NSString *suffix = [@"." stringByAppendingString:name];
        int count = objc_getClassList(NULL, 0);
        if (count > 0) {
            Class __unsafe_unretained *classes =
                (Class __unsafe_unretained *)malloc(sizeof(Class) * count);
            if (classes) {
                count = objc_getClassList(classes, count);
                for (int i = 0; i < count && !cls; i++)
                    if ([NSStringFromClass(classes[i]) hasSuffix:suffix])
                        cls = classes[i];
                free(classes);
            }
        }
    }
    if (cls) {
        cache[name] = [NSValue valueWithNonretainedObject:(id)cls];
        [missAt removeObjectForKey:name];
    } else {
        missAt[name] = @(now);
    }
    return cls;
}
// Perf: class-name substring tests (guest / icon cell /
// skeleton / grid label) run on hot paths; cache the
// verdict per class pointer instead of building the name
// string and scanning it every call.
static NSMutableDictionary<NSValue *,
    NSMutableDictionary<NSString *, NSNumber *> *>
    *SimpleClassNameVerdicts = nil;
static BOOL SimpleClassNameContains(Class cls, NSString *needle) {
    if (!cls) return NO;
    if (!SimpleClassNameVerdicts)
        SimpleClassNameVerdicts = [NSMutableDictionary dictionary];
    if (SimpleClassNameVerdicts.count > 512)
        [SimpleClassNameVerdicts removeAllObjects];
    NSValue *key = [NSValue valueWithNonretainedObject:(id)cls];
    NSMutableDictionary<NSString *, NSNumber *> *verdicts =
        SimpleClassNameVerdicts[key];
    NSNumber *hit = verdicts[needle];
    if (hit) return hit.boolValue;
    BOOL result = [NSStringFromClass(cls) containsString:needle];
    if (!verdicts) {
        verdicts = [NSMutableDictionary dictionary];
        SimpleClassNameVerdicts[key] = verdicts;
    }
    verdicts[needle] = @(result);
    return result;
}

static NSString *SimpleSupportDir(void) {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *base = NSSearchPathForDirectoriesInDomains(
            NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
        dir = [base stringByAppendingPathComponent:@"Simple"];
        // Perf: create once, not on every path lookup.
        [NSFileManager.defaultManager createDirectoryAtPath:dir
            withIntermediateDirectories:YES attributes:nil error:nil];
    });
    return dir;
}
static BOOL SimpleSafePathComponent(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    if ([name containsString:@"/"] || [name containsString:@"\\"]) return NO;
    if ([name rangeOfCharacterFromSet:
            [NSCharacterSet characterSetWithCharactersInString:@"\0"]].location != NSNotFound)
        return NO;
    return ![name isAbsolutePath];
}
static BOOL SimpleSafeRelativePath(NSString *relative) {
    if (![relative isKindOfClass:NSString.class] || !relative.length) return NO;
    if ([relative isAbsolutePath]) return NO;
    for (NSString *part in [relative componentsSeparatedByString:@"/"])
        if (!part.length || [part isEqualToString:@"."] ||
            [part isEqualToString:@".."]) return NO;
    return YES;
}
static NSString *SimpleValidatedChildPath(NSString *root, NSString *relative) {
    if (!root.length || !SimpleSafeRelativePath(relative)) return nil;
    NSString *stdRoot = root.stringByStandardizingPath;
    NSString *path = [[stdRoot stringByAppendingPathComponent:relative]
        stringByStandardizingPath];
    NSString *prefix = [stdRoot stringByAppendingString:@"/"];
    return [path hasPrefix:prefix] ? path : nil;
}
static NSUInteger SimpleGridOrderGeneration = 0;
static NSUInteger SimpleCustomGeneration = 0;
static NSUInteger SimpleCategoryGeneration = 0;
static NSUInteger SimpleModelGeneration = 0;
// Perf: config values read on hot paths are cached in
// memory; the only writers are in this file and update
// the cache (wallpaper dim / two-column scheme), and the
// app-group suite object is built once.
static NSInteger SimpleTwoColumnCached = -1;
static CGFloat SimpleWallpaperDimCached = -1;
static CGFloat SimpleWallpaperDim(void) {
    if (SimpleWallpaperDimCached < 0)
        SimpleWallpaperDimCached = [NSUserDefaults.standardUserDefaults
            doubleForKey:@"SimpleWallpaperDim"];
    return SimpleWallpaperDimCached;
}
static NSUserDefaults *SimpleSharedSuite(void) {
    static NSUserDefaults *suite;
    if (suite) return suite;
    Class shared = NSClassFromString(@"LCSharedUtils");
    NSString *groupID = (shared &&
        [shared respondsToSelector:@selector(appGroupID)])
        ? [shared performSelector:@selector(appGroupID)] : nil;
    if (groupID.length)
        suite = [[NSUserDefaults alloc] initWithSuiteName:groupID];
    return suite;
}
static NSString *SimpleSharedGroupID(void) {
    static NSString *groupID;
    if (groupID) return groupID;
    Class shared = NSClassFromString(@"LCSharedUtils");
    if (shared && [shared respondsToSelector:@selector(appGroupID)])
        groupID = [shared performSelector:@selector(appGroupID)];
    return groupID;
}
static void SimpleInvalidateModelCache(void);
static NSArray<NSString *> *SimpleFilteredGridOrderKeys(BOOL hidden);
@interface NSUserDefaults (SimpleHostState)
+ (bool)isLiveProcess;
+ (NSString *)lcGuestAppId;
+ (NSBundle *)lcMainBundle;
@end

static IMP SimpleOrigDeviceIdiom = NULL;
static IMP SimpleOrigTraitIdiom = NULL;
static IMP SimpleOrigHorizontalSizeClass = NULL;
static IMP SimpleOrigVerticalSizeClass = NULL;

static BOOL SimpleIsGuestNow(void) {
    // Perf: live-process identity is fixed for the process;
    // the trait getters below call this constantly.
    static NSInteger cached = -1;
    if (cached >= 0) return cached == 1;
    Class defaults = NSUserDefaults.class;
    BOOL guest = NO;
    if ([defaults respondsToSelector:@selector(isLiveProcess)] &&
        [defaults isLiveProcess]) guest = YES;
    else if ([defaults respondsToSelector:@selector(lcGuestAppId)] &&
        [defaults lcGuestAppId]) guest = YES;
    cached = guest ? 1 : 0;
    return guest;
}
static UIUserInterfaceIdiom SimpleDeviceIdiom(id self, SEL _cmd) {
    if (SimpleIsGuestNow())
        return ((UIUserInterfaceIdiom (*)(id, SEL))SimpleOrigDeviceIdiom)(self, _cmd);
    return UIUserInterfaceIdiomPad;
}
static UIUserInterfaceIdiom SimpleTraitIdiom(id self, SEL _cmd) {
    if (SimpleIsGuestNow())
        return ((UIUserInterfaceIdiom (*)(id, SEL))SimpleOrigTraitIdiom)(self, _cmd);
    return UIUserInterfaceIdiomPad;
}
static UIUserInterfaceSizeClass SimpleHorizontalSizeClass(id self, SEL _cmd) {
    if (SimpleIsGuestNow())
        return ((UIUserInterfaceSizeClass (*)(id, SEL))SimpleOrigHorizontalSizeClass)(self, _cmd);
    return UIUserInterfaceSizeClassRegular;
}
static UIUserInterfaceSizeClass SimpleVerticalSizeClass(id self, SEL _cmd) {
    if (SimpleIsGuestNow())
        return ((UIUserInterfaceSizeClass (*)(id, SEL))SimpleOrigVerticalSizeClass)(self, _cmd);
    return UIUserInterfaceSizeClassRegular;
}
static void SimpleInstallPadIdiom(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method device = class_getInstanceMethod(UIDevice.class, @selector(userInterfaceIdiom));
        if (device) SimpleOrigDeviceIdiom = method_setImplementation(device, (IMP)SimpleDeviceIdiom);
        Method traits = class_getInstanceMethod(UITraitCollection.class, @selector(userInterfaceIdiom));
        if (traits) SimpleOrigTraitIdiom = method_setImplementation(traits, (IMP)SimpleTraitIdiom);
        Method horiz = class_getInstanceMethod(UITraitCollection.class, @selector(horizontalSizeClass));
        if (horiz) SimpleOrigHorizontalSizeClass = method_setImplementation(horiz, (IMP)SimpleHorizontalSizeClass);
        Method vert = class_getInstanceMethod(UITraitCollection.class, @selector(verticalSizeClass));
        if (vert) SimpleOrigVerticalSizeClass = method_setImplementation(vert, (IMP)SimpleVerticalSizeClass);
    });
}

static Class SimpleAppListClass = Nil;
static __weak UIViewController *SimpleAppListVCRef = nil;
static BOOL SimpleIsAppListVC(id vc) {
    if (!vc) return NO;
    if (SimpleAppListClass)
        return [vc isKindOfClass:SimpleAppListClass];
    if (SimpleClassNameContains([vc class],
            @"LCAppListViewController")) {
        SimpleAppListClass = [vc class];
        return YES;
    }
    return NO;
}
static void SimpleMarkAppListNavItem(UINavigationItem *item) {
    if (item && !objc_getAssociatedObject(
            item, @selector(simpleAppListNavItem)))
        objc_setAssociatedObject(item, @selector(simpleAppListNavItem),
                                 @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL SimpleIsAppListNavItem(id item) {
    return item && objc_getAssociatedObject(
        item, @selector(simpleAppListNavItem)) != nil;
}
static void SimpleMarkAppListNavBar(UINavigationBar *bar) {
    if (bar && !objc_getAssociatedObject(
            bar, @selector(simpleAppListNavBar)))
        objc_setAssociatedObject(bar, @selector(simpleAppListNavBar),
                                 @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL SimpleIsAppListNavBar(UINavigationBar *bar) {
    if (!bar) return NO;
    if (objc_getAssociatedObject(bar, @selector(simpleAppListNavBar)))
        return YES;
    id delegate = bar.delegate;
    if ([delegate isKindOfClass:UINavigationController.class]) {
        UIViewController *root =
            ((UINavigationController *)delegate)
                .viewControllers.firstObject;
        if (SimpleIsAppListVC(root)) {
            SimpleMarkAppListNavBar(bar);
            return YES;
        }
    }
    return NO;
}
static IMP SimpleOrigNavItemGetter = NULL;
static IMP SimpleOrigVCSetTitle = NULL;
static IMP SimpleOrigItemSetTitle = NULL;
static IMP SimpleOrigSetSearchController = NULL;
static IMP SimpleOrigSetLargeTitleMode = NULL;
static IMP SimpleOrigSetSearchPlacement = NULL;
static IMP SimpleOrigSetHidesSearch = NULL;
static IMP SimpleOrigSetPrefersLargeTitles = NULL;
static id SimpleNavItemGetter(id self, SEL _cmd) {
    UINavigationItem *item =
        ((id (*)(id, SEL))SimpleOrigNavItemGetter)(self, _cmd);
    if (SimpleIsAppListVC(self)) {
        SimpleAppListVCRef = (UIViewController *)self;
        SimpleMarkAppListNavItem(item);
    }
    return item;
}
static void SimpleVCSetTitle(id self, SEL _cmd, NSString *title) {
    if (SimpleIsAppListVC(self)) {
        SimpleAppListVCRef = (UIViewController *)self;
        SimpleMarkAppListNavItem(
            ((UIViewController *)self).navigationItem);
        SimpleMarkAppListNavBar(
            ((UIViewController *)self)
                .navigationController.navigationBar);
        title = @"";
    }
    ((void (*)(id, SEL, NSString *))SimpleOrigVCSetTitle)(
        self, _cmd, title);
}
static void SimpleItemSetTitle(id self, SEL _cmd, NSString *title) {
    if (SimpleIsAppListNavItem(self)) title = @"";
    ((void (*)(id, SEL, NSString *))SimpleOrigItemSetTitle)(
        self, _cmd, title);
}
static void SimpleSetSearchController(id self, SEL _cmd,
                                      UISearchController *search) {
    if (search && SimpleIsAppListNavItem(self)) return;
    ((void (*)(id, SEL, UISearchController *))
        SimpleOrigSetSearchController)(self, _cmd, search);
}
static void SimpleSetLargeTitleMode(id self, SEL _cmd,
                                    NSInteger mode) {
    if (SimpleIsAppListNavItem(self))
        mode = UINavigationItemLargeTitleDisplayModeNever;
    ((void (*)(id, SEL, NSInteger))SimpleOrigSetLargeTitleMode)(
        self, _cmd, mode);
}
static void SimpleSetSearchPlacement(id self, SEL _cmd,
                                     NSInteger placement) {
    if (SimpleIsAppListNavItem(self)) return;
    ((void (*)(id, SEL, NSInteger))SimpleOrigSetSearchPlacement)(
        self, _cmd, placement);
}
static void SimpleSetHidesSearch(id self, SEL _cmd, BOOL hides) {
    if (SimpleIsAppListNavItem(self)) hides = NO;
    ((void (*)(id, SEL, BOOL))SimpleOrigSetHidesSearch)(
        self, _cmd, hides);
}
static void SimpleSetPrefersLargeTitles(id self, SEL _cmd,
                                        BOOL prefers) {
    if (SimpleIsAppListNavBar((UINavigationBar *)self))
        prefers = NO;
    ((void (*)(id, SEL, BOOL))SimpleOrigSetPrefersLargeTitles)(
        self, _cmd, prefers);
}
static void SimpleInstallSearchLargeTitleBlock(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!SimpleAppListClass)
            SimpleAppListClass =
                SimpleHostClass(@"LCAppListViewController");
        Method m;
        m = class_getInstanceMethod(UIViewController.class,
                                    @selector(navigationItem));
        if (m) SimpleOrigNavItemGetter =
            method_setImplementation(m, (IMP)SimpleNavItemGetter);
        m = class_getInstanceMethod(UIViewController.class,
                                    @selector(setTitle:));
        if (m) SimpleOrigVCSetTitle =
            method_setImplementation(m, (IMP)SimpleVCSetTitle);
        m = class_getInstanceMethod(UINavigationItem.class,
                                    @selector(setTitle:));
        if (m) SimpleOrigItemSetTitle =
            method_setImplementation(m, (IMP)SimpleItemSetTitle);
        m = class_getInstanceMethod(UINavigationItem.class,
                                    @selector(setSearchController:));
        if (m) SimpleOrigSetSearchController =
            method_setImplementation(
                m, (IMP)SimpleSetSearchController);
        m = class_getInstanceMethod(
            UINavigationItem.class,
            @selector(setLargeTitleDisplayMode:));
        if (m) SimpleOrigSetLargeTitleMode =
            method_setImplementation(
                m, (IMP)SimpleSetLargeTitleMode);
        m = class_getInstanceMethod(
            UINavigationItem.class,
            @selector(setPreferredSearchBarPlacement:));
        if (m) SimpleOrigSetSearchPlacement =
            method_setImplementation(
                m, (IMP)SimpleSetSearchPlacement);
        m = class_getInstanceMethod(
            UINavigationItem.class,
            @selector(setHidesSearchBarWhenScrolling:));
        if (m) SimpleOrigSetHidesSearch =
            method_setImplementation(m, (IMP)SimpleSetHidesSearch);
        m = class_getInstanceMethod(UINavigationBar.class,
                                    @selector(setPrefersLargeTitles:));
        if (m) SimpleOrigSetPrefersLargeTitles =
            method_setImplementation(
                m, (IMP)SimpleSetPrefersLargeTitles);
    });
}


@interface NSObject (SimpleHostSelectors)
+ (NSString *)selectedTab;
+ (NSString *)appGroupID;
- (void)unlockHiddenApps;
- (void)tripleTap;
@end

static UIBarButtonItem *SimplePrivacyItem = nil;
static BOOL SimplePrivacyOpened = NO;
static BOOL SimplePrivacyPendingOpen = NO;
// Batch505 (user: 先验证再出已隐藏): the host never
// re-locks in a session (isHiddenAppUnlocked only goes
// false->true), so once a real hidden cell has been seen
// the shield opens directly with no new authentication.
static BOOL SimpleHostUnlockedKnown = NO;
static NSTimeInterval SimplePrivacyPendingSince = 0;
static BOOL SimpleUnlockFired = NO;
static NSString *SimpleAppHeaderCountText = nil;
// Batch496 (user: 上面固定组背景自适应/上面自适应,下面
// 自适应): wallpaper luminance is sampled in two bands --
// the fixed header's band at the top and the card area
// below -- so header text follows the background behind
// it, not the whole-image average the cards use.
static BOOL SimpleWallpaperTopDark = NO;
static BOOL SimpleWallpaperBelowDark = NO;
static BOOL SimpleWallpaperBandsValid = NO;
// Batch506 (user: 为什么下面字体颜色会变): batch505's
// per-row bands made each below card flip black/white as
// it scrolled over the fixed wallpaper. Deleted whole:
// exactly two bands -- fixed header (top) and everything
// below it (below) -- so below text is one colour and
// never changes while scrolling.
static BOOL SimpleScrolledToHidden = NO;
static CGRect SimpleLastNavRect = {{0,0},{0,0}};
static __weak UITabBar *SimpleCachedTabBar = nil;
static CAGradientLayer *SimpleTopFadeMask = nil;
static __weak UICollectionView *SimpleFadeGrid = nil;
static CGRect SimpleFadeNavRect = {{0,0},{0,0}};
static CADisplayLink *SimpleFadeLink = nil;
static BOOL SimpleFadeActive = NO;
static __weak UICollectionView *SimpleFadeObservedGrid = nil;
static CGPoint SimpleFadeLastOffset = {0, 0};
static BOOL SimpleFadeHasLastOffset = NO;
static id SimpleFadeObserver = nil;
// Frame-rate policy: animation links adapt to the screen
// (60Hz device runs 60, 120Hz device runs up to 120 --
// never a hard-coded 120, never throttled below the
// display). The guest-cover link is polling, not
// animation, and is capped separately at 15Hz.
static void SimpleConfigureAnimationLink(CADisplayLink *link) {
    if (!link) return;
    if ([link respondsToSelector:
            @selector(setPreferredFrameRateRange:)]) {
        float screenMax = (float)UIScreen.mainScreen
            .maximumFramesPerSecond;
        if (screenMax < 30) screenMax = 60;
        float maxRate = MIN(MAX(screenMax, 60.0f), 120.0f);
        link.preferredFrameRateRange =
            CAFrameRateRangeMake(MIN(60.0f, maxRate),
                                 maxRate, maxRate);
    }
}
static void SimpleConfigurePollingLink(CADisplayLink *link) {
    if (!link) return;
    if ([link respondsToSelector:
            @selector(setPreferredFrameRateRange:)])
        link.preferredFrameRateRange =
            CAFrameRateRangeMake(10, 15, 15);
}
// Batch478 (428 base, flash only): guest-cover tracking so
// the fixed header returns the frame the guest leaves, and
// each guest is pinned to the system appearance before its
// first frame (the apps page puts the wallpaper style on
// the whole window; a guest inheriting it showed a black
// title bar over a light app, flipping white a tick later).
static BOOL SimpleGuestCoverKnown = NO;
static BOOL SimpleForceNextFullPass = NO;
// Batch481 (user: 返回系统黑屏,再进宿主黑屏): set on
// foreground return so one full pass runs even while a
// guest still covers the host.
static BOOL SimpleForegroundRestore = NO;
// Batch527 (user: 定位这个闪/改): WillEnterForeground
// and DidBecomeActive both fired appDidBecomeActive:,
// so one return ran the forced full pass twice plus
// two 0.35s repeats -- up to 4 full passes inside the
// expansion animation. Handle each activation once;
// appWillResignActive re-arms it.
static BOOL SimpleForegroundHandled = NO;
static __weak UIViewController *SimpleCoverGuest = nil;
static CADisplayLink *SimpleCoverLink = nil;
static UIView *SimpleFixedHeaderView = nil;
static UIView *SimpleAppDividerView = nil;
static void SimplePositionFixedHeader(UICollectionView *grid,
                                      BOOL visible);
static void SimpleStopFadeObservation(void) {
    if (SimpleFadeObservedGrid && SimpleFadeObserver) {
        @try {
            [SimpleFadeObservedGrid removeObserver:SimpleFadeObserver
                forKeyPath:@"contentOffset"];
        } @catch (NSException *e) {}
    }
    SimpleFadeObservedGrid = nil;
    SimpleFadeHasLastOffset = NO;
}
static void SimpleClearTopFade(void) {
    SimpleFadeActive = NO;
    SimpleFadeLink.paused = YES;
    SimpleStopFadeObservation();
    SimpleFixedHeaderView.hidden = YES;
    SimpleAppDividerView.hidden = YES;
}
static void SimpleCollectViews(UIView *view, NSMutableArray<UIView *> *out) {
    if (!view) return;
    // Perf: iterative DFS, no per-node recursion frames.
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count) {
        UIView *next = stack.lastObject;
        [stack removeLastObject];
        [out addObject:next];
        NSArray<UIView *> *subs = next.subviews;
        for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--)
            [stack addObject:subs[i]];
    }
}
// Perf: chrome searches (tab bar / right button / nav
// zone / other-tab bars) never match inside scroll views
// or cells -- those candidates are rejected by the
// ancestry checks anyway -- so prune those subtrees
// instead of collecting the whole window tree.
static void SimpleCollectChromeViews(UIView *root,
                                     NSMutableArray<UIView *> *out) {
    if (!root) return;
    NSMutableArray<UIView *> *stack =
        [NSMutableArray arrayWithObject:root];
    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        [out addObject:view];
        if ([view isKindOfClass:UIScrollView.class] ||
            [view isKindOfClass:UICollectionViewCell.class] ||
            [view isKindOfClass:UITableViewCell.class])
            continue;
        NSArray<UIView *> *subs = view.subviews;
        for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--)
            [stack addObject:subs[i]];
    }
}
static UIWindow *SimpleKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.isKeyWindow) return window;
    }
    return UIApplication.sharedApplication.windows.firstObject;
}
static UITabBar *SimpleFindTabBar(UIWindow *window) {
    if (!window) return nil;
    // Perf: the tab bar never lives inside a scroll view
    // or a cell; prune those subtrees instead of walking
    // the whole window (grid cells included) every pass.
    UITabBar *best = nil;
    NSMutableArray<UIView *> *stack =
        [NSMutableArray arrayWithObject:window];
    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if ([view isKindOfClass:UITabBar.class]) {
            if (!view.hidden && view.alpha >= 0.1 && view.window &&
                !CGRectIsEmpty(view.frame) &&
                (!best || view.frame.size.width > best.frame.size.width))
                best = (UITabBar *)view;
            continue;
        }
        if ([view isKindOfClass:UIScrollView.class] ||
            [view isKindOfClass:UICollectionViewCell.class] ||
            [view isKindOfClass:UITableViewCell.class])
            continue;
        NSArray<UIView *> *subs = view.subviews;
        for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--)
            [stack addObject:subs[i]];
    }
    return best;
}
static CGRect SimpleNavVisualRect(UITabBar *tabBar) {
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(tabBar, all);
    CGRect controls = CGRectNull;
    NSMutableArray<NSNumber *> *centers = [NSMutableArray array];
    NSMutableArray<NSNumber *> *heights = [NSMutableArray array];
    for (UIView *view in all) {
        if (view == tabBar || ![view isKindOfClass:UIControl.class] ||
            view.hidden || view.alpha < 0.1 || CGRectIsEmpty(view.bounds)) continue;
        CGRect frame = [view convertRect:view.bounds toView:tabBar.window];
        if (CGRectIsEmpty(frame) || frame.size.height < 20 || frame.size.height > 80) continue;
        controls = CGRectIsNull(controls) ? frame : CGRectUnion(controls, frame);
        [centers addObject:@(CGRectGetMidY(frame))];
        [heights addObject:@(frame.size.height)];
    }
    if (!CGRectIsNull(controls) && controls.size.width >= 80) {
        CGRect best = CGRectNull;
        for (UIView *view in all) {
            if (view == tabBar || [view isKindOfClass:UIControl.class] ||
                [view isKindOfClass:UILabel.class] || [view isKindOfClass:UIImageView.class] ||
                view.hidden || view.alpha < 0.1 || CGRectIsEmpty(view.bounds)) continue;
            CGRect frame = [view convertRect:view.bounds toView:tabBar.window];
            if (frame.size.width < controls.size.width * 0.8 ||
                frame.size.width > controls.size.width + 90 ||
                frame.size.height < 34 || frame.size.height > 72) continue;
            if (fabs(CGRectGetMidX(frame) - CGRectGetMidX(controls)) > 60) continue;
            if (CGRectIsNull(best) ||
                fabs(frame.size.width - (controls.size.width + 28)) <
                fabs(best.size.width - (controls.size.width + 28)))
                best = frame;
        }
        if (!CGRectIsNull(best)) return best;
        [centers sortUsingSelector:@selector(compare:)];
        [heights sortUsingSelector:@selector(compare:)];
        CGFloat midY = centers[centers.count / 2].doubleValue;
        CGFloat medH = heights[heights.count / 2].doubleValue;
        CGFloat pillH = MIN(MAX(medH, 40), 52);
        CGFloat top = (medH > pillH + 4) ? CGRectGetMinY(controls)
                                          : midY - pillH / 2;
        return CGRectMake(CGRectGetMinX(controls) - 14, top,
                          controls.size.width + 28, pillH);
    }
    return [tabBar convertRect:tabBar.bounds toView:tabBar.window];
}
static BOOL SimpleInScrollView(UIView *view) {
    for (UIView *v = view.superview; v; v = v.superview)
        if ([v isKindOfClass:UIScrollView.class]) return YES;
    return NO;
}
// Batch481: host chrome restyling must never reach into a
// guest window (its title-bar close x was repainted
// wallpaper-white). Guest views carry the guest class
// names in their ancestry.
static BOOL SimpleIsGuestClass(Class cls);
static BOOL SimpleInGuestView(UIView *view) {
    for (UIView *v = view; v; v = v.superview)
        if (SimpleIsGuestClass(v.class))
            return YES;
    return NO;
}
static CGRect SimpleRightButtonRect(NSArray<UIView *> *all, UIWindow *window,
                                    CGRect navRect, UITabBar *tabBar) {
    CGRect best = CGRectNull;
    for (UIView *view in all) {
        if ([view isKindOfClass:UILabel.class] || [view isKindOfClass:UIImageView.class] ||
            view.hidden || view.alpha < 0.1 || CGRectIsEmpty(view.bounds)) continue;
        // Perf: geometry rejects almost everything; the
        // ancestry walks run only for surviving candidates.
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (frame.size.width < 38 || frame.size.width > 72 ||
            frame.size.height < 38 || frame.size.height > 72) continue;
        if (fabs(frame.size.width - frame.size.height) > 6) continue;
        if (CGRectGetMinX(frame) < CGRectGetMaxX(navRect) - 4) continue;
        if (fabs(CGRectGetMidY(frame) - CGRectGetMidY(navRect)) > 30) continue;
        if (tabBar && [view isDescendantOfView:tabBar]) continue;
        if (SimpleInScrollView(view)) continue;
        if (SimpleInGuestView(view)) continue; // Batch481
        if (CGRectIsNull(best) || frame.size.height > best.size.height + 1) best = frame;
    }
    return best;
}
static UIColor *SimpleTopNavPrimary(UIUserInterfaceStyle style) {
    return style == UIUserInterfaceStyleDark ? UIColor.whiteColor
         : style == UIUserInterfaceStyleLight ? UIColor.blackColor
                                               : UIColor.labelColor;
}
static NSString *SimpleSelectedTab(void) {
    static Class helper;
    static BOOL helperReady = NO;
    if (!helperReady) {
        helper = NSClassFromString(@"LCUITweakHelper");
        helperReady = helper &&
            [helper respondsToSelector:@selector(selectedTab)];
        if (!helperReady) helper = Nil;
    }
    return helper ? [helper selectedTab] : nil;
}
static void SimpleRemoveNavViews(void) {
    SimpleClearTopFade();
}
static UIViewController *SimpleFindAppListVC(UIViewController *vc) {
    if (!vc) return nil;
    // Perf: the known app-list VC is reused when it still
    // sits under the queried root (parent/presenting chain).
    UIViewController *known = SimpleAppListVCRef;
    if (known) {
        for (UIViewController *walk = known; walk;
             walk = walk.parentViewController ?:
                    walk.presentingViewController) {
            if (walk == vc) return known;
            if (!walk.parentViewController &&
                !walk.presentingViewController) break;
        }
    }
    if (SimpleClassNameContains(vc.class,
            @"LCAppListViewController")) {
        SimpleAppListVCRef = vc;
        return vc;
    }
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *found = SimpleFindAppListVC(child);
        if (found) return found;
    }
    return SimpleFindAppListVC(vc.presentedViewController);
}
static __weak UIWindow *SimpleHostWindowCached = nil;
static UIWindow *SimpleHostWindow(void) {
    // Perf: host window identity is stable; validate the
    // cached window is still in a connected scene instead
    // of searching every window's VC tree per call.
    UIWindow *cached = SimpleHostWindowCached;
    if (cached && cached.rootViewController) {
        for (UIScene *scene in
                UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            if ([((UIWindowScene *)scene).windows
                    containsObject:cached])
                return cached;
        }
        SimpleHostWindowCached = nil;
    }
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.rootViewController) continue;
            if (!SimpleFindAppListVC(window.rootViewController)) continue;
            if (window.isKeyWindow) {
                SimpleHostWindowCached = window;
                return window;
            }
            if (!fallback) fallback = window;
        }
    }
    SimpleHostWindowCached = fallback;
    return fallback;
}
static BOOL SimpleViewChainVisible(UIView *view, UIWindow *window) {
    if (!view || view.window != window) return NO;
    for (UIView *v = view; v && v != window; v = v.superview) {
        if (v.hidden || v.alpha < 0.05) return NO;
    }
    CGRect frame = [view convertRect:view.bounds toView:window];
    return CGRectIntersectsRect(frame, window.bounds) &&
           frame.size.width > 80 && frame.size.height > 80;
}
static BOOL SimpleCoveredByPresented(UIWindow *window, UIViewController *appList) {
    UIViewController *vc = window.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
        if ([vc isKindOfClass:UISearchController.class]) continue;
        if (vc == appList) return NO;
        if (SimpleFindAppListVC(vc) == appList) return NO;
        if (vc.view.window == window && !vc.view.hidden && vc.view.alpha > 0.05)
            return YES;
    }
    return NO;
}
static BOOL SimpleOnAppRootPage(UIWindow *window) {
    if (!window || SimpleIsGuestNow()) return NO;
    NSString *selected = SimpleSelectedTab();
    if (selected.length && ![selected isEqualToString:@"apps"]) return NO;
    UIViewController *appList = SimpleFindAppListVC(window.rootViewController);
    if (!appList) return NO;
    UINavigationController *nav = appList.navigationController;
    if (nav && nav.topViewController != appList) return NO;
    if (appList.presentedViewController &&
        ![appList.presentedViewController isKindOfClass:UISearchController.class])
        return NO;
    if (SimpleCoveredByPresented(window, appList)) return NO;
    if (!SimpleViewChainVisible(appList.view, window)) return NO;
    return YES;
}
static BOOL SimpleIsGuestClass(Class cls) {
    return SimpleClassNameContains(cls, @"AppScene") ||
           SimpleClassNameContains(cls, @"GuestApp") ||
           SimpleClassNameContains(cls, @"DecoratedApp");
}
static void SimpleCollectVCs(UIViewController *vc, NSMutableArray<UIViewController *> *out) {
    if (!vc) return;
    // Perf: set-backed dedupe instead of O(N^2) contains.
    NSMutableSet<UIViewController *> *seen =
        [NSMutableSet setWithArray:out];
    NSMutableArray<UIViewController *> *stack =
        [NSMutableArray arrayWithObject:vc];
    while (stack.count) {
        UIViewController *next = stack.lastObject;
        [stack removeLastObject];
        if (!next || [seen containsObject:next]) continue;
        [seen addObject:next];
        [out addObject:next];
        for (UIViewController *child in next.childViewControllers)
            [stack addObject:child];
        if (next.presentedViewController)
            [stack addObject:next.presentedViewController];
    }
}
// Perf: the tracked cover guest answers "guest visible"
// in O(chain) instead of collecting every VC/view and
// matching class names; full scan only when it is gone
// (another guest may still cover).
static BOOL SimpleCoverGuestVisible(UIWindow *window,
                                    CGFloat fraction) {
    UIViewController *guest = SimpleCoverGuest;
    if (!guest || !guest.isViewLoaded) return NO;
    UIWindow *guestWindow = guest.view.window;
    if (!guestWindow || (window && guestWindow != window))
        return NO;
    if (!SimpleViewChainVisible(guest.view, guestWindow))
        return NO;
    CGRect frame = [guest.view convertRect:guest.view.bounds
        toView:guestWindow];
    return frame.size.width >
               guestWindow.bounds.size.width * fraction &&
           frame.size.height >
               guestWindow.bounds.size.height * fraction;
}
static BOOL SimpleGuestSceneVisible(UIWindow *window) {
    if (!window) return NO;
    if (SimpleCoverGuestVisible(window, 0.5)) return YES;
    // Perf: a negative answer is reused briefly within a
    // pass (tick asks several times); a covering guest is
    // still caught above the moment it is tracked.
    static __weak UIWindow *negWindow = nil;
    static NSTimeInterval negAt = 0;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (negWindow == window && now - negAt < 0.1) return NO;
    CGFloat minW = window.bounds.size.width * 0.5;
    CGFloat minH = window.bounds.size.height * 0.5;
    NSMutableArray<UIViewController *> *vcs = [NSMutableArray array];
    SimpleCollectVCs(window.rootViewController, vcs);
    for (UIViewController *vc in vcs) {
        if (!SimpleIsGuestClass(vc.class)) continue;
        if (!vc.isViewLoaded) continue;
        UIView *view = vc.view;
        if (!SimpleViewChainVisible(view, window)) continue;
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (frame.size.width > minW && frame.size.height > minH) return YES;
    }
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(window, all);
    for (UIView *view in all) {
        if (!SimpleIsGuestClass(view.class)) continue;
        if (!SimpleViewChainVisible(view, window)) continue;
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (frame.size.width > minW && frame.size.height > minH) return YES;
    }
    negWindow = window;
    negAt = now;
    return NO;
}
// Batch525 (user: dock后台有任务又在其他页面生效/闪修):
// batch514 made the dock fully host-owned, so with a
// background task it floats over the source/module/
// settings pages again. Restore only the batch496
// surface suppression: hidden + non-interactive off the
// apps page, restored on the apps page and while a
// guest truly covers the host (dock is the way back).
// No default collapse, no colour/layer/contents/tint
// changes; manager show/hide state untouched, so a dock
// the host hid stays hidden when suppression lifts.
static __weak UIView *SimpleDockView = nil;
static BOOL SimpleDockSuppressed = NO;
// Batch527 (user: 定位这个闪/改): during the return-to-
// host expansion the guest is under the 0.9 covering
// threshold for a few frames, so the batch525 check
// flipped the dock hidden->shown mid-animation (video:
// dock gone 2-4 frames). Hold the previous dock state
// until the animation settles; appDidBecomeActive sets
// the deadline and re-applies once after it.
static CFAbsoluteTime SimpleDockHoldUntil = 0;
static UIView *SimpleFindDockView(UIWindow *window) {
    if (SimpleDockView && SimpleDockView.window == window)
        return SimpleDockView;
    for (UIView *sub in window.subviews) {
        if (!SimpleClassNameContains(sub.class, @"Hosting"))
            continue;
        CGRect frame = sub.frame;
        if (frame.size.width < 40 || frame.size.width > 130 ||
            frame.size.height < 56 ||
            frame.size.height > window.bounds.size.height * 0.95)
            continue;
        BOOL atEdge = CGRectGetMinX(frame) < 2 ||
            CGRectGetMaxX(frame) > window.bounds.size.width - 2;
        if (!atEdge) continue;
        SimpleDockView = sub;
        return sub;
    }
    return nil;
}
// Batch542 (user: 外移50%,出一半留一半/改): the host
// hide-to-side offset is dockWidth*2/3 (50pt when unset),
// leaving only ~1/3 of the dock on screen. That offset
// lives in Swift-private frame math (isDockHidden is not
// @objc), so correct at the surface: a dock frame pushed
// partly off either edge is the hidden target, and its x
// is clamped to half the dock width out before the frame
// is applied, so the host's own 0.3s spring animates
// straight to half-out. On-screen frames (shown, drag
// snap-back, position change) pass through untouched;
// drag itself is a SwiftUI offset, never a frame write.
static IMP SimpleOrigDockSetFrame = NULL;
static void SimpleDockSetFrame(id self, SEL _cmd, CGRect frame) {
    UIView *dock = (UIView *)self;
    BOOL isDock = dock == SimpleDockView;
    if (!isDock && !SimpleDockView &&
        [dock.superview isKindOfClass:UIWindow.class] &&
        SimpleClassNameContains(dock.class, @"Hosting") &&
        frame.size.width >= 40 && frame.size.width <= 130 &&
        frame.size.height >= 56 &&
        (frame.origin.x < 0 ||
         CGRectGetMaxX(frame) >
             dock.superview.bounds.size.width))
        isDock = YES; // dock view recreated; re-adopt
    if (isDock) {
        SimpleDockView = dock;
        UIWindow *window = dock.window ?:
            (UIWindow *)dock.superview;
        CGFloat screenWidth = window.bounds.size.width;
        CGFloat width = frame.size.width;
        if (screenWidth > 0 && width >= 40 && width <= 130) {
            if (frame.origin.x < 0)
                frame.origin.x = -width / 2;
            else if (CGRectGetMaxX(frame) > screenWidth)
                frame.origin.x = screenWidth - width / 2;
        }
    }
    ((void (*)(id, SEL, CGRect))SimpleOrigDockSetFrame)(
        self, _cmd, frame);
}
static void SimpleInstallDockFrameHook(UIView *dock) {
    static BOOL done = NO;
    if (done || !dock) return;
    Class dockClass = dock.class;
    Method superMethod = class_getInstanceMethod(
        UIView.class, @selector(setFrame:));
    if (!superMethod) return;
    unsigned count = 0;
    Method *methods = class_copyMethodList(dockClass, &count);
    Method own = NULL;
    for (unsigned i = 0; i < count; i++)
        if (method_getName(methods[i]) == @selector(setFrame:)) {
            own = methods[i]; break;
        }
    free(methods);
    if (own) {
        SimpleOrigDockSetFrame = method_setImplementation(
            own, (IMP)SimpleDockSetFrame);
    } else if (class_addMethod(dockClass, @selector(setFrame:),
            (IMP)SimpleDockSetFrame,
            method_getTypeEncoding(superMethod))) {
        // Override on the dock hosting class only; UIView's
        // own setFrame: is never replaced. Other instances
        // of the class fail the identity check above.
        SimpleOrigDockSetFrame =
            method_getImplementation(superMethod);
    }
    done = SimpleOrigDockSetFrame != NULL;
    // Already hidden when the hook lands (plugin reload):
    // re-apply the frame so it clamps to half-out now.
    if (done && dock.window &&
        (dock.frame.origin.x < 0 ||
         CGRectGetMaxX(dock.frame) >
             dock.window.bounds.size.width))
        dock.frame = dock.frame;
}
static BOOL SimpleDockGuestCovering(UIWindow *window) {
    if (SimpleCoverGuestVisible(window, 0.9)) return YES;
    // A background/minimized guest leaves a strip visible
    // (batch525 screenshot) and must not keep the dock up
    // on other pages; only a near-fullscreen guest counts.
    NSMutableArray<UIViewController *> *vcs =
        [NSMutableArray array];
    SimpleCollectVCs(window.rootViewController, vcs);
    for (UIViewController *vc in vcs) {
        if (!SimpleIsGuestClass(vc.class) ||
            !vc.isViewLoaded ||
            !SimpleViewChainVisible(vc.view, window))
            continue;
        CGRect frame = [vc.view convertRect:vc.view.bounds
            toView:window];
        if (frame.size.width > window.bounds.size.width * 0.9 &&
            frame.size.height > window.bounds.size.height * 0.9)
            return YES;
    }
    return NO;
}
static void SimpleApplyDockVisibility(UIWindow *window) {
    if (!window) return;
    if (CFAbsoluteTimeGetCurrent() < SimpleDockHoldUntil)
        return; // batch527: keep prior state mid-animation
    NSString *tab = SimpleSelectedTab();
    // Perf: on the apps page the dock shows regardless;
    // only other pages need the covering-guest scan.
    BOOL show = !tab.length || [tab isEqualToString:@"apps"] ||
        SimpleDockGuestCovering(window);
    UIView *dock = SimpleFindDockView(window);
    if (!dock) return;
    SimpleInstallDockFrameHook(dock); // batch542
    if (!show) {
        if (!dock.hidden) dock.hidden = YES;
        if (dock.userInteractionEnabled)
            dock.userInteractionEnabled = NO;
        SimpleDockSuppressed = YES;
    } else if (SimpleDockSuppressed) {
        dock.hidden = NO;
        dock.userInteractionEnabled = YES;
        SimpleDockSuppressed = NO;
    }
}
// Batch498 (user: 位置还是没有在正中间/前面应用标签我都
// 改了,怎么这里还是原来的标签): two fixes.
// 1. Centre: batch497's spacer was a fixed-space bar item
//    in its own centre group; measured on device the pill
//    did not move at all (green button centre 209pt in
//    both 495 and 497 screenshots, bar centre 195pt), so
//    the system collapses a fixed-space item inside a
//    centre group to zero width. The spacer is now a real
//    custom-view item with an explicit width the layout
//    must honour, initialised to twice the measured 14pt
//    offset and feedback-trimmed against the realised
//    middle-button position (below).
// 2. Label: the host titles the guest window with the
//    app's original display name at creation and never
//    revisits it, so a renamed app (改标签) still showed
//    the old name in the window bar. The guest's identity
//    (original name + relative bundle path, which is what
//    the host passes as bundleId) is recorded at init and
//    the custom label is re-applied on every pin, so
//    renames and restores sync to the bar; no custom label
//    restores the original name.
static NSMutableDictionary *SimpleCustomLoad(void);
@interface SimpleGuestSpacerView : UIView
@property (nonatomic) CGFloat spacerWidth;
@end
@implementation SimpleGuestSpacerView
- (CGSize)intrinsicContentSize {
    // Batch523 (user: 整组加高): height 1, never 44.
    // A 44pt-tall trailing item forced the Editor bar's
    // content height up and the whole strip grew; the
    // spacer only balances width for centring.
    return CGSizeMake(self.spacerWidth, 1);
}
@end
static NSString *SimpleGuestCustomLabel(NSString *bundleKey) {
    if (!bundleKey.length) return nil;
    // Perf: pin/title paths ask per event; cache the
    // suffix/prefix scan per custom-data generation.
    static NSMutableDictionary<NSString *, id> *cache;
    static NSUInteger cacheGeneration = NSUIntegerMax;
    if (cacheGeneration != SimpleCustomGeneration) {
        cacheGeneration = SimpleCustomGeneration;
        cache = [NSMutableDictionary dictionary];
    }
    id hit = cache[bundleKey];
    if (hit) return hit == NSNull.null ? nil : hit;
    NSDictionary *custom = SimpleCustomLoad();
    NSString *suffix = [@"|" stringByAppendingString:bundleKey];
    NSString *prefix = [bundleKey stringByAppendingString:@"|"];
    NSString *byPrefix = nil;
    for (NSString *key in custom) {
        id label = custom[key][@"label"];
        if (![label isKindOfClass:NSString.class] ||
            ![label length])
            continue;
        if ([key hasSuffix:suffix]) {
            cache[bundleKey] = label;
            return label;
        }
        if (!byPrefix && [key hasPrefix:prefix])
            byPrefix = label;
    }
    cache[bundleKey] = byPrefix ?: NSNull.null;
    return byPrefix;
}
static void SimpleApplyGuestLabel(UIViewController *guest) {
    NSString *original = objc_getAssociatedObject(
        guest, @selector(simpleGuestOriginalName));
    if (!original.length) return;
    NSString *bundleKey = objc_getAssociatedObject(
        guest, @selector(simpleGuestBundleKey));
    NSString *want = SimpleGuestCustomLabel(bundleKey)
        ?: original;
    if (![guest.title isEqualToString:want])
        guest.title = want;
    UINavigationItem *item = nil;
    if ([guest respondsToSelector:@selector(navigationBar)]) {
        UIView *bar = ((id (*)(id, SEL))objc_msgSend)(guest,
            @selector(navigationBar));
        if ([bar isKindOfClass:UINavigationBar.class])
            item = ((UINavigationBar *)bar).topItem;
    }
    if (!item) item = guest.navigationItem;
    if (item && ![item.title isEqualToString:want])
        item.title = want;
}
// Batch495 (user: 三钮组还是没有移到中间): every attempt
// to move the host pill inside its own layout failed on
// device -- transforms moved the hit area without the
// visual (488/489), a leading fixed-space item was cropped
// by the iOS 26 grouped glass bar (490-493), and swapping
// the private button stack's constraints for a centreX
// constraint never took effect (494). All of that is
// deleted. The native arrangement for "title leading,
// items centred" is UINavigationItemStyleEditor with the
// items in centerItemGroups (UINavigationItem.h: "Title is
// leading aligned, center items are displayed"): the host's
// own three buttons, unmodified, in one centre group; the
// host title + titleMenuProvider stay as the host set them
// and system layout puts the name at the far left. Top bar
// restores Navigator style with the buttons back on the
// right, exactly as the host lays it out. Writes happen
// only on a real change, so the bar's layout pass
// converges; nothing here forces layout (493 freeze).
static NSArray<UIBarButtonItem *> *SimpleGuestWindowButtons(
        UINavigationItem *item) {
    NSMutableArray<UIBarButtonItem *> *all = [NSMutableArray array];
    [all addObjectsFromArray:item.leftBarButtonItems ?: @[]];
    [all addObjectsFromArray:item.rightBarButtonItems ?: @[]];
    for (UIBarButtonItemGroup *group in item.leadingItemGroups ?: @[])
        [all addObjectsFromArray:group.barButtonItems ?: @[]];
    for (UIBarButtonItemGroup *group in item.centerItemGroups ?: @[])
        [all addObjectsFromArray:group.barButtonItems ?: @[]];
    for (UIBarButtonItemGroup *group in item.trailingItemGroups ?: @[])
        [all addObjectsFromArray:group.barButtonItems ?: @[]];
    NSMutableArray<UIBarButtonItem *> *ordered =
        [NSMutableArray array];
    for (NSString *name in @[@"closeWindow", @"maximizeWindow",
                             @"minimizeWindow"]) {
        SEL action = NSSelectorFromString(name);
        for (UIBarButtonItem *button in all)
            if (button.action == action &&
                ![ordered containsObject:button]) {
                [ordered addObject:button];
                break;
            }
    }
    return ordered.count == 3 ? ordered : @[];
}
static BOOL SimpleGuestBottomWindowBar(
        UINavigationItem *item,
        NSArray<UIBarButtonItem *> *buttons) {
    // The host reads this key from the app-group defaults
    // (lcSharedDefaults) and KVO-moves left<->right on a
    // toggle; read the same key so a toggle is followed
    // even after the buttons left the sides for the centre.
    NSUserDefaults *suite = SimpleSharedSuite();
    if ([suite objectForKey:@"LCMultitaskBottomWindowBar"])
        return [suite boolForKey:@"LCMultitaskBottomWindowBar"];
    NSUserDefaults *standard = NSUserDefaults.standardUserDefaults;
    if ([standard objectForKey:@"LCMultitaskBottomWindowBar"])
        return [standard boolForKey:@"LCMultitaskBottomWindowBar"];
    for (UIBarButtonItem *button in buttons) {
        if ([item.leftBarButtonItems containsObject:button])
            return YES;
        if ([item.rightBarButtonItems containsObject:button])
            return NO;
    }
    return item.style == UINavigationItemStyleEditor;
}

// Bottom bar, host original except two changes: the
// three-button pill centred (below) and the strip's
// 32pt upward corners (SimpleApplyGuestStripCorner;
// batch537 user picked 32 from 26-35 compare).
// Scene bottom stays host -44 (strip low, 44); only
// the bar height lifts +14 so the pill protrudes
// (batch524, in SimpleArrangeGuestWindowBar).
// Centring: pill alone in centreItemGroups; a 28pt
// invisible spacer in trailingItemGroups makes the
// centre region symmetric (measured: pill 117-273,
// green 195, margins 117/117 on a 390pt bar). A
// settled check 0.4s after layout trims the spacer
// width for other titles/widths. No transform, no
// per-button offset, buttons/title untouched.
static void SimpleArrangeGuestWindowBar(UINavigationBar *bar,
                                        BOOL fromLayout);
static UIBarButtonItem *SimpleGuestTrailingSpacerItem(
        CGFloat width) {
    SimpleGuestSpacerView *view = [[SimpleGuestSpacerView alloc]
        initWithFrame:CGRectMake(0, 0, width, 1)];
    view.spacerWidth = width;
    view.backgroundColor = UIColor.clearColor;
    view.userInteractionEnabled = NO;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [view.widthAnchor constraintEqualToConstant:width].active = YES;
    [view.heightAnchor constraintEqualToConstant:1].active = YES;
    UIBarButtonItem *item = [[UIBarButtonItem alloc]
        initWithCustomView:view];
    item.enabled = NO;
    if ([item respondsToSelector:
            @selector(setHidesSharedBackground:)])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(item,
            @selector(setHidesSharedBackground:), YES);
    return item;
}
static BOOL SimpleGuestMiddleCentre(UINavigationBar *bar,
        NSArray<UIBarButtonItem *> *buttons, CGFloat *outX) {
    UIView *midView = nil;
    @try {
        midView = [buttons[1] valueForKey:@"view"];
    } @catch (__unused NSException *exception) {
    }
    if ([midView isKindOfClass:UIView.class] &&
        midView.superview &&
        [midView isDescendantOfView:bar] &&
        !CGRectIsEmpty(midView.bounds)) {
        CGRect frame = [midView convertRect:midView.bounds
            toView:bar];
        CGFloat midX = CGRectGetMidX(frame);
        if (frame.size.width >= 18 && frame.size.width <= 200 &&
            frame.size.height >= 18 && frame.size.height <= 80 &&
            midX > 0 && midX < bar.bounds.size.width &&
            CGRectGetMidY(frame) > 0 &&
            CGRectGetMidY(frame) < bar.bounds.size.height) {
            *outX = midX;
            return YES;
        }
    }
    // Fallback only when exactly the three window
    // buttons are controls in the bar (title dropdown
    // excluded by its label): the middle one is green.
    // Any other count is ambiguous (501 read the yellow
    // button as the middle) and measures nothing.
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(bar, all);
    NSMutableArray<UIView *> *controls = [NSMutableArray array];
    NSString *title = bar.topItem.title ?: @"";
    for (UIView *view in all) {
        if (![view isKindOfClass:UIControl.class] ||
            view.hidden || view.alpha < 0.05 ||
            CGRectIsEmpty(view.bounds))
            continue;
        BOOL isTitle = NO;
        for (UIView *sub in view.subviews)
            if ([sub isKindOfClass:UILabel.class] &&
                [((UILabel *)sub).text isEqualToString:title])
                isTitle = YES;
        if (isTitle) continue;
        CGRect frame = [view convertRect:view.bounds toView:bar];
        if (frame.size.width < 18 || frame.size.width > 84 ||
            frame.size.height < 18 || frame.size.height > 56)
            continue;
        [controls addObject:view];
    }
    if (controls.count != 3) return NO;
    [controls sortUsingComparator:
        ^NSComparisonResult(UIView *a, UIView *b) {
            CGFloat ax = [a convertRect:a.bounds
                toView:bar].origin.x;
            CGFloat bx = [b convertRect:b.bounds
                toView:bar].origin.x;
            return ax < bx ? NSOrderedAscending
                : ax > bx ? NSOrderedDescending : NSOrderedSame;
        }];
    CGRect frame = [controls[1] convertRect:controls[1].bounds
        toView:bar];
    *outX = CGRectGetMidX(frame);
    return *outX > 0 && *outX < bar.bounds.size.width;
}
// Batch518 (user: 闪间距一起修): the settled spacer
// width is cached per bar-width+title (persisted), so
// a returning guest starts centred on the first frame
// instead of resetting to 28pt and visibly shifting
// when the 0.4s settle check lands.
static NSString *SimpleGuestCentreSignature(UINavigationBar *bar) {
    return [NSString stringWithFormat:@"%.0f|%@",
        bar.bounds.size.width, bar.topItem.title ?: @""];
}
static NSMutableDictionary<NSString *, NSNumber *>
    *SimpleGuestSpacerWidthCache = nil;
static NSMutableDictionary<NSString *, NSNumber *>
    *SimpleGuestSpacerWidths(void) {
    if (!SimpleGuestSpacerWidthCache) {
        NSDictionary *stored = [NSUserDefaults.standardUserDefaults
            dictionaryForKey:@"SimpleGuestSpacerWidths"];
        SimpleGuestSpacerWidthCache =
            [NSMutableDictionary dictionary];
        for (NSString *key in stored ?: @{})
            if ([stored[key] isKindOfClass:NSNumber.class])
                SimpleGuestSpacerWidthCache[key] = stored[key];
    }
    return SimpleGuestSpacerWidthCache;
}
static NSNumber *SimpleGuestCachedSpacerWidth(NSString *signature) {
    return SimpleGuestSpacerWidths()[signature];
}
static void SimpleGuestCacheSpacerWidth(NSString *signature,
                                        CGFloat width) {
    if (!signature.length) return;
    NSMutableDictionary *cache = SimpleGuestSpacerWidths();
    if ([cache[signature] doubleValue] == width) return;
    if (cache.count > 64) [cache removeAllObjects];
    cache[signature] = @(width);
    // Perf: coalesce the defaults write; this is only a
    // first-frame centring cache, re-derived if lost.
    static NSUInteger persistGeneration = 0;
    NSUInteger generation = ++persistGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.5 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (generation != persistGeneration) return;
            [NSUserDefaults.standardUserDefaults
                setObject:[cache copy]
                forKey:@"SimpleGuestSpacerWidths"];
        });
}
static void SimpleGuestScheduleCentreSettle(UINavigationBar *bar) {
    // Perf: one pending settle per bar; repeated layouts
    // must not keep pushing the check out / re-arming it.
    if (objc_getAssociatedObject(bar,
            @selector(simpleGuestSettleScheduled)))
        return;
    objc_setAssociatedObject(bar,
        @selector(simpleGuestSettleScheduled), @YES,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSNumber *generation = objc_getAssociatedObject(bar,
        @selector(simpleGuestCentreGeneration));
    NSInteger next = generation.integerValue + 1;
    objc_setAssociatedObject(bar,
        @selector(simpleGuestCentreGeneration), @(next),
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UINavigationBar *weakBar = bar;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.4 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        UINavigationBar *bar = weakBar;
        if (bar)
            objc_setAssociatedObject(bar,
                @selector(simpleGuestSettleScheduled), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!bar || !bar.window) return;
        NSNumber *current = objc_getAssociatedObject(bar,
            @selector(simpleGuestCentreGeneration));
        if (current.integerValue != next) return;
        // Batch540/541: centre settle is another delayed
        // arrange writer; inside a bar toggle's
        // transition window it must not re-arrange
        // geometry. Defer past the window instead of
        // dropping, so centring still converges.
        NSNumber *until = objc_getAssociatedObject(bar,
            @selector(simpleGuestBarTransitionUntil));
        NSTimeInterval remain = until
            ? until.doubleValue -
                  [NSDate timeIntervalSinceReferenceDate]
            : 0;
        if (remain > 0) {
            __weak UINavigationBar *weakBar2 = bar;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)((remain + 0.05) * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    UINavigationBar *strongBar = weakBar2;
                    if (strongBar)
                        SimpleGuestScheduleCentreSettle(
                            strongBar);
                });
            return;
        }
        if (fabs(bar.bounds.size.width -
                 bar.window.bounds.size.width) >= 1)
            return;
        UINavigationItem *item = bar.topItem;
        if (!item) return;
        NSArray<UIBarButtonItem *> *buttons =
            SimpleGuestWindowButtons(item);
        if (buttons.count != 3 ||
            !SimpleGuestBottomWindowBar(item, buttons))
            return;
        CGFloat midX = 0;
        if (!SimpleGuestMiddleCentre(bar, buttons, &midX))
            return;
        CGFloat error = midX - bar.bounds.size.width / 2;
        if (fabs(error) >= 60) return;
        if (fabs(error) <= 0.5) {
            NSNumber *width = objc_getAssociatedObject(bar,
                @selector(simpleGuestTrailingWidth));
            SimpleGuestCacheSpacerWidth(
                SimpleGuestCentreSignature(bar),
                width ? width.doubleValue : 28);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestCentreConverged), @YES,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        NSNumber *adjustments = objc_getAssociatedObject(bar,
            @selector(simpleGuestCentreAdjustments));
        if (adjustments.integerValue >= 8) return;
        NSNumber *factor = objc_getAssociatedObject(bar,
            @selector(simpleGuestCentreFactor));
        CGFloat step = factor ? factor.doubleValue : 2;
        NSNumber *lastError = objc_getAssociatedObject(bar,
            @selector(simpleGuestCentreLastError));
        if (lastError &&
            ((lastError.doubleValue > 0) != (error > 0)) &&
            fabs(error) >= fabs(lastError.doubleValue) * 0.75)
            step = MAX(0.25, step / 2);
        NSNumber *width = objc_getAssociatedObject(bar,
            @selector(simpleGuestTrailingWidth));
        CGFloat currentWidth = width ? width.doubleValue : 28;
        CGFloat want = MIN(160, MAX(8,
            currentWidth + step * error));
        if (fabs(want - currentWidth) <= 0.5) return;
        objc_setAssociatedObject(bar,
            @selector(simpleGuestTrailingWidth), @(want),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SimpleGuestCacheSpacerWidth(
            SimpleGuestCentreSignature(bar), want);
        objc_setAssociatedObject(bar,
            @selector(simpleGuestCentreAdjustments),
            @(adjustments.integerValue + 1),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(bar,
            @selector(simpleGuestCentreFactor), @(step),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(bar,
            @selector(simpleGuestCentreLastError), @(error),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Force a fresh spacer item at the new width.
        objc_setAssociatedObject(bar,
            @selector(simpleGuestTrailingSpacer), nil,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SimpleArrangeGuestWindowBar(bar, NO);
        [bar setNeedsLayout];
        SimpleGuestScheduleCentreSettle(bar);
    });
}
// Batch522 (user: 给我修好): root cause of 519-521
// having no effect on device was timing, not the
// object. Every pin (init / willAppear / maximize /
// updateVerticalConstraints) can run before the host
// creates the presenter -- setUpAppPresenter runs
// async after the extension request completes -- and
// the tick early-returns while a guest covers the
// host, so nothing ever re-pinned once the presenter
// existed. 519 stored a nil content view, 520 stored
// presenterReady=NO and forced radius 0 forever, 521
// returned unapplied and no later arrange arrived.
// Fix at the source: hook the host's own
// setUpAppPresenter and pin in the same frame it
// finishes (presenter + scene now exist), and drop
// the stamp-only early return so a replaced presenter
// or an overwritten scene setting is rewritten.
// The corner itself is written on the host group
// only, both host mechanisms, no added layer/mask/
// fill; scene bottom stays -44 (batch524 bar lift
// raises only the pill, not the group):
// 1. appSceneVC.view (the host container constrained
//    top-to-stack-top / bottom-to-stack-bottom-44)
//    gets cornerRadius 32, maskedCorners bottom two
//    only, masksToBounds on -- the same container
//    clipping the host fork uses for window corners.
//    Gated on the presenter existing, because
//    setUpAppPresenter reads this view's radius into
//    the scene config for all four corners; writing
//    32 before setup would round the top too.
// 2. The scene's own cornerRadiusConfiguration
//    (host mechanism in setUpAppPresenter) gets
//    bottom-left/bottom-right 32, top corners 0, so
//    the remote guest surface itself rounds down at
//    the strip's top edge and the stack's
//    systemBackground shows through: the white strip
//    bends up at both ends as one piece with the
//    group. Adaptive: bottom bar + full width only;
//    top bar / hidden bar / windowed guest restore
//    radius 0 on both.
static void SimpleApplyGuestStripCorner(
    UINavigationBar *bar, BOOL bottomBar) {
    NSValue *stored = objc_getAssociatedObject(
        bar, @selector(simpleGuestSceneVC));
    id sceneVC = stored.nonretainedObjectValue;
    if (!sceneVC) return;
    id presenter = nil;
    if ([sceneVC respondsToSelector:@selector(presenter)])
        presenter = ((id (*)(id, SEL))objc_msgSend)(
            sceneVC, @selector(presenter));
    UIView *container =
        [sceneVC isKindOfClass:UIViewController.class] &&
        ((UIViewController *)sceneVC).isViewLoaded
        ? ((UIViewController *)sceneVC).view : nil;
    BOOL fullWidth = YES;
    if (container.window && container.superview)
        fullWidth = container.bounds.size.width >=
            container.window.bounds.size.width - 1;
    CGFloat radius = (bottomBar && !bar.hidden &&
                      presenter && fullWidth) ? 32 : 0;
    if (container) {
        CALayer *layer = container.layer;
        // Batch539 (user: 还是一样,先平再显示/一直闪/修):
        // cornerRadius is animatable. Written inside the
        // host's 0.3s block (or with implicit actions after
        // it) the radius itself interpolates 32<->0 while
        // the strip slides, so the corner visibly flattens
        // before the strip leaves and rounds only after it
        // arrives. The strip's motion is the host's frame
        // animation; the radius must snap, never animate.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (fabs(layer.cornerRadius - radius) > 0.5)
            layer.cornerRadius = radius;
        CACornerMask corners = radius > 0
            ? (kCALayerMinXMaxYCorner |
               kCALayerMaxXMaxYCorner)
            : (kCALayerMinXMinYCorner |
               kCALayerMaxXMinYCorner |
               kCALayerMinXMaxYCorner |
               kCALayerMaxXMaxYCorner);
        if (layer.maskedCorners != corners)
            layer.maskedCorners = corners;
        if (layer.cornerCurve != kCACornerCurveContinuous)
            layer.cornerCurve = kCACornerCurveContinuous;
        if (layer.masksToBounds != (radius > 0))
            layer.masksToBounds = radius > 0;
        [CATransaction commit];
    }
    if (!presenter) {
        // Presenter not up yet: clear the stamp so the
        // setUpAppPresenter hook (or next pin) writes
        // the scene config instead of trusting 521's
        // applied mark. Container stays radius 0 here
        // for the reason above.
        objc_setAssociatedObject(
            sceneVC, @selector(simpleGuestStripCornerRadius),
            nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(
            sceneVC, @selector(simpleGuestStripPresenter),
            nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    NSNumber *applied = objc_getAssociatedObject(
        sceneVC, @selector(simpleGuestStripCornerRadius));
    NSValue *appliedPresenter = objc_getAssociatedObject(
        sceneVC, @selector(simpleGuestStripPresenter));
    if (applied &&
        fabs(applied.doubleValue - radius) <= 0.5 &&
        appliedPresenter.nonretainedObjectValue == presenter)
        return;
    id scene = nil;
    if ([presenter respondsToSelector:@selector(scene)])
        scene = ((id (*)(id, SEL))objc_msgSend)(
            presenter, @selector(scene));
    static Class configClass;
    if (!configClass)
        configClass =
            NSClassFromString(@"BSCornerRadiusConfiguration");
    if (!scene || !configClass ||
        ![scene respondsToSelector:
            @selector(updateSettingsWithBlock:)])
        return; // retry on next pin / setup hook
    id config = ((id (*)(id, SEL, CGFloat, CGFloat,
                         CGFloat, CGFloat))objc_msgSend)(
        [configClass alloc],
        @selector(initWithTopLeft:bottomLeft:bottomRight:topRight:),
        0, radius, radius, 0);
    if (!config) return;
    ((void (*)(id, SEL, id))objc_msgSend)(scene,
        @selector(updateSettingsWithBlock:),
        ^(id settings) {
            [settings setValue:config
                forKey:@"cornerRadiusConfiguration"];
        });
    objc_setAssociatedObject(
        sceneVC, @selector(simpleGuestStripCornerRadius),
        @(radius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(
        sceneVC, @selector(simpleGuestStripPresenter),
        [NSValue valueWithNonretainedObject:presenter],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void SimpleArrangeSignatureFields(UINavigationBar *bar,
        UINavigationItem *item,
        id __unsafe_unretained *centreFirst,
        id __unsafe_unretained *trailingFirst,
        id __unsafe_unretained *rightFirst,
        CGFloat *width, CGRect *geometry,
        BOOL *converged, BOOL *bottomKnown, BOOL *bottom,
        NSInteger *shape, CGFloat *spacing,
        id __unsafe_unretained *presenter,
        CGFloat *containerWidth) {
    NSArray *centre = item.centerItemGroups;
    NSArray *trailing = item.trailingItemGroups;
    NSNumber *storedWidth = objc_getAssociatedObject(bar,
        @selector(simpleGuestTrailingWidth));
    *centreFirst = centre.count == 1
        ? ((UIBarButtonItemGroup *)centre.firstObject)
              .barButtonItems.firstObject : nil;
    *trailingFirst = trailing.count == 1
        ? ((UIBarButtonItemGroup *)trailing.firstObject)
              .barButtonItems.firstObject : nil;
    *rightFirst = item.rightBarButtonItems.firstObject;
    *width = storedWidth ? storedWidth.doubleValue : 28;
    *geometry = CGRectMake(bar.bounds.size.width,
        bar.bounds.size.height,
        bar.window ? bar.window.bounds.size.width : 0,
        bar.window ? bar.window.safeAreaInsets.bottom : 0);
    *converged = objc_getAssociatedObject(bar,
        @selector(simpleGuestCentreConverged)) != nil;
    *bottomKnown = NO;
    *bottom = NO;
    NSUserDefaults *suite = SimpleSharedSuite();
    if ([suite objectForKey:@"LCMultitaskBottomWindowBar"]) {
        *bottomKnown = YES;
        *bottom = [suite boolForKey:@"LCMultitaskBottomWindowBar"];
    } else if ([NSUserDefaults.standardUserDefaults
            objectForKey:@"LCMultitaskBottomWindowBar"]) {
        *bottomKnown = YES;
        *bottom = [NSUserDefaults.standardUserDefaults
            boolForKey:@"LCMultitaskBottomWindowBar"];
    }
    // Shape: group/item counts + window-button enabled
    // bits, so a host rewrite that keeps the first items
    // still re-runs the arrange.
    NSArray *centreItems = centre.count == 1
        ? ((UIBarButtonItemGroup *)centre.firstObject)
              .barButtonItems : nil;
    NSArray *trailingItems = trailing.count == 1
        ? ((UIBarButtonItemGroup *)trailing.firstObject)
              .barButtonItems : nil;
    NSInteger shapeValue =
        (NSInteger)MIN(centre.count, (NSUInteger)15) |
        ((NSInteger)MIN(trailing.count, (NSUInteger)15) << 4) |
        ((NSInteger)MIN(centreItems.count, (NSUInteger)15) << 8) |
        ((NSInteger)MIN(trailingItems.count, (NSUInteger)15) << 12) |
        ((NSInteger)MIN(item.leftBarButtonItems.count,
                        (NSUInteger)15) << 16) |
        ((NSInteger)MIN(item.rightBarButtonItems.count,
                        (NSUInteger)15) << 20);
    NSArray *buttons = centreItems.count
        ? centreItems : item.rightBarButtonItems;
    for (NSInteger i = 0; i < MIN((NSInteger)buttons.count, 3); i++)
        if (((UIBarButtonItem *)buttons[i]).enabled)
            shapeValue |= (1 << (24 + i));
    *shape = shapeValue;
    *spacing = 0;
    if ([bar.superview isKindOfClass:UIStackView.class]) {
        UIStackView *stack = (UIStackView *)bar.superview;
        NSUInteger index = [stack.arrangedSubviews indexOfObject:bar];
        if (index != NSNotFound && index > 0)
            *spacing = [stack customSpacingAfterView:
                stack.arrangedSubviews[index - 1]];
    }
    // Presenter/container: the strip corner can only be
    // written once the presenter exists (batch522), so
    // its arrival must not be swallowed by the early exit.
    NSValue *storedVC = objc_getAssociatedObject(bar,
        @selector(simpleGuestSceneVC));
    id sceneVC = storedVC.nonretainedObjectValue;
    *presenter = nil;
    if ([sceneVC respondsToSelector:@selector(presenter)])
        *presenter = ((id (*)(id, SEL))objc_msgSend)(
            sceneVC, @selector(presenter));
    *containerWidth =
        [sceneVC isKindOfClass:UIViewController.class] &&
        ((UIViewController *)sceneVC).isViewLoaded
        ? ((UIViewController *)sceneVC).view.bounds.size.width
        : 0;
}
static BOOL SimpleArrangeSignatureMatches(UINavigationBar *bar,
        UINavigationItem *item, BOOL *convergedOut) {
    __unsafe_unretained id centreFirst, trailingFirst, rightFirst;
    __unsafe_unretained id presenter;
    CGFloat width, spacing, containerWidth;
    CGRect geometry;
    BOOL converged, bottomKnown, bottom;
    NSInteger shape;
    SimpleArrangeSignatureFields(bar, item, &centreFirst,
        &trailingFirst, &rightFirst, &width, &geometry,
        &converged, &bottomKnown, &bottom, &shape, &spacing,
        &presenter, &containerWidth);
    if (convergedOut) *convergedOut = converged;
    NSValue *storedItem = objc_getAssociatedObject(bar,
        @selector(simpleArrangeItem));
    if (!storedItem) return NO;
    NSValue *storedCentre = objc_getAssociatedObject(bar,
        @selector(simpleArrangeCentreFirst));
    NSValue *storedTrailing = objc_getAssociatedObject(bar,
        @selector(simpleArrangeTrailingFirst));
    NSValue *storedRight = objc_getAssociatedObject(bar,
        @selector(simpleArrangeRightFirst));
    NSNumber *storedWidth = objc_getAssociatedObject(bar,
        @selector(simpleArrangeWidth));
    NSNumber *storedStyle = objc_getAssociatedObject(bar,
        @selector(simpleArrangeStyle));
    NSString *storedTitle = objc_getAssociatedObject(bar,
        @selector(simpleArrangeTitle));
    NSValue *storedGeometry = objc_getAssociatedObject(bar,
        @selector(simpleArrangeGeometry));
    NSNumber *storedConverged = objc_getAssociatedObject(bar,
        @selector(simpleArrangeConverged));
    NSNumber *storedBottom = objc_getAssociatedObject(bar,
        @selector(simpleArrangeBottom));
    BOOL storedHidden = objc_getAssociatedObject(bar,
        @selector(simpleArrangeBarHidden)) != nil;
    NSNumber *storedShape = objc_getAssociatedObject(bar,
        @selector(simpleArrangeShape));
    NSNumber *storedSpacing = objc_getAssociatedObject(bar,
        @selector(simpleArrangeSpacing));
    NSValue *storedPresenter = objc_getAssociatedObject(bar,
        @selector(simpleArrangePresenter));
    NSNumber *storedContainer = objc_getAssociatedObject(bar,
        @selector(simpleArrangeContainerWidth));
    return storedItem.nonretainedObjectValue == item &&
        storedShape.integerValue == shape &&
        fabs(storedSpacing.doubleValue - spacing) < 0.01 &&
        storedPresenter.nonretainedObjectValue == presenter &&
        fabs(storedContainer.doubleValue - containerWidth) < 0.01 &&
        storedCentre.nonretainedObjectValue == centreFirst &&
        storedTrailing.nonretainedObjectValue == trailingFirst &&
        storedRight.nonretainedObjectValue == rightFirst &&
        fabs(storedWidth.doubleValue - width) < 0.01 &&
        storedStyle.integerValue == (NSInteger)item.style &&
        [storedTitle isEqualToString:item.title ?: @""] &&
        storedGeometry &&
        CGRectEqualToRect(storedGeometry.CGRectValue, geometry) &&
        storedConverged.boolValue == converged &&
        (!bottomKnown ||
         (storedBottom && storedBottom.boolValue == bottom)) &&
        storedHidden == bar.hidden;
}
static void SimpleRecordArrangeSignature(UINavigationBar *bar,
                                        UINavigationItem *item) {
    __unsafe_unretained id centreFirst, trailingFirst, rightFirst;
    __unsafe_unretained id presenter;
    CGFloat width, spacing, containerWidth;
    CGRect geometry;
    BOOL converged, bottomKnown, bottom;
    NSInteger shape;
    SimpleArrangeSignatureFields(bar, item, &centreFirst,
        &trailingFirst, &rightFirst, &width, &geometry,
        &converged, &bottomKnown, &bottom, &shape, &spacing,
        &presenter, &containerWidth);
    objc_setAssociatedObject(bar, @selector(simpleArrangeShape),
        @(shape), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar, @selector(simpleArrangeSpacing),
        @(spacing), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangePresenter),
        presenter
            ? [NSValue valueWithNonretainedObject:presenter]
            : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeContainerWidth),
        @(containerWidth), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar, @selector(simpleArrangeItem),
        [NSValue valueWithNonretainedObject:item],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeCentreFirst),
        centreFirst
            ? [NSValue valueWithNonretainedObject:centreFirst]
            : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeTrailingFirst),
        trailingFirst
            ? [NSValue valueWithNonretainedObject:trailingFirst]
            : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeRightFirst),
        rightFirst
            ? [NSValue valueWithNonretainedObject:rightFirst]
            : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar, @selector(simpleArrangeWidth),
        @(width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar, @selector(simpleArrangeStyle),
        @(item.style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar, @selector(simpleArrangeTitle),
        item.title ?: @"", OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeGeometry),
        [NSValue valueWithCGRect:geometry],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeConverged), @(converged),
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeBottom),
        bottomKnown ? @(bottom) : nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,
        @selector(simpleArrangeBarHidden),
        bar.hidden ? @YES : nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void SimpleArrangeGuestWindowBar(UINavigationBar *bar,
                                        BOOL fromLayout) {
    static BOOL arranging = NO;
    if (!bar || arranging) return;
    // Batch538 (user: 圆角处先平再下移消失/还有闪/修):
    // during the host's 0.3s bar hide/show animation the
    // updateVerticalConstraints hook owns the geometry
    // (corner held / written at the right end, spacing
    // and height animated in parallel). Arrange must not
    // run mid-animation: its signature mismatch on the
    // hidden flip used to clear corner/spacing/lift on
    // the first frame while the strip was still sliding,
    // so the corner flattened before the strip left and
    // the stack jumped a frame. The hook re-pins once
    // the animation settles; nothing is recorded here,
    // so that settle arrange still runs in full.
    // Batch539 (user: 还是一样/一直闪/修): 538 armed
    // this guard only after the host method returned,
    // but the host flips hidden and calls layoutIfNeeded
    // inside its own animation block, so this arrange
    // ran (from the bar's layoutSubviews) and cleared
    // the corner before the guard existed -- device
    // video unchanged. The hook now arms the guard
    // before calling the host. One write still belongs
    // inside that first layout: the spacing/height
    // targets, so the stack total the host animates is
    // already consistent (collapse spacing -13.5->0 with
    // bar height 0, expand 0->-13.5 with height 44->57.5)
    // instead of a parallel animation fighting it.
    // Applied once per transition, only fromLayout
    // (i.e. inside the host's animation block); a tick
    // pin mid-animation must not flush model frames.
    // The corner is never cleared here: collapse holds
    // 32 until the settle pin, expand writes 32 now
    // (snapped, see SimpleApplyGuestStripCorner).
    NSNumber *transitionUntil = objc_getAssociatedObject(
        bar, @selector(simpleGuestBarTransitionUntil));
    if (transitionUntil &&
        transitionUntil.doubleValue >
            [NSDate timeIntervalSinceReferenceDate]) {
        if (!fromLayout) return;
        // Only while the host method itself is on the
        // stack (its animation block is executing): a
        // later layout pass inside the 0.32s window is
        // outside that block, and flushing model frames
        // there would jump the strip to its final frame.
        if (!objc_getAssociatedObject(
                bar, @selector(simpleGuestBarTransitionInHost)))
            return;
        NSNumber *generation = objc_getAssociatedObject(
            bar, @selector(simpleGuestBarTransitionGeneration));
        NSNumber *applied = objc_getAssociatedObject(
            bar, @selector(simpleGuestBarTransitionApplied));
        if (applied &&
            applied.unsignedIntegerValue ==
                generation.unsignedIntegerValue)
            return;
        UINavigationItem *item = bar.topItem;
        NSArray<UIBarButtonItem *> *buttons = item
            ? SimpleGuestWindowButtons(item) : @[];
        if (buttons.count != 3 ||
            !SimpleGuestBottomWindowBar(item, buttons) ||
            !bar.window ||
            ![bar.superview isKindOfClass:UIStackView.class])
            return;
        objc_setAssociatedObject(bar,
            @selector(simpleGuestBarTransitionApplied),
            generation ?: @0,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIStackView *stack = (UIStackView *)bar.superview;
        NSUInteger index =
            [stack.arrangedSubviews indexOfObject:bar];
        if (index == NSNotFound || index == 0) return;
        UIView *before = stack.arrangedSubviews[index - 1];
        CGFloat lift = MIN(13.5, bar.window.safeAreaInsets.bottom);
        CGFloat wantSpacing = bar.hidden ? 0 : -lift;
        if (fabs([stack customSpacingAfterView:before] -
                 wantSpacing) > 0.01)
            [stack setCustomSpacing:wantSpacing
                          afterView:before];
        if (!bar.hidden) {
            for (NSLayoutConstraint *constraint in bar.constraints) {
                if (constraint.firstItem != bar ||
                    constraint.secondItem ||
                    constraint.firstAttribute !=
                        NSLayoutAttributeHeight ||
                    constraint.constant < 40 ||
                    constraint.constant > 80)
                    continue;
                CGFloat want = 44 + lift;
                if (fabs(constraint.constant - want) > 0.01)
                    constraint.constant = want;
            }
            SimpleApplyGuestStripCorner(bar, YES);
        }
        // Still inside the host's animation block: flush
        // now so these frame changes join its 0.3s
        // animation instead of landing a frame later.
        [stack layoutIfNeeded];
        return;
    }
    UINavigationItem *item = bar.topItem;
    if (!item) return;
    // Perf: this runs from the bar's layoutSubviews. When
    // every input the arrange writes from is unchanged
    // since the last completed arrange, its writes still
    // stand and the full pass is skipped. The signature
    // is recorded only after a completed arrange (below),
    // so the geometry-freeze delayed re-arrange and any
    // host rewrite still run in full.
    {
        BOOL converged = NO;
        if (SimpleArrangeSignatureMatches(bar, item, &converged)) {
            if (fromLayout && bar.window && !converged &&
                item.style == UINavigationItemStyleEditor &&
                fabs(bar.bounds.size.width -
                     bar.window.bounds.size.width) < 1)
                SimpleGuestScheduleCentreSettle(bar);
            return;
        }
    }
    NSArray<UIBarButtonItem *> *buttons =
        SimpleGuestWindowButtons(item);
    if (buttons.count != 3) return;
    arranging = YES;
    for (UIBarButtonItem *button in buttons)
        if (!button.enabled) button.enabled = YES;
    BOOL bottomBar = SimpleGuestBottomWindowBar(item, buttons);
    if (bottomBar) {
        if (item.style != UINavigationItemStyleEditor)
            item.style = UINavigationItemStyleEditor;
        // Batch504: pill alone in the centre group,
        // invisible spacer in the trailing group (see
        // the measurement note above). A new bar width
        // or title restarts from the measured 28pt
        // trailing width and lets the settled check
        // re-converge for that geometry.
        NSString *signature = SimpleGuestCentreSignature(bar);
        NSString *lastSignature = objc_getAssociatedObject(bar,
            @selector(simpleGuestCentreSignature));
        if (bar.window &&
            fabs(bar.bounds.size.width -
                 bar.window.bounds.size.width) < 1 &&
            ![signature isEqualToString:lastSignature]) {
            objc_setAssociatedObject(bar,
                @selector(simpleGuestCentreSignature), signature,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSNumber *cachedWidth =
                SimpleGuestCachedSpacerWidth(signature);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestTrailingWidth),
                cachedWidth ?: @28,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestCentreConverged),
                cachedWidth ? @YES : nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestCentreAdjustments), @0,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestCentreFactor), @2,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestCentreLastError), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestTrailingSpacer), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSNumber *width = objc_getAssociatedObject(bar,
            @selector(simpleGuestTrailingWidth));
        CGFloat trailingWidth = width ? width.doubleValue : 28;
        UIBarButtonItem *spacer = objc_getAssociatedObject(bar,
            @selector(simpleGuestTrailingSpacer));
        SimpleGuestSpacerView *spacerView =
            [spacer.customView isKindOfClass:
                SimpleGuestSpacerView.class]
            ? (SimpleGuestSpacerView *)spacer.customView : nil;
        if (!spacerView ||
            fabs(spacerView.spacerWidth - trailingWidth) > 0.5) {
            spacer = SimpleGuestTrailingSpacerItem(trailingWidth);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestTrailingSpacer), spacer,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL centreOK = item.centerItemGroups.count == 1 &&
            [item.centerItemGroups.firstObject.barButtonItems
                isEqualToArray:buttons];
        if (!centreOK)
            item.centerItemGroups = @[
                [UIBarButtonItemGroup
                    fixedGroupWithRepresentativeItem:nil
                    items:buttons]];
        BOOL trailingOK = item.trailingItemGroups.count == 1 &&
            [item.trailingItemGroups.firstObject.barButtonItems
                isEqualToArray:@[spacer]];
        if (!trailingOK)
            item.trailingItemGroups = @[
                [UIBarButtonItemGroup
                    fixedGroupWithRepresentativeItem:nil
                    items:@[spacer]]];
        if (item.leftBarButtonItems.count)
            item.leftBarButtonItems = nil;
        if (item.rightBarButtonItems.count)
            item.rightBarButtonItems = nil;
        if (fromLayout && bar.window &&
            !objc_getAssociatedObject(bar,
                @selector(simpleGuestCentreConverged)) &&
            fabs(bar.bounds.size.width -
                 bar.window.bounds.size.width) < 1)
            SimpleGuestScheduleCentreSettle(bar);
    } else {
        if (item.style != UINavigationItemStyleNavigator)
            item.style = UINavigationItemStyleNavigator;
        if (![item.rightBarButtonItems isEqualToArray:buttons])
            item.rightBarButtonItems = buttons;
        if (item.centerItemGroups.count)
            item.centerItemGroups = @[];
        if (item.trailingItemGroups.count)
            item.trailingItemGroups = @[];
        if (item.leftBarButtonItems.count)
            item.leftBarButtonItems = nil;
    }
    // Batch524/543 (user: 整组放低,胶囊上移,距手势条
    // 1pt -> 0.5pt): the group/strip stays low -- guest
    // container bottom stays host -44, white strip 44,
    // corners 32 at its top edge -- and only the bar's
    // own height grows 44 -> 57.5, so the pill (44 tall,
    // bottom-anchored in the Editor bar) rises 13.5pt
    // and protrudes above the strip, its bottom 13.5pt
    // from the screen bottom = 0.5pt above the home
    // indicator (top edge 13pt).
    // This is the fig.1 geometry; batch518 wrongly also
    // moved the guest to -58 (whole group raised) and
    // batch519 dropped the lift (pill pressed the home
    // indicator). Top bar / hidden bar restore host 44
    // (hidden: host constant 0, outside the range below,
    // untouched). Adaptive: no home indicator, no lift.
    // Batch527 (user: 定位这个闪/改): this arrange runs
    // from the bar's own layoutSubviews, and during the
    // return-to-host expansion the window safe area and
    // the guest container width change every frame, so
    // lift / bar height / negative spacing / corner
    // radius were rewritten back and forth through the
    // animation (video: right black edge breathing
    // 5-11pt, dock/strip rebounding for ~0.35s). Freeze
    // the geometry while it is changing: record the
    // signature, skip the writes, and re-arrange once
    // 0.35s after the last change, when it is stable.
    // Top bar / hidden bar still restore host 44 and
    // radius 0 immediately (no freeze off the bottom
    // bar). Steady-state values: lift 13.5, height 57.5,
    // spacing -13.5, corners 32 (batch543).
    BOOL geometryStable = YES;
    if (bottomBar && !bar.hidden && bar.window) {
        NSValue *storedVC = objc_getAssociatedObject(
            bar, @selector(simpleGuestSceneVC));
        id sceneVC = storedVC.nonretainedObjectValue;
        CGSize containerSize =
            [sceneVC isKindOfClass:UIViewController.class] &&
            ((UIViewController *)sceneVC).isViewLoaded
            ? ((UIViewController *)sceneVC).view.bounds.size
            : CGSizeZero;
        // Batch540 (user: 闪五六次/修): bar height and
        // container height must NOT be in this signature.
        // 538 added them so vertical animations engaged
        // the freeze, but both are outputs of our own
        // spacing/height writes and of every bar toggle,
        // so each toggle self-triggered the freeze and
        // armed a delayed re-arrange 0.35s after the
        // 0.32s settle -- the ~0.70s strip jump/flatten
        // in the device video, once per toggle. Vertical
        // bar animation is owned by the transition guard
        // above; return-to-host expansion still changes
        // window size / safe area / container width here.
        NSString *geometry = [NSString stringWithFormat:
            @"%.1fx%.1f|%.1f|%.1f|%.1f",
            bar.window.bounds.size.width,
            bar.window.bounds.size.height,
            bar.window.safeAreaInsets.bottom,
            bar.bounds.size.width,
            containerSize.width];
        NSString *lastGeometry = objc_getAssociatedObject(
            bar, @selector(simpleGuestGeometrySignature));
        // Batch539: the bar-transition settle pin is by
        // construction after the animation, so its final
        // geometry is stable even though it differs from
        // the pre-transition signature; freezing it again
        // only delayed the final corner/spacing write by
        // another 0.35s, where it could land inside the
        // next toggle.
        BOOL forceOnce = objc_getAssociatedObject(
            bar, @selector(simpleGuestGeometryForceOnce)) != nil;
        if (forceOnce) {
            objc_setAssociatedObject(bar,
                @selector(simpleGuestGeometryForceOnce), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(bar,
                @selector(simpleGuestGeometrySignature),
                geometry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            lastGeometry = geometry;
        }
        if (![geometry isEqualToString:lastGeometry]) {
            geometryStable = NO;
            objc_setAssociatedObject(bar,
                @selector(simpleGuestGeometrySignature),
                geometry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSNumber *generation = objc_getAssociatedObject(
                bar, @selector(simpleGuestGeometryGeneration));
            NSUInteger next = generation.unsignedIntegerValue + 1;
            objc_setAssociatedObject(bar,
                @selector(simpleGuestGeometryGeneration),
                @(next), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak UINavigationBar *weakBar = bar;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    UINavigationBar *strongBar = weakBar;
                    if (!strongBar) return;
                    NSNumber *current = objc_getAssociatedObject(
                        strongBar,
                        @selector(simpleGuestGeometryGeneration));
                    if (current.unsignedIntegerValue != next)
                        return; // a newer change re-armed it
                    // Batch540/541: a bar toggle owns
                    // geometry until its settle; this
                    // delayed writer must not land inside
                    // that window. The settle pin writes
                    // final state.
                    NSNumber *until = objc_getAssociatedObject(
                        strongBar,
                        @selector(simpleGuestBarTransitionUntil));
                    if (until && until.doubleValue >
                            [NSDate timeIntervalSinceReferenceDate])
                        return;
                    SimpleArrangeGuestWindowBar(strongBar, NO);
                });
        }
    }
    if (!geometryStable) {
        arranging = NO;
        return;
    }
    SimpleApplyGuestStripCorner(bar, bottomBar);
    CGFloat lift = (bottomBar && !bar.hidden && bar.window)
        ? MIN(13.5, bar.window.safeAreaInsets.bottom) : 0;
    // Batch525 (user: 闪修): batch524 grew the bar 44->58
    // inside the host's vertical stack with nothing
    // giving the lift back, so the stack solver kept
    // breaking/restoring the height and the whole strip
    // jumped 44<->58 (video: bottom band breathing).
    // Give it back as negative custom spacing before the
    // bar: stack total unchanged, guest bottom stays
    // -44, strip stays 44, pill alone rises 14. Written
    // only on change, like the height below, so layout
    // passes converge instead of fighting.
    if ([bar.superview isKindOfClass:UIStackView.class]) {
        UIStackView *stack = (UIStackView *)bar.superview;
        NSUInteger index =
            [stack.arrangedSubviews indexOfObject:bar];
        if (index != NSNotFound && index > 0) {
            UIView *before = stack.arrangedSubviews[index - 1];
            CGFloat wantSpacing = -lift;
            if (fabs([stack customSpacingAfterView:before] -
                     wantSpacing) > 0.01)
                [stack setCustomSpacing:wantSpacing
                              afterView:before];
        }
    }
    for (NSLayoutConstraint *constraint in bar.constraints) {
        if (constraint.firstItem != bar ||
            constraint.secondItem ||
            constraint.firstAttribute != NSLayoutAttributeHeight ||
            constraint.constant < 40 ||
            constraint.constant > 80)
            continue;
        CGFloat want = 44 + lift;
        if (fabs(constraint.constant - want) > 0.01)
            constraint.constant = want;
    }
    SimpleRecordArrangeSignature(bar, item);
    arranging = NO;
}
static IMP SimpleOrigNavBarLayout = NULL;
static void SimpleGuestNavBarLayout(id self, SEL _cmd) {
    ((void (*)(id, SEL))SimpleOrigNavBarLayout)(self, _cmd);
    if (objc_getAssociatedObject(
            self, @selector(simpleGuestWindowBar)))
        SimpleArrangeGuestWindowBar((UINavigationBar *)self, YES);
}
static void SimplePinGuestStyle(UIViewController *guest) {
    if (!guest) return;
    // Batch498: keep the window-bar title in sync with
    // the custom label; pinning runs on appear/maximize
    // and on the cover tick, so a rename made while the
    // guest was minimized shows on return.
    SimpleApplyGuestLabel(guest);
    UIUserInterfaceStyle style =
        UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    BOOL styleKnown = style != UIUserInterfaceStyleUnspecified;
    if (styleKnown && guest.overrideUserInterfaceStyle != style)
        guest.overrideUserInterfaceStyle = style;
    UINavigationBar *guestBar = nil;
    if (!guest.isViewLoaded) return;
    if (styleKnown && guest.view.overrideUserInterfaceStyle != style)
        guest.view.overrideUserInterfaceStyle = style;
    if ([guest respondsToSelector:@selector(navigationBar)]) {
        UIView *bar = ((id (*)(id, SEL))objc_msgSend)(guest,
            @selector(navigationBar));
        if ([bar isKindOfClass:UINavigationBar.class]) {
            UIUserInterfaceStyle barStyle = style;
            if (barStyle != UIUserInterfaceStyleUnspecified &&
                bar.overrideUserInterfaceStyle != barStyle) {
                bar.overrideUserInterfaceStyle = barStyle;
                [bar setNeedsLayout];
            }
            // Mark the host's window bar so its layout
            // pass arranges centring + strip corners.
            objc_setAssociatedObject(
                bar, @selector(simpleGuestWindowBar), @YES,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // Remember the host app-scene VC (not
            // retained -- it lives inside the guest)
            // so the strip corners can write the
            // scene's own cornerRadiusConfiguration
            // (batch521). Refreshed every pin; the
            // presenter appears when the host sets
            // the scene up, and an unapplied radius
            // retries on the next pin.
            id sceneVC = nil;
            if ([guest respondsToSelector:
                    @selector(appSceneVC)])
                sceneVC = ((id (*)(id, SEL))objc_msgSend)(
                    guest, @selector(appSceneVC));
            objc_setAssociatedObject(
                bar, @selector(simpleGuestSceneVC),
                sceneVC
                    ? [NSValue valueWithNonretainedObject:
                           sceneVC]
                    : nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            guestBar = (UINavigationBar *)bar;
            // Never force layout here (re-enters the
            // host opening animation); the bar's own
            // layout pass arranges once it has bounds.
            SimpleArrangeGuestWindowBar(
                (UINavigationBar *)bar, NO);
        }
    }
    // Batch481 (user: 红色x有时候变白色): the host top-nav
    // restyle recolors image views inside the right-button
    // zone to the wallpaper primary (white on a dark
    // wallpaper). When a guest covers the host but cover
    // detection missed that pass, the guest title bar's
    // rightmost button -- the red close x, alone inside
    // the zone -- got painted white; yellow/green sat
    // outside it and kept their color. The zone recolor
    // now skips guest subtrees (below); also restore the
    // host's own tints here so an already-whitened x
    // recovers on the next pin instead of staying white
    // for the guest's lifetime.
    // Batch495: the window buttons live on the bar's own
    // top item (left/right/centre), not the guest VC's
    // navigationItem; restore tints where they actually are.
    UINavigationItem *item = guestBar.topItem ?: guest.navigationItem;
    NSMutableArray<UIBarButtonItem *> *items =
        [NSMutableArray array];
    [items addObjectsFromArray:item.leftBarButtonItems ?: @[]];
    [items addObjectsFromArray:item.rightBarButtonItems ?: @[]];
    for (UIBarButtonItemGroup *group in item.centerItemGroups ?: @[])
        [items addObjectsFromArray:group.barButtonItems ?: @[]];
    for (UIBarButtonItem *button in items) {
        // Batch514: host tints only (systemRed/Green/
        // Yellow, as the host sets them); the batch505
        // darker light-style variants are deleted. This
        // only undoes a whitened close x (batch481).
        UIColor *want = nil;
        if (button.action == @selector(closeWindow))
            want = UIColor.systemRedColor;
        else if (button.action == @selector(maximizeWindow))
            want = UIColor.systemGreenColor;
        else if (button.action == @selector(minimizeWindow))
            want = UIColor.systemYellowColor;
        if (!want) continue;
        if (!button.enabled) button.enabled = YES;
        if (![button.tintColor isEqual:want])
            button.tintColor = want;
    }
}
static IMP SimpleGuestOrigInit = NULL;
static id SimpleGuestInit(id self, SEL _cmd, id name, id bundleId,
                          id dataUUID, id rootVC) {
    // Batch500 (user: 自定义标签后每次进入应用都会显示
    // 原名再变自定义标签): 498 corrected the title after
    // the host init returned, but the host puts the guest
    // view into the window hierarchy and builds the nav
    // item with the original name inside init, so the
    // opening animation's first frames showed the
    // original name before the correction landed. Hand
    // the host the custom label as the window name up
    // front: title, nav item and Dock entry are born
    // with it and no frame ever carries the original.
    // The original is still recorded below, so removing
    // the custom label restores it on the next pin.
    id windowName = name;
    if ([bundleId isKindOfClass:NSString.class]) {
        NSString *custom = SimpleGuestCustomLabel(bundleId);
        if (custom.length) windowName = custom;
    }
    id guest = ((id (*)(id, SEL, id, id, id, id))SimpleGuestOrigInit)(
        self, _cmd, windowName, bundleId, dataUUID, rootVC);
    // Batch498: remember the guest's identity so the
    // window-bar title can follow the custom label
    // (改标签) instead of the original display name the
    // host baked in at creation.
    if ([name isKindOfClass:NSString.class])
        objc_setAssociatedObject(
            guest, @selector(simpleGuestOriginalName), name,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([bundleId isKindOfClass:NSString.class])
        objc_setAssociatedObject(
            guest, @selector(simpleGuestBundleKey), bundleId,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SimpleApplyGuestLabel(guest);
    SimplePinGuestStyle(guest);
    SimpleCoverGuest = guest;
    SimpleGuestCoverKnown = YES;
    return guest;
}
// Batch500: also intercept the host writing the title
// itself. Any later host write of the original name
// (re-activation paths) is substituted with the custom
// label before it can render, instead of corrected
// after; our own writes already carry the wanted title,
// and a restore write only happens when no custom label
// exists, so it passes through untouched.
static IMP SimpleGuestOrigSetTitle = NULL;
static void SimpleGuestSetTitle(id self, SEL _cmd, id title) {
    if ([title isKindOfClass:NSString.class]) {
        NSString *original = objc_getAssociatedObject(
            self, @selector(simpleGuestOriginalName));
        NSString *bundleKey = objc_getAssociatedObject(
            self, @selector(simpleGuestBundleKey));
        if (original.length && [title isEqualToString:original]) {
            NSString *custom =
                SimpleGuestCustomLabel(bundleKey);
            if (custom.length) title = custom;
        }
    }
    ((void (*)(id, SEL, id))SimpleGuestOrigSetTitle)(
        self, _cmd, title);
}
// Batch479: the top bar lagged a beat behind the guest
// content. Pinning only after init returned changed the
// bar's traits inside the host's 0.3s maximize/constraint
// animation, and the 0.5s tick could re-darken the window
// mid-animation. Pin before those animations start.
static IMP SimpleGuestOrigUpdateVertical = NULL;
static UINavigationBar *SimpleGuestBarOf(id guest) {
    if (![guest respondsToSelector:@selector(navigationBar)])
        return nil;
    UIView *bar = ((id (*)(id, SEL))objc_msgSend)(guest,
        @selector(navigationBar));
    return [bar isKindOfClass:UINavigationBar.class]
        ? (UINavigationBar *)bar : nil;
}
static void SimpleGuestUpdateVertical(id self, SEL _cmd) {
    SimpleCoverGuest = self;
    UINavigationBar *bar = SimpleGuestBarOf(self);
    BOOL wasHidden = bar ? bar.hidden : NO;
    // Batch539 (user: 还是一样,先平再显示/一直闪/修):
    // arm the transition guard BEFORE the host runs.
    // The host flips hidden and calls layoutIfNeeded
    // inside its 0.3s animation block; the bar's layout
    // pass arranges synchronously in there, and 538's
    // guard, armed only after the host returned, never
    // saw that first arrange -- it cleared the corner
    // and spacing on the animation's first frame exactly
    // as before (device video frame-identical). Whether
    // this call flips hidden is only known afterwards:
    // no flip clears the guard and re-pins below, a flip
    // keeps it for the settle pin. The pre-pin arrange
    // is blocked by the same guard; steady state was
    // already applied, and the no-flip path re-pins.
    NSUInteger next = 0;
    if (bar) {
        NSNumber *generation = objc_getAssociatedObject(
            bar, @selector(simpleGuestBarTransitionGeneration));
        next = generation.unsignedIntegerValue + 1;
        objc_setAssociatedObject(bar,
            @selector(simpleGuestBarTransitionGeneration),
            @(next), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(bar,
            @selector(simpleGuestBarTransitionUntil),
            @([NSDate timeIntervalSinceReferenceDate] + 0.32),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    SimplePinGuestStyle(self);
    if (bar)
        objc_setAssociatedObject(bar,
            @selector(simpleGuestBarTransitionInHost), @YES,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL))SimpleGuestOrigUpdateVertical)(self, _cmd);
    if (bar)
        objc_setAssociatedObject(bar,
            @selector(simpleGuestBarTransitionInHost), nil,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    bar = SimpleGuestBarOf(self) ?: bar;
    if (!bar || bar.hidden == wasHidden) {
        if (bar)
            objc_setAssociatedObject(bar,
                @selector(simpleGuestBarTransitionUntil), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // The host just rebuilt its 44/-44 constraints
        // inside its animation block; re-pin in the
        // same frame so the strip corners follow.
        SimplePinGuestStyle(self);
        return;
    }
    // Batch538 (user: 圆角处先平再下移消失/还有闪/修):
    // bar hide/show is a 0.3s host animation (hidden
    // flips on its first frame, bar height 44<->0 and
    // guest bottom -44<->0 animate). Re-pinning here
    // used to clear corner/spacing/lift immediately on
    // collapse -- corner flattened while the strip was
    // still sliding down, customSpacing (not animatable)
    // jumped the stack 14pt in one frame, and the
    // double pin + scene-config write on the animation's
    // first frame dropped a frame: the flash. Instead:
    // 1. Freeze arrange for the animation (guard at its
    //    top); the corner is held at 32 through collapse
    //    and written at the first frame on expand, and
    //    cleared only by the settle pin below, once the
    //    strip has left / arrived.
    // 2. Spacing (and bar height on expand) targets are
    //    written by the arrange transition branch inside
    //    the host's own animation block (batch539), so
    //    the stack total tracks its constraint animation
    //    instead of jumping: collapse spacing -13.5->0
    //    as the bar shrinks (guest ends flush, no lift
    //    overshoot), expand spacing 0->-13.5 and height
    //    44->57.5 as it grows (pill rises with strip,
    //    no pop at the end). The parallel block below is
    //    only a fallback for a host build whose layout
    //    never reaches the bar during the flip.
    // 3. One settle pin 0.32s later writes the final
    //    steady state (corner 0 / spacing 0 collapsed,
    //    corner 32 / spacing -13.5 / height 57.5)
    //    and records the arrange signature. A newer
    //    toggle supersedes it by generation.
    BOOL collapsing = bar.hidden;
    UINavigationItem *item = bar.topItem;
    NSArray<UIBarButtonItem *> *buttons = item
        ? SimpleGuestWindowButtons(item) : @[];
    BOOL bottomBar = buttons.count == 3 &&
        SimpleGuestBottomWindowBar(item, buttons);
    NSNumber *applied = objc_getAssociatedObject(
        bar, @selector(simpleGuestBarTransitionApplied));
    BOOL appliedInBlock = applied &&
        applied.unsignedIntegerValue == next;
    if (bottomBar && !collapsing && !appliedInBlock)
        SimpleApplyGuestStripCorner(bar, YES);
    if (bottomBar && !appliedInBlock && bar.window &&
        [bar.superview isKindOfClass:UIStackView.class]) {
        UIStackView *stack = (UIStackView *)bar.superview;
        NSUInteger index =
            [stack.arrangedSubviews indexOfObject:bar];
        if (index != NSNotFound && index > 0) {
            UIView *before = stack.arrangedSubviews[index - 1];
            CGFloat lift = MIN(13.5,
                bar.window.safeAreaInsets.bottom);
            CGFloat wantSpacing = collapsing ? 0 : -lift;
            __weak UINavigationBar *weakBar = bar;
            __weak UIStackView *weakStack = stack;
            __weak UIView *weakBefore = before;
            [UIView animateWithDuration:0.3 delay:0
                options:UIViewAnimationOptionCurveEaseInOut |
                    UIViewAnimationOptionBeginFromCurrentState
                animations:^{
                    UINavigationBar *strongBar = weakBar;
                    UIStackView *strongStack = weakStack;
                    UIView *strongBefore = weakBefore;
                    if (!strongBar || !strongStack ||
                        !strongBefore)
                        return;
                    if (fabs([strongStack
                            customSpacingAfterView:strongBefore] -
                            wantSpacing) > 0.01)
                        [strongStack setCustomSpacing:wantSpacing
                                            afterView:strongBefore];
                    if (!collapsing)
                        for (NSLayoutConstraint *constraint in
                                strongBar.constraints) {
                            if (constraint.firstItem != strongBar ||
                                constraint.secondItem ||
                                constraint.firstAttribute !=
                                    NSLayoutAttributeHeight ||
                                constraint.constant < 40 ||
                                constraint.constant > 80)
                                continue;
                            CGFloat want = 44 + lift;
                            if (fabs(constraint.constant - want) > 0.01)
                                constraint.constant = want;
                        }
                    [strongStack layoutIfNeeded];
                } completion:nil];
        }
    }
    __weak id weakGuest = self;
    __weak UINavigationBar *weakBar = bar;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.32 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            UINavigationBar *strongBar = weakBar;
            if (!strongBar) return;
            NSNumber *current = objc_getAssociatedObject(
                strongBar,
                @selector(simpleGuestBarTransitionGeneration));
            if (current.unsignedIntegerValue != next)
                return; // a newer toggle owns the settle
            objc_setAssociatedObject(strongBar,
                @selector(simpleGuestBarTransitionUntil), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // Batch540/541 (user: 闪五六次/还是一直上下
            // 闪): single writer. Cancel every pending
            // delayed writer and write final state once
            // here. 540 also locked geometry for 0.45s
            // and re-pinned on unlock at ~0.78s; that
            // unlock pin was itself the delayed writer
            // landing in the ~0.68s jump window, and the
            // jump's real source was the host scene-frame
            // disagreement fixed in
            // SimpleGuestUpdateSettings. Lock and unlock
            // pin are deleted; presenter arrival is
            // covered by the setUpAppPresenter hook and
            // rotation by the bar's own layout arrange.
            NSNumber *geoGen = objc_getAssociatedObject(
                strongBar,
                @selector(simpleGuestGeometryGeneration));
            objc_setAssociatedObject(strongBar,
                @selector(simpleGuestGeometryGeneration),
                @(geoGen.unsignedIntegerValue + 1),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSNumber *centreGen = objc_getAssociatedObject(
                strongBar,
                @selector(simpleGuestCentreGeneration));
            objc_setAssociatedObject(strongBar,
                @selector(simpleGuestCentreGeneration),
                @(centreGen.integerValue + 1),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(strongBar,
                @selector(simpleGuestSettleScheduled), nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            // Batch539: final geometry is stable by
            // construction here; do not let the 0.35s
            // geometry freeze delay this write.
            objc_setAssociatedObject(strongBar,
                @selector(simpleGuestGeometryForceOnce), @YES,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            id guest = weakGuest;
            if ([guest isKindOfClass:UIViewController.class])
                SimplePinGuestStyle(guest);
            else
                SimpleArrangeGuestWindowBar(strongBar, NO);
        });
}
static IMP SimpleGuestOrigMaximize = NULL;
static void SimpleGuestMaximize(id self, SEL _cmd) {
    SimplePinGuestStyle(self);
    SimpleCoverGuest = self;
    ((void (*)(id, SEL))SimpleGuestOrigMaximize)(self, _cmd);
    SimplePinGuestStyle(self); // same-frame re-pin
}
static IMP SimpleGuestOrigWillAppear = NULL;
static void SimpleGuestWillAppear(id self, SEL _cmd, BOOL animated) {
    SimplePinGuestStyle(self);
    SimpleCoverGuest = self;
    ((void (*)(id, SEL, BOOL))SimpleGuestOrigWillAppear)(
        self, _cmd, animated);
    SimplePinGuestStyle(self); // same-frame re-pin
}
// Batch522: the presenter/scene only exist after the
// host's async setUpAppPresenter finishes; pin the
// decorated guest (its delegate) in that same frame
// so the strip corners actually get written. Also
// pin on willActivate (host calls it inside setup,
// after configuring the scene) as the same-frame
// second chance. Both idempotent.
static IMP SimpleGuestOrigSetUpPresenter = NULL;
static void SimpleGuestSetUpPresenter(id self, SEL _cmd) {
    ((void (*)(id, SEL))SimpleGuestOrigSetUpPresenter)(
        self, _cmd);
    id guest = nil;
    if ([self respondsToSelector:@selector(delegate)])
        guest = ((id (*)(id, SEL))objc_msgSend)(
            self, @selector(delegate));
    if ([guest isKindOfClass:UIViewController.class]) {
        SimplePinGuestStyle(guest);
        SimpleCoverGuest = guest;
    }
}
static IMP SimpleGuestOrigWillActivate = NULL;
static void SimpleGuestWillActivate(id self, SEL _cmd,
                                    id sceneVC) {
    ((void (*)(id, SEL, id))SimpleGuestOrigWillActivate)(
        self, _cmd, sceneVC);
    SimplePinGuestStyle(self);
    SimpleCoverGuest = self;
}
// Batch541 (user: 还是一直上下闪/定位修): the host has
// two scene-frame writers that only agree while the bar
// is its native 44. AppSceneViewController's
// viewWillLayoutSubviews (0.05s debounce) writes
// settings.frame = container height (800: stack bottom
// -44); the decorated VC's didUpdateFromSettings writes
// view height - navigationBar height. Our 57.5pt bar
// (batch524 pill lift) makes the second writer produce
// 786, so any scene-settings diff ~0.68s after expand
// (device video frames 60-61/124/183-184: strip top
// 1475->1449px = 14pt up, corners flat because the
// surface bottom sits 14pt above the container clip,
// pill unmoved) shrank the guest surface for 1-2
// frames until the debounced writer restored 800.
// Fix at the source: wrap the host's own
// updateSettingsWithBlock: and, only while our lifted
// bottom bar is up, reconcile a frame that is exactly
// the lift short back to the container height, so both
// writers always agree. Top bar / hidden bar /
// windowed guest keep native 44 and never match.
static IMP SimpleGuestOrigUpdateSettings = NULL;
static void SimpleGuestUpdateSettings(id self, SEL _cmd,
                                      id block) {
    void (^wrapped)(id) = ^(id settings) {
        if (block) ((void (^)(id))block)(settings);
        @try {
            if (![self isKindOfClass:UIViewController.class] ||
                !((UIViewController *)self).isViewLoaded)
                return;
            id guest = nil;
            if ([self respondsToSelector:@selector(delegate)])
                guest = ((id (*)(id, SEL))objc_msgSend)(
                    self, @selector(delegate));
            UINavigationBar *bar = guest
                ? SimpleGuestBarOf(guest) : nil;
            if (!bar || bar.hidden ||
                bar.bounds.size.height <= 50)
                return;
            CGSize container =
                ((UIViewController *)self).view.bounds.size;
            NSValue *value = [settings valueForKey:@"frame"];
            if (![value isKindOfClass:NSValue.class]) return;
            CGRect frame = value.CGRectValue;
            CGFloat shortfall =
                container.height - frame.size.height;
            if (fabs(frame.size.width - container.width) < 1 &&
                shortfall > 1 && shortfall < 20) {
                frame.size.height = container.height;
                [settings setValue:
                    [NSValue valueWithCGRect:frame]
                    forKey:@"frame"];
            }
        } @catch (__unused NSException *exception) {
        }
    };
    ((void (*)(id, SEL, id))SimpleGuestOrigUpdateSettings)(
        self, _cmd, wrapped);
}
static void SimpleInstallGuestStyleHook(void) {
    static BOOL done = NO;
    if (done) return;
    Class decorated = NSClassFromString(
        @"DecoratedAppSceneViewController");
    if (!decorated) return; // retry on next tick
    // Batch488/490: arrange the bottom window bar in the
    // bar's own layout pass (marked guest bars only).
    if (!SimpleOrigNavBarLayout) {
        Method layout = class_getInstanceMethod(
            UINavigationBar.class, @selector(layoutSubviews));
        if (layout)
            SimpleOrigNavBarLayout =
                method_setImplementation(layout,
                    (IMP)SimpleGuestNavBarLayout);
    }
    Method m = class_getInstanceMethod(decorated,
        @selector(initWindowName:bundleId:dataUUID:rootVC:));
    if (m && !SimpleGuestOrigInit)
        SimpleGuestOrigInit = method_setImplementation(m,
            (IMP)SimpleGuestInit);
    m = class_getInstanceMethod(decorated,
        @selector(updateVerticalConstraints));
    if (m && !SimpleGuestOrigUpdateVertical)
        SimpleGuestOrigUpdateVertical =
            method_setImplementation(m,
                (IMP)SimpleGuestUpdateVertical);
    m = class_getInstanceMethod(decorated,
        @selector(maximizeWindow));
    if (m && !SimpleGuestOrigMaximize)
        SimpleGuestOrigMaximize = method_setImplementation(m,
            (IMP)SimpleGuestMaximize);
    // viewWillAppear: is inherited; add an override on the
    // guest class only, never replace UIViewController's.
    if (!SimpleGuestOrigWillAppear) {
        Method superMethod = class_getInstanceMethod(
            UIViewController.class, @selector(viewWillAppear:));
        unsigned count = 0;
        Method *methods = class_copyMethodList(decorated, &count);
        Method own = NULL;
        for (unsigned i = 0; i < count; i++)
            if (method_getName(methods[i]) ==
                    @selector(viewWillAppear:)) {
                own = methods[i]; break;
            }
        free(methods);
        if (own) {
            SimpleGuestOrigWillAppear =
                method_setImplementation(own,
                    (IMP)SimpleGuestWillAppear);
        } else if (superMethod &&
            class_addMethod(decorated, @selector(viewWillAppear:),
                (IMP)SimpleGuestWillAppear,
                method_getTypeEncoding(superMethod))) {
            SimpleGuestOrigWillAppear =
                method_getImplementation(superMethod);
        }
    }
    // Batch500: setTitle: override on the guest class
    // only (inherited; never replace UIViewController's).
    if (!SimpleGuestOrigSetTitle) {
        Method superMethod = class_getInstanceMethod(
            UIViewController.class, @selector(setTitle:));
        unsigned count = 0;
        Method *methods = class_copyMethodList(decorated, &count);
        Method own = NULL;
        for (unsigned i = 0; i < count; i++)
            if (method_getName(methods[i]) ==
                    @selector(setTitle:)) {
                own = methods[i]; break;
            }
        free(methods);
        if (own) {
            SimpleGuestOrigSetTitle =
                method_setImplementation(own,
                    (IMP)SimpleGuestSetTitle);
        } else if (superMethod &&
            class_addMethod(decorated, @selector(setTitle:),
                (IMP)SimpleGuestSetTitle,
                method_getTypeEncoding(superMethod))) {
            SimpleGuestOrigSetTitle =
                method_getImplementation(superMethod);
        }
    }
    // Batch522: presenter-ready pin (see above). The
    // app-scene class is plain ObjC; if it has not
    // loaded yet, keep retrying on later ticks instead
    // of latching done with the corner hook missing.
    if (!SimpleGuestOrigSetUpPresenter) {
        Class sceneClass = NSClassFromString(
            @"AppSceneViewController");
        Method setup = sceneClass
            ? class_getInstanceMethod(sceneClass,
                @selector(setUpAppPresenter)) : NULL;
        if (setup)
            SimpleGuestOrigSetUpPresenter =
                method_setImplementation(setup,
                    (IMP)SimpleGuestSetUpPresenter);
        // Batch541: scene-frame agreement (see
        // SimpleGuestUpdateSettings).
        Method update = sceneClass
            ? class_getInstanceMethod(sceneClass,
                @selector(updateSettingsWithBlock:)) : NULL;
        if (update && !SimpleGuestOrigUpdateSettings)
            SimpleGuestOrigUpdateSettings =
                method_setImplementation(update,
                    (IMP)SimpleGuestUpdateSettings);
    }
    if (!SimpleGuestOrigWillActivate) {
        Method activate = class_getInstanceMethod(decorated,
            @selector(appSceneVCWillActivateScene:));
        if (activate)
            SimpleGuestOrigWillActivate =
                method_setImplementation(activate,
                    (IMP)SimpleGuestWillActivate);
    }
    done = SimpleGuestOrigInit != NULL &&
        SimpleGuestOrigSetUpPresenter != NULL;
}
// Batch486 (user: 点隐私又失效了/移动位置来回调修): the
// tap kept dying silently. Root causes in this path: the
// first collection view found was not always the app grid,
// the footer label carrying the host unlock entry is only
// materialized near the bottom (one 0.7s retry after a
// scroll that the fixed-header clamp could undo), and the
// fired latch blocked every later attempt. Pick the
// largest grid, search the app-list subtree plus visible
// footers, and retry the scroll+search while pending.
static __weak UICollectionView *SimpleBestGrid = nil;
static UICollectionView *SimpleAppGridInWindow(UIWindow *window) {
    if (!window) return nil;
    if (SimpleBestGrid && SimpleBestGrid.window == window &&
        SimpleBestGrid.superview)
        return SimpleBestGrid;
    UIViewController *appList =
        SimpleFindAppListVC(window.rootViewController);
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(appList.view ?: window, all);
    UICollectionView *best = nil;
    CGFloat bestArea = 0;
    for (UIView *view in all) {
        if (![view isKindOfClass:UICollectionView.class]) continue;
        CGFloat area = view.bounds.size.width *
                       view.bounds.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = (UICollectionView *)view;
        }
    }
    SimpleBestGrid = best;
    return best;
}
// Batch495 (user: 隐私又改的进不去了): "section 1 exists"
// is not "unlocked". With strict hiding off the host shows
// section 1 full of LCAppSkeletonCell placeholders while
// locked, and the old materialized check treated that as
// unlocked -- the shield opened the skeletons and never
// fired authentication. The section header also carries
// the same LCAppGridLabel class as the footer but with a
// nil onTripleTap, and the footer search took the first
// label in the subtree (the header), so the unlock call
// landed on a dead label. State is now read from the
// cells themselves: 0 = no hidden section (strict hiding,
// locked), 1 = skeleton section (locked), 2 = real icon
// cells (unlocked). The unlock entry is the footer's own
// tripleTap (footer supplementary views only) or, when
// skeletons are shown, selecting one -- both are the
// host's own unlockHiddenApps paths.
static NSInteger SimpleHiddenSectionState(UIWindow *window) {
    UICollectionView *grid = SimpleAppGridInWindow(window);
    if (!grid || grid.numberOfSections < 2 ||
        [grid numberOfItemsInSection:1] <= 0)
        return 0;
    UICollectionViewCell *cell = [grid cellForItemAtIndexPath:
        [NSIndexPath indexPathForItem:0 inSection:1]];
    if (!cell)
        for (UICollectionViewCell *visible in grid.visibleCells)
            if ([grid indexPathForCell:visible].section == 1) {
                cell = visible;
                break;
            }
    if (!cell)
        // Batch505: not materialized is only "locked" if
        // we have never seen it unlocked this session;
        // the host never re-locks.
        return SimpleHostUnlockedKnown ? 2 : 1;
    NSInteger state = SimpleClassNameContains(cell.class,
               @"Skeleton") ? 1 : 2;
    if (state == 2) SimpleHostUnlockedKnown = YES;
    return state;
}
static BOOL SimpleFireFooterUnlock(UIWindow *window) {
    UIViewController *appList =
        SimpleFindAppListVC(window.rootViewController);
    if (appList &&
        [appList respondsToSelector:@selector(unlockHiddenApps)]) {
        [appList unlockHiddenApps];
        return YES;
    }
    UICollectionView *grid = SimpleAppGridInWindow(window);
    if (!grid) return NO;
    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    [candidates addObjectsFromArray:
        [grid visibleSupplementaryViewsOfKind:
            UICollectionElementKindSectionFooter]];
    if (grid.numberOfSections > 0) {
        UIView *footer = [grid
            supplementaryViewForElementKind:
                UICollectionElementKindSectionFooter
            atIndexPath:[NSIndexPath indexPathForItem:0
                inSection:grid.numberOfSections - 1]];
        if (footer && ![candidates containsObject:footer])
            [candidates addObject:footer];
    }
    for (UIView *view in candidates) {
        if (!SimpleClassNameContains(view.class,
                @"LCAppGridLabel") ||
            ![view respondsToSelector:@selector(tripleTap)])
            continue;
        view.userInteractionEnabled = YES;
        [view performSelector:@selector(tripleTap)];
        return YES;
    }
    return NO;
}
static BOOL SimpleFireSkeletonUnlock(UIWindow *window) {
    UICollectionView *grid = SimpleAppGridInWindow(window);
    if (!grid || SimpleHiddenSectionState(window) != 1)
        return NO;
    id delegate = grid.delegate;
    NSIndexPath *path =
        [NSIndexPath indexPathForItem:0 inSection:1];
    if ([delegate respondsToSelector:
            @selector(collectionView:didSelectItemAtIndexPath:)]) {
        [delegate collectionView:grid didSelectItemAtIndexPath:path];
        return YES;
    }
    return NO;
}
static NSTimeInterval SimpleUnlockLastFiredAt = 0;
static BOOL SimpleTriggerHostUnlock(void) {
    UIWindow *window = SimpleHostWindow() ?: SimpleKeyWindow();
    if (!window) return NO;
    NSInteger state = SimpleHiddenSectionState(window);
    if (state == 2) return YES;
    if ((state == 1 && SimpleFireSkeletonUnlock(window)) ||
        SimpleFireFooterUnlock(window)) {
        SimpleUnlockFired = YES;
        SimpleUnlockLastFiredAt =
            NSDate.timeIntervalSinceReferenceDate;
        return YES;
    }
    UICollectionView *collection = SimpleAppGridInWindow(window);
    if (!collection) return NO;
    // Footer not materialized: scroll it into existence and
    // keep retrying while the open is pending. A single
    // retry lost to the scroll clamp / slow layout and the
    // tap looked dead.
    CGFloat maxY = collection.contentSize.height -
                   collection.bounds.size.height +
                   collection.adjustedContentInset.bottom;
    if (maxY > -collection.adjustedContentInset.top)
        [collection setContentOffset:
            CGPointMake(collection.contentOffset.x,
                MAX(maxY, -collection.adjustedContentInset.top))
            animated:YES];
    for (NSNumber *delay in @[@0.35, @0.8, @1.4, @2.2]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
            if (SimpleUnlockFired || !SimplePrivacyPendingOpen)
                return;
            UIWindow *host = SimpleHostWindow() ?:
                SimpleKeyWindow();
            if (!host ||
                SimpleHiddenSectionState(host) == 2) return;
            if (SimpleFireSkeletonUnlock(host) ||
                SimpleFireFooterUnlock(host)) {
                SimpleUnlockFired = YES;
                SimpleUnlockLastFiredAt =
                    NSDate.timeIntervalSinceReferenceDate;
            }
        });
    }
    return YES;
}


static NSMutableDictionary *SimpleCustomLoad(void);
static void SimpleOpenCategoryManage(void);
static void SimpleRefreshCategoryUI(void);
static NSMutableArray<NSMutableDictionary *> *SimpleCategories = nil;
static NSMutableSet<NSString *> *SimpleDeletedKeys = nil;
static NSString *SimpleSelectedCategoryID = nil; // nil/empty = no filter
static NSString *SimpleCategoryPlistPath(void) {
    return [SimpleSupportDir()
        stringByAppendingPathComponent:@"categories.plist"];
}
// Perf: plist saves serialize a snapshot on the main
// thread (small) and write it on a serial utility queue,
// coalescing repeats per path; in-memory state is the
// source of truth for the session, order per path kept.
static void SimpleWritePlistAsync(NSDictionary *plist,
                                  NSString *path) {
    if (!plist || !path.length) return;
    NSData *data = [NSPropertyListSerialization
        dataWithPropertyList:plist
        format:NSPropertyListBinaryFormat_v1_0
        options:0 error:nil];
    if (!data) {
        [plist writeToFile:path atomically:YES];
        return;
    }
    static NSMutableDictionary<NSString *, NSData *> *pending;
    static NSMutableSet<NSString *> *writing;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pending = [NSMutableDictionary dictionary];
        writing = [NSMutableSet set];
        queue = dispatch_queue_create("simple.plist-write",
            DISPATCH_QUEUE_SERIAL);
    });
    @synchronized (pending) {
        pending[path] = data;
        if ([writing containsObject:path]) return;
        [writing addObject:path];
    }
    dispatch_async(queue, ^{
        for (;;) {
            NSData *next = nil;
            @synchronized (pending) {
                next = pending[path];
                [pending removeObjectForKey:path];
                if (!next) [writing removeObject:path];
            }
            if (!next) break;
            [next writeToFile:path atomically:YES];
        }
    });
}
static NSMutableArray<NSMutableDictionary *> *SimpleCategoryLoad(void) {
    if (SimpleCategories) return SimpleCategories;
    SimpleCategories = [NSMutableArray array];
    NSString *path = SimpleCategoryPlistPath();
    NSDictionary *raw = [NSDictionary dictionaryWithContentsOfFile:path];
    if (!raw) {
        for (NSString *name in @[@"社交", @"游戏", @"工具",
                                 @"影音", @"常用"]) {
            NSString *cid = NSUUID.UUID.UUIDString;
            [SimpleCategories addObject:[@{
                @"id": cid,
                @"name": name,
                @"apps": [NSMutableArray array]} mutableCopy]];
            if ([name isEqualToString:@"常用"])
                SimpleSelectedCategoryID = cid;
        }
        if (!SimpleSelectedCategoryID)
            SimpleSelectedCategoryID = @"";
        return SimpleCategories;
    }
    for (id entry in raw[@"categories"] ?: @[]) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *cid = entry[@"id"], *name = entry[@"name"];
        if (![cid isKindOfClass:NSString.class] || !cid.length ||
            ![name isKindOfClass:NSString.class] || !name.length)
            continue;
        NSMutableArray *apps = [NSMutableArray array];
        for (id key in entry[@"apps"] ?: @[])
            if ([key isKindOfClass:NSString.class] && [key length] &&
                [key containsString:@"|"])
                [apps addObject:key];
        [SimpleCategories addObject:[@{
            @"id": cid, @"name": name, @"apps": apps} mutableCopy]];
    }
    SimpleSelectedCategoryID = @"";
    for (NSMutableDictionary *cat in SimpleCategories)
        if ([cat[@"name"] isEqualToString:@"常用"]) {
            SimpleSelectedCategoryID = cat[@"id"];
            break;
        }
    return SimpleCategories;
}
static void SimpleCategorySave(void) {
    SimpleCategoryLoad();
    SimpleCategoryGeneration++;
    SimpleWritePlistAsync(
        @{@"categories": [SimpleCategories copy],
          @"selected": SimpleSelectedCategoryID ?: @""},
        SimpleCategoryPlistPath());
}
static NSMutableDictionary *SimpleCategoryByID(NSString *cid) {
    if (!cid.length) return nil;
    for (NSMutableDictionary *cat in SimpleCategoryLoad())
        if ([cat[@"id"] isEqualToString:cid]) return cat;
    return nil;
}
static NSMutableDictionary *SimpleSelectedCategory(void) {
    SimpleCategoryLoad();
    return SimpleCategoryByID(SimpleSelectedCategoryID);
}
static NSString *SimpleCategorySignature(void) {
    SimpleCategoryLoad();
    NSMutableString *sig = [NSMutableString string];
    for (NSDictionary *cat in SimpleCategoryLoad())
        [sig appendFormat:@"%@=%@;", cat[@"id"], cat[@"name"]];
    return sig;
}
static NSString *SimpleModelKey(id model, NSString **displayName) {
    NSString *bundle = nil, *relative = nil, *display = nil;
    @try {
        id info = [model valueForKey:@"appInfo"];
        if (info) {
            id v = [info valueForKey:@"relativeBundlePath"];
            if ([v isKindOfClass:NSString.class]) relative = v;
            if ([info respondsToSelector:
                    @selector(bundleIdentifier)]) {
                v = ((id (*)(id, SEL))objc_msgSend)(
                    info, @selector(bundleIdentifier));
                if ([v isKindOfClass:NSString.class]) bundle = v;
            }
            if ([info respondsToSelector:@selector(displayName)]) {
                v = ((id (*)(id, SEL))objc_msgSend)(
                    info, @selector(displayName));
                if ([v isKindOfClass:NSString.class]) display = v;
            }
        }
        if (!bundle.length) {
            id v = [model valueForKey:@"bundleIdentifier"];
            if ([v isKindOfClass:NSString.class]) bundle = v;
        }
        if (!display.length) {
            id v = [model valueForKey:@"displayName"];
            if ([v isKindOfClass:NSString.class]) display = v;
        }
    } @catch (NSException *e) {}
    if (displayName) *displayName = display;
    if (bundle.length)
        return [NSString stringWithFormat:@"%@|%@",
                bundle, relative ?: @""];
    return nil;
}
static BOOL SimpleKeyInCategory(NSDictionary *cat, NSString *key,
                                NSString *displayName) {
    (void)displayName;
    if (!key.length || ![key containsString:@"|"]) return NO;
    // Perf: membership set cached per category generation
    // (prepareLayout tested every item against the array).
    static NSMutableDictionary<NSString *, NSSet<NSString *> *> *sets;
    static NSUInteger setsGeneration = NSUIntegerMax;
    if (setsGeneration != SimpleCategoryGeneration) {
        setsGeneration = SimpleCategoryGeneration;
        sets = [NSMutableDictionary dictionary];
    }
    NSString *cid = cat[@"id"];
    NSSet<NSString *> *set = cid ? sets[cid] : nil;
    if (!set) {
        set = [NSSet setWithArray:cat[@"apps"] ?: @[]];
        if (cid) sets[cid] = set;
    }
    return [set containsObject:key];
}
// Batch483: one app, one category. The category picker
// labels apps already taken by another category with
// 已在「name」 instead of silently offering them again in
// the next category; picking such an app moves it here
// (removing it from the other categories) rather than
// duplicating it, so membership never gets tangled.
static NSArray<NSString *> *SimpleOtherCategoryNames(
        NSString *categoryID, NSString *key) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSDictionary *cat in SimpleCategoryLoad()) {
        if ([cat[@"id"] isEqualToString:categoryID ?: @""])
            continue;
        if ([cat[@"name"] isKindOfClass:NSString.class] &&
            SimpleKeyInCategory(cat, key, nil))
            [names addObject:cat[@"name"]];
    }
    return names;
}
static void SimpleRemoveKeyFromOtherCategories(
        NSString *categoryID, NSString *key) {
    if (!key.length) return;
    for (NSMutableDictionary *cat in SimpleCategoryLoad()) {
        if ([cat[@"id"] isEqualToString:categoryID ?: @""])
            continue;
        [cat[@"apps"] removeObject:key];
    }
}
static NSInteger SimpleGridColumns(void);
// Batch484 (user: 添加一个两列的显示方案/应用一行两列/
// 同影桌面/编辑桌面选显示方案): persisted display scheme.
// NO = host column count, YES = one row two columns with
// the Ying desktop metrics (icon 64, label 12, row 100).
static BOOL SimpleTwoColumnDisplay(void) {
    if (SimpleTwoColumnCached < 0)
        SimpleTwoColumnCached =
            [NSUserDefaults.standardUserDefaults
                boolForKey:@"SimpleTwoColumnDisplay"] ? 1 : 0;
    return SimpleTwoColumnCached == 1;
}
static void SimpleSetTwoColumnDisplay(BOOL twoColumn);
static void SimpleApplyToolbar(UIWindow *window);
// Batch544: first-frame style application (defined with
// the app-list lifecycle hooks near the constructor).
static void SimpleApplyFirstFrameStyle(
    UIViewController *appList);
static void SimpleInstallAppListFirstFrameHook(void);
static NSMutableDictionary<NSString *, NSString *>
    *SimpleCapturedDisplayByKey = nil;
static NSTimeInterval SimpleGridOrderCheckedAt[2] = {0, 0};
static NSSet<NSString *> *SimpleGridOrderKeySets[2];
static void SimpleGridOrderCacheInvalidate(void) {
    SimpleGridOrderCheckedAt[0] = 0;
    SimpleGridOrderCheckedAt[1] = 0;
}
static NSArray<NSString *> *SimpleGridOrderKeys(BOOL hidden) {
    static NSArray<NSString *> *cached[2];
    static NSArray<NSString *> *cachedRaw[2];
    // Perf: per-cell callers re-read defaults and compared
    // the whole order array every time (O(N^2) per pass).
    // Re-check at most 4x/s; explicit invalidation on
    // edit-exit / category / uninstall keeps those timely,
    // and cell identity also validates the label text.
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (cached[hidden] &&
        now - SimpleGridOrderCheckedAt[hidden] < 0.25)
        return cached[hidden];
    SimpleGridOrderCheckedAt[hidden] = now;
    NSString *defaultsKey = hidden
        ? @"LCHiddenAppGridOrder" : @"LCAppGridOrder";
    NSArray *raw = nil;
    NSUserDefaults *suite = SimpleSharedSuite();
    if (suite)
        raw = [suite stringArrayForKey:defaultsKey];
    if (!raw.count)
        raw = [NSUserDefaults.standardUserDefaults
            stringArrayForKey:defaultsKey];
    raw = raw ?: @[];
    if (cached[hidden] && [cachedRaw[hidden] isEqualToArray:raw])
        return cached[hidden];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (id entry in raw) {
        if (![entry isKindOfClass:NSString.class]) continue;
        NSRange colon = [entry rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        [keys addObject:[NSString stringWithFormat:@"%@|%@",
            [entry substringToIndex:colon.location],
            [entry substringFromIndex:colon.location + 1]]];
    }
    cachedRaw[hidden] = [raw copy];
    cached[hidden] = [keys copy];
    SimpleGridOrderKeySets[hidden] =
        [NSSet setWithArray:cached[hidden]];
    SimpleGridOrderGeneration++;
    SimpleInvalidateModelCache();
    return cached[hidden];
}
static void SimpleCaptureIdentity(NSString *key, NSString *display) {
    if (!key.length || ![key containsString:@"|"] || !display.length) return;
    if (!SimpleCapturedDisplayByKey)
        SimpleCapturedDisplayByKey = [NSMutableDictionary dictionary];
    if (SimpleCapturedDisplayByKey.count > 1024 &&
        !SimpleCapturedDisplayByKey[key])
        [SimpleCapturedDisplayByKey removeAllObjects];
    SimpleCapturedDisplayByKey[key] = display;
}
static void SimpleIdentityForItem(NSInteger item, NSInteger total,
                                  NSString **keyOut,
                                  NSString **displayOut) {
    NSString *key = nil, *display = nil;
    NSArray<NSString *> *order = SimpleGridOrderKeys(NO);
    if (total > 0 && (NSInteger)order.count == total &&
        item >= 0 && item < total)
        key = order[item];
    if (!key.length) {
        NSArray<NSString *> *filtered =
            SimpleFilteredGridOrderKeys(NO);
        if (total > 0 && (NSInteger)filtered.count == total &&
            item >= 0 && item < total)
            key = filtered[item];
    }
    if (key.length) display = SimpleCapturedDisplayByKey[key];
    if (keyOut) *keyOut = key;
    if (displayOut) *displayOut = display;
}
static NSString *SimpleGridOrderKeyForCell(
        UICollectionViewCell *cell, UICollectionView *collection) {
    if (!cell) return nil;
    if (!collection) {
        for (UIView *v = cell.superview; v; v = v.superview)
            if ([v isKindOfClass:UICollectionView.class]) {
                collection = (UICollectionView *)v; break;
            }
    }
    NSIndexPath *indexPath = collection
        ? [collection indexPathForCell:cell] : nil;
    if (!indexPath || indexPath.section < 0 || indexPath.section > 1)
        return nil;
    NSInteger total =
        [collection numberOfItemsInSection:indexPath.section];
    NSArray<NSString *> *order =
        SimpleGridOrderKeys(indexPath.section == 1);
    if (total > 0 && (NSInteger)order.count == total &&
        indexPath.item >= 0 && indexPath.item < total)
        return order[indexPath.item];
    // Batch518: the persisted order can carry stale
    // entries (uninstalled apps), so its count rarely
    // equals the section count on first entry and
    // identity failed until a later pass. Filter the
    // order to apps the official model list still
    // has; that filtered order is the display order.
    NSArray<NSString *> *filtered =
        SimpleFilteredGridOrderKeys(indexPath.section == 1);
    if (total > 0 && (NSInteger)filtered.count == total &&
        indexPath.item >= 0 && indexPath.item < total)
        return filtered[indexPath.item];
    return nil;
}
static void SimpleSelectCategory(NSString *cid) {
    SimpleCategoryLoad();
    if (cid.length && !SimpleCategoryByID(cid)) cid = @"";
    if (cid.length &&
        [(SimpleSelectedCategoryID ?: @"") isEqualToString:cid])
        cid = @"";
    if ([(SimpleSelectedCategoryID ?: @"") isEqualToString:cid ?: @""])
        return;
    SimpleSelectedCategoryID = [cid copy] ?: @"";
    SimpleGridOrderGeneration++;
    SimpleGridOrderCacheInvalidate();
    SimpleCategorySave();
    SimpleRefreshCategoryUI();
}

@interface SimpleAppHeaderView : UIView
- (void)simpleRefresh;
@end
@implementation SimpleAppHeaderView {
    UILabel *_title;
    UILabel *_suffix;
    UIView *_categoryCapsule;
    UIScrollView *_categoryScroll;
    UIButton *_allCategoryButton;
    UIButton *_editCategoryButton;
    NSString *_categorySignature;
    NSUInteger _categoryGeneration;
    NSString *_refreshSelectedID;
    NSString *_refreshCountText;
    NSInteger _refreshDark;
    CGFloat _titleMeasuredWidth;
    CGFloat _titleMeasuredFontSize;
    CGFloat _suffixMeasuredWidth;
    NSString *_suffixMeasuredText;
    CGFloat _suffixMeasuredFontSize;
    CGFloat _pillLayoutCapsuleW;
    CGFloat _pillLayoutFontSize;
    NSString *_pillLayoutSignature;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = YES;
        self.backgroundColor = UIColor.clearColor;
        _title = [UILabel new];
        _title.text = @"APP";
        _title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleLargeTitle]
            scaledFontForFont:[UIFont systemFontOfSize:34 weight:UIFontWeightBold]];
        _title.adjustsFontForContentSizeCategory = YES;
        _title.textColor = UIColor.labelColor;
        [self addSubview:_title];
        UIFont *smallFont =
            [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _suffix = [UILabel new];
        _suffix.font = smallFont;
        _suffix.adjustsFontForContentSizeCategory = YES;
        _suffix.textColor = UIColor.labelColor;
        _suffix.numberOfLines = 1;
        _suffix.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_suffix];
        _categoryCapsule = [UIView new];
        _categoryCapsule.backgroundColor = UIColor.clearColor;
        _categoryCapsule.layer.cornerRadius = 16;
        _categoryCapsule.layer.cornerCurve =
            kCACornerCurveContinuous;
        _categoryCapsule.layer.borderWidth = 0.5;
        _categoryCapsule.layer.borderColor = UIColor.clearColor.CGColor;
        _categoryCapsule.clipsToBounds = YES;
        [self addSubview:_categoryCapsule];
        _categoryScroll = [UIScrollView new];
        _categoryScroll.backgroundColor = UIColor.clearColor;
        _categoryScroll.showsHorizontalScrollIndicator = NO;
        _categoryScroll.showsVerticalScrollIndicator = NO;
        _categoryScroll.alwaysBounceHorizontal = YES;
        _categoryScroll.delaysContentTouches = NO;
        [_categoryCapsule addSubview:_categoryScroll];
        _editCategoryButton =
            [UIButton buttonWithType:UIButtonTypeSystem];
        UIImage *editIcon = [UIImage
            systemImageNamed:@"slider.horizontal.3"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:15
                weight:UIImageSymbolWeightMedium]];
        [_editCategoryButton setImage:editIcon
            forState:UIControlStateNormal];
        _editCategoryButton.tintColor = UIColor.labelColor;
        _editCategoryButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        _editCategoryButton.accessibilityLabel = @"编辑分类";
        _editCategoryButton.layer.cornerRadius = 16;
        _editCategoryButton.layer.cornerCurve =
            kCACornerCurveContinuous;
        _refreshDark = -1;
        _categoryGeneration = NSUIntegerMax;
        _pillLayoutCapsuleW = -1;
        [_editCategoryButton addAction:[UIAction
            actionWithHandler:^(__kindof UIAction *action) {
                SimpleOpenCategoryManage();
            }] forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_editCategoryButton];
    }
    return self;
}
- (BOOL)simpleCategoryDark {
    // Batch496: the fixed group follows the wallpaper
    // band behind it (top), separately from the cards
    // below; no wallpaper falls back to the trait style.
    if (SimpleWallpaperBandsValid)
        return SimpleWallpaperTopDark;
    return self.traitCollection.userInterfaceStyle ==
        UIUserInterfaceStyleDark;
}
- (UIColor *)simpleCategoryBackground {
    return UIColor.clearColor;
}
- (UIColor *)simpleCategoryBorder {
    return UIColor.clearColor;
}
- (UIColor *)simpleCategoryText {
    return [self simpleCategoryDark] ? UIColor.whiteColor
                                     : UIColor.blackColor;
}
- (UIColor *)simpleCategorySelectedBackground {
    static UIColor *darkBg, *lightBg;
    if (!darkBg) {
        darkBg = [UIColor.whiteColor colorWithAlphaComponent:0.28];
        lightBg = [UIColor.blackColor colorWithAlphaComponent:0.14];
    }
    return [self simpleCategoryDark] ? darkBg : lightBg;
}
- (UIColor *)simpleCategorySelectedText {
    return [self simpleCategoryText];
}
- (void)simpleApplyCategoryColors {
    UIColor *bg = [self simpleCategoryBackground];
    UIColor *border = [self simpleCategoryBorder];
    UIColor *text = [self simpleCategoryText];
    UIColor *selBg = [self simpleCategorySelectedBackground];
    UIColor *selText = [self simpleCategorySelectedText];
    if (![_title.textColor isEqual:text])
        _title.textColor = text;
    if (![_suffix.textColor isEqual:text])
        _suffix.textColor = text;
    if (_categoryCapsule.backgroundColor != bg)
        _categoryCapsule.backgroundColor = bg;
    if (_categoryCapsule.layer.borderColor != border.CGColor)
        _categoryCapsule.layer.borderColor = border.CGColor;
    if (_editCategoryButton.backgroundColor != bg)
        _editCategoryButton.backgroundColor = bg;
    if (_editCategoryButton.tintColor != text)
        _editCategoryButton.tintColor = text;
    if (_editCategoryButton.layer.borderWidth != 0.5)
        _editCategoryButton.layer.borderWidth = 0.5;
    if (_editCategoryButton.layer.borderColor != border.CGColor)
        _editCategoryButton.layer.borderColor = border.CGColor;
    NSString *selectedID = SimpleSelectedCategoryID ?: @"";
    if (_allCategoryButton) {
        BOOL selected = !selectedID.length;
        if (_allCategoryButton.backgroundColor != UIColor.clearColor)
            _allCategoryButton.backgroundColor = UIColor.clearColor;
        if (_allCategoryButton.tintColor != text)
            _allCategoryButton.tintColor = text;
        if (_allCategoryButton.layer.borderWidth != 0)
            _allCategoryButton.layer.borderWidth = 0;
        NSInteger state = selected ? 1 : 0;
        if (_allCategoryButton.tag != state) {
            _allCategoryButton.tag = state;
            UIImage *icon = [UIImage
                systemImageNamed:selected ? @"house.fill" : @"house"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:17
                    weight:UIImageSymbolWeightMedium]];
            [_allCategoryButton setImage:icon
                forState:UIControlStateNormal];
        }
    }
    for (UIView *sub in _categoryScroll.subviews) {
        if (![sub isKindOfClass:UIButton.class]) continue;
        UIButton *pill = (UIButton *)sub;
        BOOL selected = selectedID.length &&
            [pill.accessibilityIdentifier isEqualToString:selectedID];
        UIColor *wantBg = selected ? selBg : UIColor.clearColor;
        if (pill.backgroundColor != wantBg)
            pill.backgroundColor = wantBg;
        UIColor *wantText = selected ? selText : text;
        if ([pill titleColorForState:UIControlStateNormal] != wantText)
            [pill setTitleColor:wantText
                       forState:UIControlStateNormal];
    }
}
- (UIButton *)simpleCategoryPill:(NSString *)title
                        selected:(BOOL)selected
                         handler:(void (^)(void))handler {
    UIButton *pill = [UIButton buttonWithType:UIButtonTypeSystem];
    [pill setTitle:title forState:UIControlStateNormal];
    (void)selected;
    static UIFont *pillFont;
    static NSString *pillFontCategory;
    NSString *contentCategory =
        UIApplication.sharedApplication.preferredContentSizeCategory;
    if (!pillFont ||
        ![pillFontCategory isEqualToString:contentCategory]) {
        pillFontCategory = [contentCategory copy];
        pillFont = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
            scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightMedium]];
    }
    pill.titleLabel.font = pillFont;
    pill.titleLabel.adjustsFontForContentSizeCategory = YES;
    pill.layer.cornerRadius = 16;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    [pill addAction:[UIAction
        actionWithHandler:^(__kindof UIAction *action) {
            if (handler) handler();
        }] forControlEvents:UIControlEventTouchUpInside];
    return pill;
}
- (UIButton *)simpleCategoryCircleIcon:(NSString *)symbol
                              selected:(BOOL)selected
                                 label:(NSString *)label
                               handler:(void (^)(void))handler {
    UIButton *button =
        [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *icon = [UIImage systemImageNamed:
        selected ? @"house.fill" : symbol
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:17
            weight:UIImageSymbolWeightMedium]];
    [button setImage:icon forState:UIControlStateNormal];
    button.accessibilityLabel = label;
    button.backgroundColor = UIColor.clearColor;
    button.tag = selected ? 1 : 0;
    [button addAction:[UIAction
        actionWithHandler:^(__kindof UIAction *action) {
            if (handler) handler();
        }] forControlEvents:UIControlEventTouchUpInside];
    return button;
}
- (void)simpleRebuildCategoriesIfNeeded {
    // Perf: generation gate first; the signature string is
    // built only when categories actually changed.
    if (_categoryGeneration == SimpleCategoryGeneration &&
        _categorySignature)
        return;
    _categoryGeneration = SimpleCategoryGeneration;
    NSString *sig = SimpleCategorySignature();
    if ([sig isEqualToString:_categorySignature]) return;
    _categorySignature = [sig copy];
    _pillLayoutCapsuleW = -1;
    CGFloat savedOffsetX = _categoryScroll.contentOffset.x;
    for (UIView *sub in [_categoryScroll.subviews copy])
        [sub removeFromSuperview];
    CGFloat x = 4;
    NSString *selectedID = SimpleSelectedCategoryID ?: @"";
    [_allCategoryButton removeFromSuperview];
    _allCategoryButton = [self
        simpleCategoryCircleIcon:@"house"
        selected:!selectedID.length
        label:@"全部"
        handler:^{ SimpleSelectCategory(@""); }];
    [self addSubview:_allCategoryButton];
    NSMutableArray<NSArray *> *items = [NSMutableArray array];
    for (NSDictionary *cat in SimpleCategoryLoad())
        if ([cat[@"name"] isKindOfClass:NSString.class] &&
            [cat[@"id"] isKindOfClass:NSString.class])
            [items addObject:@[cat[@"name"], cat[@"id"]]];
    for (NSArray *item in items) {
        NSString *name = item[0], *cid = item[1];
        UIButton *pill = [self simpleCategoryPill:name
            selected:[selectedID isEqualToString:cid]
            handler:^{ SimpleSelectCategory(cid); }];
        pill.accessibilityIdentifier = cid;
        CGFloat textW = [name sizeWithAttributes:
            @{NSFontAttributeName: pill.titleLabel.font}].width;
        CGFloat pillW = ceil(textW) + 28;
        pill.frame = CGRectMake(x, 0, pillW, 32);
        [_categoryScroll addSubview:pill];
        x += pillW + 4;
    }
    _categoryScroll.contentSize =
        CGSizeMake(MAX(0, x), 32);
    CGFloat maxOffset = MAX(0, _categoryScroll.contentSize.width -
        _categoryScroll.bounds.size.width);
    _categoryScroll.contentOffset =
        CGPointMake(MIN(MAX(savedOffsetX, 0), maxOffset), 0);
    [self setNeedsLayout];
}
- (void)simpleLayoutCategoryPills {
    CGFloat capsuleW = _categoryCapsule.bounds.size.width;
    if (capsuleW <= 0) return;
    CGFloat pillFontSize = _categoryScroll.subviews.firstObject ?
        ((UIButton *)_categoryScroll.subviews.firstObject)
            .titleLabel.font.pointSize : 0;
    if (fabs(capsuleW - _pillLayoutCapsuleW) < 0.01 &&
        fabs(pillFontSize - _pillLayoutFontSize) < 0.01 &&
        [_pillLayoutSignature isEqualToString:
            _categorySignature ?: @""])
        return;
    _pillLayoutCapsuleW = capsuleW;
    _pillLayoutFontSize = pillFontSize;
    _pillLayoutSignature = [_categorySignature copy];
    CGFloat savedOffsetX = _categoryScroll.contentOffset.x;
    NSMutableArray<UIButton *> *pills = [NSMutableArray array];
    for (UIView *sub in _categoryScroll.subviews)
        if ([sub isKindOfClass:UIButton.class])
            [pills addObject:(UIButton *)sub];
    const CGFloat inset = 6, gap = 10;
    CGFloat x = inset;
    for (UIButton *pill in pills) {
        NSString *title =
            [pill titleForState:UIControlStateNormal] ?: @"";
        CGFloat textW = [title sizeWithAttributes:
            @{NSFontAttributeName: pill.titleLabel.font}].width;
        CGFloat pillW = ceil(textW) + 28;
        CGRect frame = CGRectMake(x, 0, pillW, 32);
        if (!CGRectEqualToRect(pill.frame, frame)) pill.frame = frame;
        x += pillW + gap;
    }
    _categoryScroll.alwaysBounceHorizontal = YES;
    CGFloat contentW = pills.count ? x - gap + inset : capsuleW;
    CGSize contentSize = CGSizeMake(contentW, 32);
    if (!CGSizeEqualToSize(_categoryScroll.contentSize, contentSize))
        _categoryScroll.contentSize = contentSize;
    CGFloat maxOffset = MAX(0, contentW - capsuleW);
    CGFloat clamped = MIN(MAX(savedOffsetX, 0), maxOffset);
    if (fabs(_categoryScroll.contentOffset.x - clamped) > 0.5)
        _categoryScroll.contentOffset = CGPointMake(clamped, 0);
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    // Batch492 (user: 所有无法点击): the empty category
    // scroll area swallowed taps too; only the pills and
    // buttons themselves take touches, everything else
    // passes through to the grid underneath.
    if (hit == self || hit == _categoryCapsule ||
        hit == _categoryScroll) return nil;
    return hit;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous.userInterfaceStyle !=
            self.traitCollection.userInterfaceStyle) {
        _refreshDark = -1;
        [self simpleApplyCategoryColors];
    }
}
- (void)simpleRefresh {
    // Perf: called from the scroll channel; rebuild/colour
    // work runs only when an input actually changed.
    NSString *selectedID = SimpleSelectedCategoryID ?: @"";
    NSInteger dark = [self simpleCategoryDark] ? 1 : 0;
    if (_categoryGeneration == SimpleCategoryGeneration &&
        _categorySignature &&
        [_refreshSelectedID isEqualToString:selectedID] &&
        _refreshDark == dark &&
        ((_refreshCountText == SimpleAppHeaderCountText) ||
         [_refreshCountText isEqualToString:
             SimpleAppHeaderCountText])) {
        if (![_suffix.text isEqualToString:SimpleAppHeaderCountText]) {
            _suffix.text = SimpleAppHeaderCountText;
            [self setNeedsLayout];
        }
        return;
    }
    _refreshSelectedID = [selectedID copy];
    _refreshDark = dark;
    _refreshCountText = [SimpleAppHeaderCountText copy];
    [self simpleRebuildCategoriesIfNeeded];
    [self simpleApplyCategoryColors];
    if (![_suffix.text isEqualToString:SimpleAppHeaderCountText]) {
        _suffix.text = SimpleAppHeaderCountText;
        [self setNeedsLayout];
    }
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (![_suffix.text isEqualToString:SimpleAppHeaderCountText])
        _suffix.text = SimpleAppHeaderCountText;
    [self simpleRebuildCategoriesIfNeeded];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    if (fabs(_title.font.pointSize - _titleMeasuredFontSize) > 0.01) {
        _titleMeasuredFontSize = _title.font.pointSize;
        _titleMeasuredWidth = [_title.text sizeWithAttributes:
            @{NSFontAttributeName: _title.font}].width;
    }
    CGFloat titleW = _titleMeasuredWidth;
    CGFloat titleH = _title.font.lineHeight;
    CGFloat categoryY = h - 44;
    CGFloat titleY = MAX(0, categoryY - 6 - titleH);
    CGRect titleFrame = CGRectMake(0, titleY, titleW, titleH);
    if (!CGRectEqualToRect(_title.frame, titleFrame))
        _title.frame = titleFrame;
    CGFloat x = titleW + 8;
    CGFloat suffixW = 0;
    if (_suffix.text.length) {
        if (![_suffixMeasuredText isEqualToString:_suffix.text] ||
            fabs(_suffix.font.pointSize -
                 _suffixMeasuredFontSize) > 0.01) {
            _suffixMeasuredText = [_suffix.text copy];
            _suffixMeasuredFontSize = _suffix.font.pointSize;
            _suffixMeasuredWidth = [_suffix.text sizeWithAttributes:
                @{NSFontAttributeName: _suffix.font}].width;
        }
        suffixW = _suffixMeasuredWidth;
    }
    suffixW = MIN(suffixW, MAX(0, w - x));
    CGFloat baseline = titleY + _title.font.ascender;
    CGRect suffixFrame = CGRectMake(x,
        baseline - _suffix.font.ascender,
        suffixW, _suffix.font.lineHeight);
    if (!CGRectEqualToRect(_suffix.frame, suffixFrame))
        _suffix.frame = suffixFrame;
    if (_suffix.hidden != (suffixW <= 0))
        _suffix.hidden = suffixW <= 0;
    CGFloat rowY = categoryY + 2;
    CGRect allFrame = CGRectMake(0, rowY, 32, 32);
    if (!CGRectEqualToRect(_allCategoryButton.frame, allFrame))
        _allCategoryButton.frame = allFrame;
    CGRect editFrame = CGRectMake(MAX(0, w - 32), rowY, 32, 32);
    if (!CGRectEqualToRect(_editCategoryButton.frame, editFrame))
        _editCategoryButton.frame = editFrame;
    CGRect capsuleFrame = CGRectMake(42, rowY,
        MAX(0, w - 84), 32);
    if (!CGRectEqualToRect(_categoryCapsule.frame, capsuleFrame))
        _categoryCapsule.frame = capsuleFrame;
    if (!CGRectEqualToRect(_categoryScroll.frame,
            _categoryCapsule.bounds))
        _categoryScroll.frame = _categoryCapsule.bounds;
    [self simpleLayoutCategoryPills];
    [self simpleRefresh];
}
@end

@interface SimpleDividerView : UIView
@end
@implementation SimpleDividerView {
    UIView *_leftLine;
    UIView *_rightLine;
    UILabel *_label;
    CGFloat _labelMeasuredWidth;
    CGFloat _labelMeasuredFontSize;
    NSInteger _appliedBand;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        _leftLine = [UIView new];
        _rightLine = [UIView new];
        _label = [UILabel new];
        _label.text = @"App";
        _label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
            scaledFontForFont:[UIFont systemFontOfSize:13 weight:UIFontWeightMedium]];
        _label.adjustsFontForContentSizeCategory = YES;
        _label.textAlignment = NSTextAlignmentCenter;
        _appliedBand = -1;
        [self addSubview:_leftLine];
        [self addSubview:_rightLine];
        [self addSubview:_label];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    // Batch496/506: divider sits in the below band and
    // follows that one band, like every below card.
    // Perf: colours/measure cached; frames written only
    // on change.
    NSInteger band = !SimpleWallpaperBandsValid ? 0
        : (SimpleWallpaperBelowDark ? 2 : 1);
    if (band != _appliedBand) {
        _appliedBand = band;
        static UIColor *labelDark, *labelLight, *lineDark, *lineLight;
        if (!labelDark) {
            labelDark = [UIColor.whiteColor colorWithAlphaComponent:0.75];
            labelLight = [UIColor.blackColor colorWithAlphaComponent:0.75];
            lineDark = [UIColor.whiteColor colorWithAlphaComponent:0.35];
            lineLight = [UIColor.blackColor colorWithAlphaComponent:0.35];
        }
        UIColor *labelColor = band == 0
            ? UIColor.secondaryLabelColor
            : (band == 2 ? labelDark : labelLight);
        UIColor *lineColor = band == 0
            ? UIColor.separatorColor
            : (band == 2 ? lineDark : lineLight);
        if (_label.textColor != labelColor)
            _label.textColor = labelColor;
        if (_leftLine.backgroundColor != lineColor)
            _leftLine.backgroundColor = lineColor;
        if (_rightLine.backgroundColor != lineColor)
            _rightLine.backgroundColor = lineColor;
    }
    if (fabs(_label.font.pointSize - _labelMeasuredFontSize) > 0.01) {
        _labelMeasuredFontSize = _label.font.pointSize;
        _labelMeasuredWidth =
            ceil([_label sizeThatFits:CGSizeMake(w, h)].width) + 16;
    }
    CGFloat labelW = _labelMeasuredWidth;
    CGFloat labelX = (w - labelW) / 2;
    CGRect labelFrame = CGRectMake(labelX, 0, labelW, h);
    if (!CGRectEqualToRect(_label.frame, labelFrame))
        _label.frame = labelFrame;
    CGFloat lineY = (h - 1) / 2;
    CGRect leftFrame = CGRectMake(0, lineY, MAX(0, labelX), 1);
    if (!CGRectEqualToRect(_leftLine.frame, leftFrame))
        _leftLine.frame = leftFrame;
    CGRect rightFrame = CGRectMake(labelX + labelW, lineY,
        MAX(0, w - labelX - labelW), 1);
    if (!CGRectEqualToRect(_rightLine.frame, rightFrame))
        _rightLine.frame = rightFrame;
}
@end

// Batch490 (user: 横线慢下面往上移修): the App divider
// was positioned only by the tick/header pass, after the
// layout pass had already shifted the sections -- the
// line popped in late and the content below it jumped.
// Sync the divider inside prepareLayout itself, in the
// same pass that moves the cells, with actions disabled
// so it never animates in from its old frame.
static void SimpleSyncAppDivider(UICollectionView *grid,
                                 CGRect frame) {
    if (!grid) return;
    if (CGRectIsEmpty(frame)) {
        if (!SimpleAppDividerView || SimpleAppDividerView.hidden)
            return;
    } else if (SimpleAppDividerView &&
        SimpleAppDividerView.superview == grid &&
        CGRectEqualToRect(SimpleAppDividerView.frame, frame) &&
        !SimpleAppDividerView.hidden) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (CGRectIsEmpty(frame)) {
        SimpleAppDividerView.hidden = YES;
    } else {
        if (!SimpleAppDividerView)
            SimpleAppDividerView =
                [[SimpleDividerView alloc] initWithFrame:CGRectZero];
        if (SimpleAppDividerView.superview != grid)
            [grid addSubview:SimpleAppDividerView];
        if (!CGRectEqualToRect(SimpleAppDividerView.frame, frame))
            SimpleAppDividerView.frame = frame;
        if (SimpleAppDividerView.hidden)
            SimpleAppDividerView.hidden = NO;
    }
    [CATransaction commit];
}

@interface SimpleSwappedGridLayout : UICollectionViewCompositionalLayout
@property (nonatomic) CGFloat simpleDySection0;
@property (nonatomic) CGFloat simpleDySection1;
@property (nonatomic) BOOL simpleSwapActive;
@property (nonatomic) BOOL simpleHideSection1;
@property (nonatomic) CGFloat simpleFooterDy;
@property (nonatomic) CGFloat simpleVisibleHeight;
@property (nonatomic) CGRect simpleHeaderFrame;
@property (nonatomic) CGRect simpleDividerFrame;
@property (nonatomic) CGFloat simpleHeaderStickOffset;
@property (nonatomic, strong) NSDictionary<NSIndexPath *, NSValue *>
    *simpleFilteredFrames;
@property (nonatomic, strong) NSSet<NSIndexPath *> *simpleFilteredHidden;
// Batch427: deleted (uninstalled) apps in the hidden/privacy
// section too -- was section 0 only, so an uninstalled hidden
// app kept showing when privacy was opened.
@property (nonatomic, strong) NSSet<NSIndexPath *> *simpleDeletedHidden1;
@property (nonatomic, strong) NSDictionary<NSIndexPath *, NSValue *>
    *simpleSection1Frames;
// Perf: row-major order of the compacted frames (Y is
// monotonic) for binary-searched rect queries, cached
// footer frames, and the prepareLayout input signature.
@property (nonatomic, strong) NSArray<NSIndexPath *>
    *simpleFilteredOrder;
@property (nonatomic, strong) NSArray<NSIndexPath *>
    *simpleSection1Order;
@property (nonatomic, strong) NSArray *simpleFooterFrames;
@property (nonatomic) BOOL simpleCacheValid;
@property (nonatomic) NSInteger simpleCacheS0;
@property (nonatomic) NSInteger simpleCacheS1;
@property (nonatomic) NSInteger simpleCacheSections;
@property (nonatomic) CGFloat simpleCacheWidth;
@property (nonatomic) CGRect simpleCacheFirst;
@property (nonatomic) CGRect simpleCacheS1First;
@property (nonatomic) CGFloat simpleCacheS0Max;
@property (nonatomic) CGFloat simpleCacheS1Max;
@property (nonatomic) CGFloat simpleCacheFooterMin;
@property (nonatomic) CGFloat simpleCacheFooterMax;
@property (nonatomic) CGFloat simpleCacheInsetTop;
@property (nonatomic) BOOL simpleCachePrivacy;
@property (nonatomic, copy) NSString *simpleCacheCategoryID;
@property (nonatomic) NSUInteger simpleCacheCategoryGen;
@property (nonatomic) NSUInteger simpleCacheOrderGen;
@property (nonatomic) NSUInteger simpleCacheDeletedCount;
@property (nonatomic) BOOL simpleCacheTwoColumn;
@property (nonatomic) NSInteger simpleCacheColumns;
@end
@implementation SimpleSwappedGridLayout
- (void)prepareLayout {
    [super prepareLayout];
    UICollectionView *cv = self.collectionView;
    if (!cv || cv.numberOfSections < 1) {
        self.simpleCacheValid = NO;
        self.simpleSwapActive = NO;
        return;
    }
    NSInteger s0Count = [cv numberOfItemsInSection:0];
    NSInteger s1Count = cv.numberOfSections > 1
        ? [cv numberOfItemsInSection:1] : 0;
    CGFloat s0Min = CGFLOAT_MAX, s0Max = 0, s1Min = CGFLOAT_MAX, s1Max = 0;
    CGRect s1FirstFrame = CGRectZero;
    CGFloat footerMin = CGFLOAT_MAX, footerMax = 0;
    CGRect firstFrame = CGRectZero;
    if (s0Count > 0) {
        UICollectionViewLayoutAttributes *first = [super
            layoutAttributesForItemAtIndexPath:
                [NSIndexPath indexPathForItem:0 inSection:0]];
        UICollectionViewLayoutAttributes *last = [super
            layoutAttributesForItemAtIndexPath:
                [NSIndexPath indexPathForItem:s0Count - 1 inSection:0]];
        if (first) { s0Min = CGRectGetMinY(first.frame); firstFrame = first.frame; }
        if (last) s0Max = CGRectGetMaxY(last.frame);
    }
    if (s1Count > 0) {
        UICollectionViewLayoutAttributes *first = [super
            layoutAttributesForItemAtIndexPath:
                [NSIndexPath indexPathForItem:0 inSection:1]];
        UICollectionViewLayoutAttributes *last = [super
            layoutAttributesForItemAtIndexPath:
                [NSIndexPath indexPathForItem:s1Count - 1 inSection:1]];
        if (first) { s1Min = CGRectGetMinY(first.frame); s1FirstFrame = first.frame; }
        if (last) s1Max = CGRectGetMaxY(last.frame);
    }
    NSMutableArray *footerFrames = [NSMutableArray array];
    for (NSInteger section = 0; section < cv.numberOfSections; section++) {
        UICollectionViewLayoutAttributes *footer = [super
            layoutAttributesForSupplementaryViewOfKind:
                UICollectionElementKindSectionFooter
            atIndexPath:[NSIndexPath indexPathForItem:0 inSection:section]];
        if (footer) {
            footerMin = MIN(footerMin, CGRectGetMinY(footer.frame));
            footerMax = MAX(footerMax, CGRectGetMaxY(footer.frame));
            [footerFrames addObject:
                [NSValue valueWithCGRect:footer.frame]];
        } else {
            [footerFrames addObject:NSNull.null];
        }
    }
    // Perf: unchanged inputs reuse the computed frames /
    // hidden sets / offsets instead of rebuilding them
    // (category membership is O(N) with the set cache,
    // frame dictionaries O(N)) on every invalidation.
    {
        NSString *categoryID = SimpleSelectedCategoryID ?: @"";
        if (self.simpleCacheValid && self.simpleSwapActive &&
            self.simpleCacheS0 == s0Count &&
            self.simpleCacheS1 == s1Count &&
            self.simpleCacheSections == cv.numberOfSections &&
            fabs(self.simpleCacheWidth -
                 cv.bounds.size.width) < 0.01 &&
            CGRectEqualToRect(self.simpleCacheFirst, firstFrame) &&
            CGRectEqualToRect(self.simpleCacheS1First, s1FirstFrame) &&
            fabs(self.simpleCacheS0Max - s0Max) < 0.01 &&
            fabs(self.simpleCacheS1Max - s1Max) < 0.01 &&
            fabs(self.simpleCacheFooterMin - footerMin) < 0.01 &&
            fabs(self.simpleCacheFooterMax - footerMax) < 0.01 &&
            fabs(self.simpleCacheInsetTop -
                 cv.adjustedContentInset.top) < 0.01 &&
            self.simpleCachePrivacy == SimplePrivacyOpened &&
            [self.simpleCacheCategoryID isEqualToString:categoryID] &&
            self.simpleCacheCategoryGen == SimpleCategoryGeneration &&
            self.simpleCacheOrderGen == SimpleGridOrderGeneration &&
            self.simpleCacheDeletedCount == SimpleDeletedKeys.count &&
            self.simpleCacheTwoColumn == SimpleTwoColumnDisplay() &&
            self.simpleCacheColumns == SimpleGridColumns() &&
            [self.simpleFooterFrames isEqual:footerFrames]) {
            SimpleSyncAppDivider(cv, self.simpleDividerFrame);
            return;
        }
        self.simpleCacheValid = YES;
        self.simpleCacheS0 = s0Count;
        self.simpleCacheS1 = s1Count;
        self.simpleCacheSections = cv.numberOfSections;
        self.simpleCacheWidth = cv.bounds.size.width;
        self.simpleCacheFirst = firstFrame;
        self.simpleCacheS1First = s1FirstFrame;
        self.simpleCacheS0Max = s0Max;
        self.simpleCacheS1Max = s1Max;
        self.simpleCacheFooterMin = footerMin;
        self.simpleCacheFooterMax = footerMax;
        self.simpleCacheInsetTop = cv.adjustedContentInset.top;
        self.simpleCachePrivacy = SimplePrivacyOpened;
        self.simpleCacheCategoryID = categoryID;
        self.simpleCacheCategoryGen = SimpleCategoryGeneration;
        self.simpleCacheOrderGen = SimpleGridOrderGeneration;
        self.simpleCacheDeletedCount = SimpleDeletedKeys.count;
        self.simpleCacheTwoColumn = SimpleTwoColumnDisplay();
        self.simpleCacheColumns = SimpleGridColumns();
    }
    self.simpleSwapActive = NO;
    self.simpleHideSection1 = NO;
    self.simpleDySection0 = 0;
    self.simpleDySection1 = 0;
    self.simpleFooterDy = 0;
    self.simpleVisibleHeight = 0;
    self.simpleHeaderFrame = CGRectZero;
    self.simpleDividerFrame = CGRectZero;
    self.simpleHeaderStickOffset = 0;
    self.simpleFilteredFrames = nil;
    self.simpleFilteredHidden = nil;
    self.simpleDeletedHidden1 = nil;
    self.simpleSection1Frames = nil;
    self.simpleFilteredOrder = nil;
    self.simpleSection1Order = nil;
    self.simpleFooterFrames = footerFrames;
    CGFloat headerH = 100;
    if (s0Min == CGFLOAT_MAX)
        s0Min = s1Min != CGFLOAT_MAX ? MAX(0, s1Min - headerH - 16) : 4;
    if (s0Max < s0Min) s0Max = s0Min;
    BOOL hasHidden = s1Count > 0 && s1Min != CGFLOAT_MAX;
    CGFloat h1 = hasHidden ? MAX(0, s1Max - s1Min) : 0;
    self.simpleHeaderStickOffset = s0Min + cv.adjustedContentInset.top;
    NSDictionary *selectedCat = SimpleSelectedCategory();
    BOOL hasDeleted = SimpleDeletedKeys.count > 0;
    // Batch499 (user: 已隐藏刚打开显示图标有问题): the
    // hidden section trusted its native layout attributes
    // for X/width (only Y was shifted), and on device its
    // right-column cards measured ~14pt wider than the
    // normal cards, closing the 12pt column gap. Section
    // 1 now gets explicit frames from the exact same
    // geometry as section 0 (same cell width/height,
    // origin and column count), always -- not only when
    // deleted apps need compacting (batch427) -- so both
    // sections are one geometry, and deleted hidden apps
    // compact inside it with no empty row left behind.
    if (s1Count > 0) {
        NSArray<NSString *> *order1 = SimpleGridOrderKeys(YES);
        BOOL order1Matches =
            (NSInteger)order1.count == s1Count;
        NSMutableArray<NSIndexPath *> *keep =
            [NSMutableArray array];
        NSMutableSet<NSIndexPath *> *gone =
            [NSMutableSet set];
        for (NSInteger item = 0; item < s1Count; item++) {
            NSIndexPath *ip = [NSIndexPath
                indexPathForItem:item inSection:1];
            if (hasDeleted && order1Matches &&
                [SimpleDeletedKeys containsObject:order1[item]])
                [gone addObject:ip];
            else [keep addObject:ip];
        }
        if (gone.count) self.simpleDeletedHidden1 = gone;
        self.simpleSection1Order = [keep copy];
        CGFloat available = MAX(1, cv.bounds.size.width - 32);
        NSInteger cols1 = MAX(1, MIN(SimpleGridColumns(),
            (NSInteger)(available / 48)));
        CGFloat w1 = firstFrame.size.width;
        CGFloat hCell1 = firstFrame.size.height;
        CGFloat originX1 = s0Count
            ? CGRectGetMinX(firstFrame)
            : CGRectGetMinX(s1FirstFrame);
        if (w1 <= 0 || hCell1 <= 0) {
            CGFloat sideInset = SimpleTwoColumnDisplay()
                ? 10 : 16;
            w1 = MAX(1, (cv.bounds.size.width -
                sideInset * 2) / cols1);
            hCell1 = SimpleTwoColumnDisplay() ? 76 : 100;
            originX1 = sideInset;
        }
        if (w1 > 0 && hCell1 > 0) {
            NSInteger rows1 = keep.count
                ? (keep.count + cols1 - 1) / cols1 : 0;
            h1 = rows1 * hCell1;
            if (!keep.count) hasHidden = NO;
            NSMutableDictionary *frames1 =
                [NSMutableDictionary dictionaryWithCapacity:keep.count];
            CGFloat baseY1 = s0Min + headerH + 16;
            [keep enumerateObjectsUsingBlock:
                ^(NSIndexPath *ip, NSUInteger i, BOOL *stop) {
                    frames1[ip] = [NSValue
                        valueWithCGRect:CGRectMake(
                            originX1 + (i % cols1) * w1,
                            baseY1 + (i / cols1) * hCell1,
                            w1, hCell1)];
                }];
            self.simpleSection1Frames = frames1;
        }
    }
    NSArray<NSIndexPath *> *matching = nil;
    CGFloat filteredHeight = s0Count ? s0Max - s0Min : 0;
    CGFloat cellW = firstFrame.size.width, cellH = firstFrame.size.height;
    CGFloat originX = s0Count ? CGRectGetMinX(firstFrame) : 16;
    NSInteger columns = 1;
    if ((selectedCat || hasDeleted) && s0Count > 0) {
        NSArray<NSString *> *order = SimpleGridOrderKeys(NO);
        BOOL orderMatches = (NSInteger)order.count == s0Count;
        // Batch548 (user: 安装跳转App页分类里有些应用不见了/
        // 要刷新才有/第一次这样刚又正常): right after a host
        // install the grid count already includes the new app
        // while LCAppGridOrder (or our 0.25s-throttled copy of
        // it) does not yet, so the counts disagree for a beat.
        // Index->key was then nil for every item and the whole
        // category filtered to hidden; worse, the layout cache
        // stored that state under the stale order generation
        // and its signature check short-circuits before ever
        // re-reading the order, so it stuck until a manual
        // refresh bumped the generation. A count mismatch is a
        // transition, not a filter result: show everything,
        // and do not cache this pass.
        if (!orderMatches) self.simpleCacheValid = NO;
        NSMutableArray<NSIndexPath *> *match = [NSMutableArray array];
        NSMutableSet<NSIndexPath *> *hide = [NSMutableSet set];
        for (NSInteger item = 0; item < s0Count; item++) {
            NSIndexPath *ip = [NSIndexPath indexPathForItem:item inSection:0];
            NSString *key = orderMatches ? order[item] : nil;
            BOOL in = !selectedCat || !orderMatches ||
                SimpleKeyInCategory(selectedCat, key, nil);
            if (in && hasDeleted && key.length &&
                [SimpleDeletedKeys containsObject:key])
                in = NO;
            if (in) [match addObject:ip]; else [hide addObject:ip];
        }
        matching = match;
        self.simpleFilteredHidden = hide;
        self.simpleFilteredOrder = [match copy];
        if (!cellW || !cellH) {
            CGFloat available = MAX(1, cv.bounds.size.width - 32);
            columns = MAX(1, MIN(SimpleGridColumns(), (NSInteger)(available / 48)));
            cellW = available / columns;
            CGFloat iconSide = (columns == 4 || SimpleTwoColumnDisplay()) ? 64 : floor(MIN(76, cellW * 0.8));
            // Batch492 (user: 图标组高改68): row 76
            // (68 card + 8 gap).
            cellH = SimpleTwoColumnDisplay() ? 76 : iconSide + 36;
        } else {
            CGFloat available = MAX(1, cv.bounds.size.width - 32);
            columns = MAX(1, MIN(SimpleGridColumns(), (NSInteger)(available / 48)));
            if (columns > 1 && cellW > 0)
                columns = MAX(1, MIN(columns, (NSInteger)round(available / cellW)));
        }
        NSInteger rows = matching.count
            ? (matching.count + columns - 1) / columns : 0;
        filteredHeight = rows * cellH;
    }
    if (!SimplePrivacyOpened || !hasHidden) {
        self.simpleHideSection1 = hasHidden;
        self.simpleSwapActive = YES;
        self.simpleDySection0 = headerH;
        self.simpleHeaderFrame = CGRectMake(16, s0Min,
            MAX(0, cv.bounds.size.width - 32), headerH);
        CGFloat visibleMax = s0Min + headerH + filteredHeight;
        if (footerMin != CGFLOAT_MAX) {
            self.simpleFooterDy = (visibleMax + 8) - footerMin;
            self.simpleVisibleHeight =
                visibleMax + 8 + (footerMax - footerMin) + 16;
        } else {
            self.simpleVisibleHeight = visibleMax + 16;
            self.simpleFooterDy = 0;
        }
        if (matching) {
            NSMutableDictionary *frames =
                [NSMutableDictionary dictionaryWithCapacity:matching.count];
            CGFloat baseY = s0Min + headerH;
            [matching enumerateObjectsUsingBlock:
                ^(NSIndexPath *ip, NSUInteger i, BOOL *stop) {
                    frames[ip] = [NSValue valueWithCGRect:CGRectMake(
                        originX + (i % columns) * cellW,
                        baseY + (i / columns) * cellH, cellW, cellH)];
                }];
            self.simpleFilteredFrames = frames;
        }
        SimpleSyncAppDivider(cv, CGRectZero);
        return;
    }
    CGFloat gap = 16;
    self.simpleHeaderFrame = CGRectMake(16, s0Min,
        MAX(0, cv.bounds.size.width - 32), headerH);
    self.simpleDySection1 = (s0Min + headerH + gap) - s1Min;
    CGFloat dividerBand = 44;
    self.simpleDividerFrame = CGRectMake(16,
        s0Min + headerH + gap + h1 + 12,
        MAX(0, cv.bounds.size.width - 32), 20);
    self.simpleDySection0 = headerH + gap + h1 + dividerBand;
    SimpleSyncAppDivider(cv, self.simpleDividerFrame);
    CGFloat visibleMax = s0Min + self.simpleDySection0 + filteredHeight;
    if (footerMin != CGFLOAT_MAX) {
        self.simpleFooterDy = (visibleMax + 8) - footerMin;
        self.simpleVisibleHeight =
            visibleMax + 8 + (footerMax - footerMin) + 16;
    } else {
        self.simpleVisibleHeight = visibleMax + 16;
        self.simpleFooterDy = 0;
    }
    self.simpleSwapActive = YES;
    if (matching) {
        NSMutableDictionary *frames =
            [NSMutableDictionary dictionaryWithCapacity:matching.count];
        CGFloat baseY = s0Min + self.simpleDySection0;
        [matching enumerateObjectsUsingBlock:
            ^(NSIndexPath *ip, NSUInteger i, BOOL *stop) {
                frames[ip] = [NSValue valueWithCGRect:CGRectMake(
                    originX + (i % columns) * cellW,
                    baseY + (i / columns) * cellH, cellW, cellH)];
            }];
        self.simpleFilteredFrames = frames;
    }
}
- (BOOL)simpleShiftedFrame:(UICollectionViewLayoutAttributes *)a
                     frame:(CGRect *)frameOut
                     alpha:(CGFloat *)alphaOut
                    hidden:(BOOL *)hiddenOut
                     probe:(BOOL *)probeOut {
    // Perf: compute the shifted geometry without copying
    // attributes; the rect query copies only survivors.
    *frameOut = a.frame;
    *alphaOut = a.alpha;
    *hiddenOut = a.hidden;
    *probeOut = NO;
    // Batch481 (user: 隐藏闪烁): before the first
    // prepareLayout (swap not yet active) and during
    // reload appearing/disappearing passes, attributes
    // came back at native frames, so the hidden section
    // flashed visible for a frame even with privacy
    // closed, and its header flashed over the category
    // row. Privacy closed means section 1 and section
    // headers are hidden unconditionally, swap or not.
    // Batch505 (user: 先验证再出已隐藏): while
    // authentication is pending the section must not show
    // at all -- not even skeletons -- yet its locked vs
    // unlocked state still has to be readable, or the
    // open can never complete. Pending section 1 cells
    // therefore materialize as a 1pt alpha-0 strip at the
    // grid's bottom edge: invisible, under the nav group,
    // no hit area worth the name, but the cell class
    // (skeleton vs icon) tells us the moment Face ID
    // succeeds. Only then does the section open.
    if (!SimplePrivacyOpened && SimplePrivacyPendingOpen &&
        a.representedElementCategory ==
            UICollectionElementCategoryCell &&
        a.indexPath.section == 1) {
        UICollectionView *cv = self.collectionView;
        NSValue *frame1 = self.simpleSection1Frames[a.indexPath];
        CGRect base = frame1 ? frame1.CGRectValue : a.frame;
        *frameOut = CGRectMake(CGRectGetMinX(base),
            cv.contentOffset.y + cv.bounds.size.height - 1,
            MAX(1, CGRectGetWidth(base)), 1);
        *alphaOut = 0;
        *hiddenOut = NO;
        *probeOut = YES;
        return YES;
    }
    if ([a.representedElementKind isEqualToString:
            UICollectionElementKindSectionHeader] ||
        (!SimplePrivacyOpened &&
         a.representedElementCategory ==
             UICollectionElementCategoryCell &&
         a.indexPath.section == 1)) {
        *frameOut = CGRectMake(-1000, -1000, 0, 0);
        *alphaOut = 0;
        *hiddenOut = YES;
        return YES;
    }
    if (!self.simpleSwapActive) return NO;
    if ([a.representedElementKind isEqualToString:
            UICollectionElementKindSectionFooter]) {
        if (self.simpleFooterDy == 0) return NO;
        CGRect ff = a.frame;
        ff.origin.y += self.simpleFooterDy;
        *frameOut = ff;
        return YES;
    }
    if (a.representedElementCategory ==
            UICollectionElementCategoryCell &&
        a.indexPath.section == 0 && self.simpleFilteredFrames) {
        if ([self.simpleFilteredHidden containsObject:a.indexPath]) {
            // Batch479: filtered-out cells parked offscreen
            // at zero size, out of every lookup.
            *frameOut = CGRectMake(-1000, -1000, 0, 0);
            *alphaOut = 0;
            *hiddenOut = YES;
            return YES;
        }
        NSValue *frame = self.simpleFilteredFrames[a.indexPath];
        if (frame) {
            *frameOut = frame.CGRectValue;
            return YES;
        }
    }
    if (a.representedElementCategory ==
            UICollectionElementCategoryCell &&
        a.indexPath.section == 1 &&
        (self.simpleDeletedHidden1 || self.simpleSection1Frames)) {
        if ([self.simpleDeletedHidden1 containsObject:a.indexPath]) {
            *frameOut = CGRectMake(-1000, -1000, 0, 0);
            *alphaOut = 0;
            *hiddenOut = YES;
            return YES;
        }
        NSValue *frame1 = self.simpleSection1Frames[a.indexPath];
        if (frame1 && SimplePrivacyOpened) {
            *frameOut = frame1.CGRectValue;
            return YES;
        }
    }
    if (self.simpleHideSection1 && a.indexPath.section == 1) {
        *frameOut = CGRectMake(-1000, -1000, 0, 0);
        *alphaOut = 0;
        *hiddenOut = YES;
        return YES;
    }
    CGRect f = a.frame;
    if (a.indexPath.section == 1) f.origin.y += self.simpleDySection1;
    else if (a.indexPath.section == 0) f.origin.y += self.simpleDySection0;
    else return NO;
    *frameOut = f;
    return YES;
}
- (UICollectionViewLayoutAttributes *)simpleShifted:(UICollectionViewLayoutAttributes *)a {
    if (!a) return a;
    CGRect frame;
    CGFloat alpha;
    BOOL hidden, probe;
    if (![self simpleShiftedFrame:a frame:&frame alpha:&alpha
                           hidden:&hidden probe:&probe])
        return a;
    UICollectionViewLayoutAttributes *copy = [a copy];
    copy.frame = frame;
    copy.alpha = alpha;
    copy.hidden = hidden;
    if (probe) copy.zIndex = -100;
    return copy;
}
- (CGSize)collectionViewContentSize {
    CGSize size = [super collectionViewContentSize];
    if (self.simpleSwapActive && self.simpleVisibleHeight > 0)
        size.height = self.simpleVisibleHeight;
    return size;
}
- (NSArray<UICollectionViewLayoutAttributes *> *)layoutAttributesForElementsInRect:(CGRect)rect {
    CGFloat pad = fabs(self.simpleDySection0) + fabs(self.simpleDySection1) + 120;
    CGRect expanded = CGRectInset(rect, 0, -pad);
    NSMutableArray *out = [NSMutableArray array];
    BOOL merging = self.simpleSwapActive &&
        (self.simpleFilteredFrames ||
         ((SimplePrivacyOpened || SimplePrivacyPendingOpen) &&
          self.simpleSection1Frames));
    NSMutableSet<NSIndexPath *> *seenCells =
        merging ? [NSMutableSet set] : nil;
    NSMutableSet<NSString *> *seenSupplementary =
        self.simpleSwapActive ? [NSMutableSet set] : nil;
    for (UICollectionViewLayoutAttributes *a in [super layoutAttributesForElementsInRect:expanded]) {
        // Perf: geometry first, copy only intersecting
        // survivors (the expanded query returns far more
        // than the rect keeps when sections are shifted).
        CGRect frame;
        CGFloat alpha;
        BOOL hidden, probe;
        BOOL changed = [self simpleShiftedFrame:a frame:&frame
            alpha:&alpha hidden:&hidden probe:&probe];
        // Batch479/505: hidden attributes never enter the
        // rect list; the pending-auth probe strip must.
        if (!probe && (hidden || alpha <= 0)) continue;
        if (!CGRectIntersectsRect(frame, rect)) continue;
        UICollectionViewLayoutAttributes *shifted = a;
        if (changed) {
            shifted = [a copy];
            shifted.frame = frame;
            shifted.alpha = alpha;
            shifted.hidden = hidden;
            if (probe) shifted.zIndex = -100;
        }
        [out addObject:shifted];
        if (seenCells &&
            shifted.representedElementCategory ==
                UICollectionElementCategoryCell) {
            // Only cells the merge below could re-add need
            // dedupe tracking.
            if (self.simpleFilteredFrames[shifted.indexPath] ||
                self.simpleSection1Frames[shifted.indexPath])
                [seenCells addObject:shifted.indexPath];
        } else if (seenSupplementary &&
            shifted.representedElementCategory !=
                UICollectionElementCategoryCell) {
            [seenSupplementary addObject:[NSString stringWithFormat:
                @"%@/%ld/%ld", shifted.representedElementKind ?: @"",
                (long)shifted.indexPath.section,
                (long)shifted.indexPath.item]];
        }
    }
    // Batch492 (user: 进入宿主图标会消失/应用点击无法打开):
    // compacted cells sit far from their native frames, so
    // merge every compacted frame intersecting the rect
    // directly. Perf: frames are row-major (Y monotonic),
    // so binary-search the row band instead of scanning
    // the whole frame dictionary per query.
    if (self.simpleSwapActive) {
        NSMutableArray<NSDictionary<NSIndexPath *, NSValue *> *>
            *frameMaps = [NSMutableArray array];
        NSMutableArray<NSArray<NSIndexPath *> *> *orderMaps =
            [NSMutableArray array];
        if (self.simpleFilteredFrames) {
            [frameMaps addObject:self.simpleFilteredFrames];
            [orderMaps addObject:self.simpleFilteredOrder ?: @[]];
        }
        if ((SimplePrivacyOpened || SimplePrivacyPendingOpen) &&
            self.simpleSection1Frames) {
            [frameMaps addObject:self.simpleSection1Frames];
            [orderMaps addObject:self.simpleSection1Order ?: @[]];
        }
        for (NSInteger m = 0; m < (NSInteger)frameMaps.count; m++) {
            NSDictionary<NSIndexPath *, NSValue *> *frames =
                frameMaps[m];
            NSArray<NSIndexPath *> *order = orderMaps[m];
            BOOL probeMap = !SimplePrivacyOpened &&
                SimplePrivacyPendingOpen &&
                order.firstObject.section == 1;
            NSInteger lo = 0, hi = (NSInteger)order.count;
            if (!probeMap && order.count) {
                // First row whose frame bottom passes rect top.
                NSInteger a = 0, b = (NSInteger)order.count;
                while (a < b) {
                    NSInteger mid = (a + b) / 2;
                    CGRect f = frames[order[mid]].CGRectValue;
                    if (CGRectGetMaxY(f) <= CGRectGetMinY(rect))
                        a = mid + 1;
                    else
                        b = mid;
                }
                lo = a;
                hi = (NSInteger)order.count;
            }
            for (NSInteger i = lo; i < hi; i++) {
                NSIndexPath *ip = order[i];
                CGRect stored = frames[ip].CGRectValue;
                if (!probeMap &&
                    CGRectGetMinY(stored) >= CGRectGetMaxY(rect))
                    break;
                if ([seenCells containsObject:ip]) continue;
                BOOL probe = probeMap && ip.section == 1;
                if (!probe &&
                    !CGRectIntersectsRect(stored, rect))
                    continue;
                UICollectionViewLayoutAttributes *a =
                    [self layoutAttributesForItemAtIndexPath:ip];
                if (!a || (!probe &&
                    (a.hidden || a.alpha <= 0))) continue;
                if (!CGRectIntersectsRect(a.frame, rect)) continue;
                [out addObject:a];
                [seenCells addObject:ip];
            }
        }
        // Same root for the section footers; cached footer
        // frames gate the supplementary query to sections
        // whose shifted footer actually intersects.
        UICollectionView *cv = self.collectionView;
        for (NSInteger section = 0;
             cv && section < cv.numberOfSections; section++) {
            if (section < (NSInteger)self.simpleFooterFrames.count) {
                id cached = self.simpleFooterFrames[section];
                if (cached == NSNull.null) continue;
                CGRect footerFrame = ((NSValue *)cached).CGRectValue;
                footerFrame.origin.y += self.simpleFooterDy;
                if (!CGRectIntersectsRect(footerFrame, rect))
                    continue;
            }
            NSIndexPath *ip = [NSIndexPath indexPathForItem:0
                                                  inSection:section];
            NSString *key = [NSString stringWithFormat:@"%@/%ld/0",
                UICollectionElementKindSectionFooter, (long)section];
            if ([seenSupplementary containsObject:key]) continue;
            UICollectionViewLayoutAttributes *a = [self
                layoutAttributesForSupplementaryViewOfKind:
                    UICollectionElementKindSectionFooter
                atIndexPath:ip];
            if (!a || a.hidden || a.alpha <= 0) continue;
            if (!CGRectIntersectsRect(a.frame, rect)) continue;
            [out addObject:a];
            [seenSupplementary addObject:key];
        }
    }
    return out;
}
- (UICollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)indexPath {
    return [self simpleShifted:[super layoutAttributesForItemAtIndexPath:indexPath]];
}
- (UICollectionViewLayoutAttributes *)layoutAttributesForSupplementaryViewOfKind:(NSString *)kind
                                                                      atIndexPath:(NSIndexPath *)indexPath {
    return [self simpleShifted:[super layoutAttributesForSupplementaryViewOfKind:kind atIndexPath:indexPath]];
}
// Batch481 (隐藏闪烁): appearing/disappearing attributes
// bypassed simpleShifted entirely, so every reloadData /
// invalidateLayout (category switch, privacy toggle,
// tick refresh) materialized cells at native frames for
// the transition -- hidden apps flashed at their native
// section position and normal apps jumped. Route them
// through the same shift/hide logic; when super has no
// attributes, synthesize hidden ones instead of letting
// UIKit fall back to a visible default.
- (UICollectionViewLayoutAttributes *)simpleTransitionAttributes:
    (UICollectionViewLayoutAttributes *)a
    indexPath:(NSIndexPath *)indexPath
    kind:(NSString *)kind {
    if (a) return [self simpleShifted:a];
    UICollectionViewLayoutAttributes *hidden = kind
        ? [UICollectionViewLayoutAttributes
              layoutAttributesForSupplementaryViewOfKind:kind
              withIndexPath:indexPath]
        : [UICollectionViewLayoutAttributes
              layoutAttributesForCellWithIndexPath:indexPath];
    hidden.frame = CGRectMake(-1000, -1000, 0, 0);
    hidden.alpha = 0;
    hidden.hidden = YES;
    return hidden;
}
- (UICollectionViewLayoutAttributes *)
    initialLayoutAttributesForAppearingItemAtIndexPath:
        (NSIndexPath *)indexPath {
    return [self simpleTransitionAttributes:
        [super initialLayoutAttributesForAppearingItemAtIndexPath:
            indexPath]
        indexPath:indexPath kind:nil];
}
- (UICollectionViewLayoutAttributes *)
    finalLayoutAttributesForDisappearingItemAtIndexPath:
        (NSIndexPath *)indexPath {
    return [self simpleTransitionAttributes:
        [super finalLayoutAttributesForDisappearingItemAtIndexPath:
            indexPath]
        indexPath:indexPath kind:nil];
}
- (UICollectionViewLayoutAttributes *)
    initialLayoutAttributesForAppearingSupplementaryElementOfKind:
        (NSString *)kind atIndexPath:(NSIndexPath *)indexPath {
    return [self simpleTransitionAttributes:
        [super initialLayoutAttributesForAppearingSupplementaryElementOfKind:
            kind atIndexPath:indexPath]
        indexPath:indexPath kind:kind];
}
- (UICollectionViewLayoutAttributes *)
    finalLayoutAttributesForDisappearingSupplementaryElementOfKind:
        (NSString *)kind atIndexPath:(NSIndexPath *)indexPath {
    return [self simpleTransitionAttributes:
        [super finalLayoutAttributesForDisappearingSupplementaryElementOfKind:
            kind atIndexPath:indexPath]
        indexPath:indexPath kind:kind];
}
@end

static void SimplePositionFixedHeader(UICollectionView *grid,
                                      BOOL visible) {
    if (!visible || !grid || !grid.superview ||
        ![grid.collectionViewLayout
            isKindOfClass:SimpleSwappedGridLayout.class]) {
        if (!SimpleFixedHeaderView.hidden)
            SimpleFixedHeaderView.hidden = YES;
        if (!SimpleAppDividerView.hidden)
            SimpleAppDividerView.hidden = YES;
        return;
    }
    SimpleSwappedGridLayout *layout =
        (SimpleSwappedGridLayout *)grid.collectionViewLayout;
    CGRect headerFrame = layout.simpleHeaderFrame;
    if (CGRectIsEmpty(headerFrame) || !layout.simpleSwapActive) {
        if (!SimpleFixedHeaderView.hidden)
            SimpleFixedHeaderView.hidden = YES;
        if (!SimpleAppDividerView.hidden)
            SimpleAppDividerView.hidden = YES;
        return;
    }
    SimpleSyncAppDivider(grid, layout.simpleDividerFrame);
    if (!SimpleFixedHeaderView)
        SimpleFixedHeaderView =
            [[SimpleAppHeaderView alloc] initWithFrame:CGRectZero];
    if (SimpleFixedHeaderView.superview != grid.superview)
        [grid.superview addSubview:SimpleFixedHeaderView];
    if (grid.superview.subviews.lastObject != SimpleFixedHeaderView)
        [grid.superview bringSubviewToFront:SimpleFixedHeaderView];
    CGFloat pinnedY = grid.contentOffset.y +
        layout.simpleHeaderStickOffset;
    CGFloat restY = grid.contentOffset.y + headerFrame.origin.y +
        grid.adjustedContentInset.top;
    CGRect frame = headerFrame;
    frame.origin.y = MIN(MAX(frame.origin.y, pinnedY), restY);
    frame = [grid convertRect:frame toView:grid.superview];
    if (!CGRectEqualToRect(SimpleFixedHeaderView.frame, frame))
        SimpleFixedHeaderView.frame = frame;
    if (SimpleFixedHeaderView.hidden)
        SimpleFixedHeaderView.hidden = NO;
    [(SimpleAppHeaderView *)SimpleFixedHeaderView simpleRefresh];
}
static NSInteger SimpleCurrentColumns = 0;
static NSInteger SimpleGridColumns(void) {
    if (SimpleTwoColumnDisplay()) return 2;
    static NSInteger cachedColumns = 0;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (cachedColumns > 0 && now - cachedAt < 2.0) return cachedColumns;
    NSUserDefaults *suite = SimpleSharedSuite();
    NSInteger columns = [suite integerForKey:@"LCIconColumns"];
    if (columns <= 0) columns = [NSUserDefaults.standardUserDefaults integerForKey:@"LCIconColumns"];
    if (columns <= 0) columns = 6;
    cachedColumns = MIN(MAX(columns, 1), 12);
    cachedAt = now;
    return cachedColumns;
}
static __weak UICollectionView *SimpleCachedGrid = nil;
static UICollectionView *SimpleFindAppCollection(UIWindow *window) {
    if (SimpleCachedGrid && SimpleCachedGrid.window == window &&
        SimpleCachedGrid.superview)
        return SimpleCachedGrid;
    UIViewController *appList = SimpleFindAppListVC(window.rootViewController);
    if (!appList.view) return nil;
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(appList.view, all);
    for (UIView *view in all)
        if ([view isKindOfClass:UICollectionView.class]) {
            SimpleCachedGrid = (UICollectionView *)view;
            return SimpleCachedGrid;
        }
    return nil;
}
static void SimpleStripAppHeader(UIWindow *window) {
    UIViewController *appList = SimpleFindAppListVC(window.rootViewController);
    if (!appList) return;
    UINavigationItem *item = appList.navigationItem;
    SimpleMarkAppListNavItem(item);
    SimpleMarkAppListNavBar(appList.navigationController.navigationBar);
    if (item.largeTitleDisplayMode != UINavigationItemLargeTitleDisplayModeNever)
        item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (appList.title.length) appList.title = @"";
    if (item.title.length) item.title = @"";
    NSString *countText = nil;
    UICollectionView *grid = SimpleFindAppCollection(window);
    if (grid) {
        NSInteger count = 0;
        for (NSInteger section = 0; section < grid.numberOfSections; section++)
            count += [grid numberOfItemsInSection:section];
        if (SimpleDeletedKeys.count) {
            static NSInteger goneCache = -1;
            static NSUInteger goneOrderGen = NSUIntegerMax;
            static NSUInteger goneDeletedCount = NSUIntegerMax;
            if (goneOrderGen != SimpleGridOrderGeneration ||
                goneDeletedCount != SimpleDeletedKeys.count) {
                goneOrderGen = SimpleGridOrderGeneration;
                goneDeletedCount = SimpleDeletedKeys.count;
                goneCache = 0;
                (void)SimpleGridOrderKeys(NO);
                (void)SimpleGridOrderKeys(YES);
                for (NSString *key in SimpleDeletedKeys)
                    if ([SimpleGridOrderKeySets[NO]
                            containsObject:key] ||
                        [SimpleGridOrderKeySets[YES]
                            containsObject:key])
                        goneCache++;
            }
            count = MAX(0, count - goneCache);
        }
        static NSInteger lastCount = -1;
        if (count != lastCount || !SimpleAppHeaderCountText) {
            lastCount = count;
            countText = [NSString stringWithFormat:@"· %ld个",
                         (long)count];
        } else {
            countText = SimpleAppHeaderCountText;
        }
    }
    if (![SimpleAppHeaderCountText isEqualToString:countText])
        SimpleAppHeaderCountText = [countText copy];
    if (SimpleFixedHeaderView)
        [(SimpleAppHeaderView *)SimpleFixedHeaderView
            simpleRefresh];
    if (item.searchController) {
        if (item.searchController.isActive)
            [item.searchController dismissViewControllerAnimated:NO completion:nil];
        item.searchController = nil;
    }
}
static void SimpleInstallSwappedLayout(UIWindow *window) {
    UICollectionView *collection = SimpleFindAppCollection(window);
    if (!collection) return;
    if ([collection.collectionViewLayout isKindOfClass:SimpleSwappedGridLayout.class]) return;
    NSCollectionLayoutBoundarySupplementaryItem *counter =
        [NSCollectionLayoutBoundarySupplementaryItem
            boundarySupplementaryItemWithLayoutSize:
                [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                                              heightDimension:[NSCollectionLayoutDimension estimatedDimension:56]]
            elementKind:UICollectionElementKindSectionFooter
            alignment:NSRectAlignmentBottom];
    counter.contentInsets = NSDirectionalEdgeInsetsMake(0, 16, 0, 16);
    UICollectionViewCompositionalLayoutConfiguration *configuration =
        [UICollectionViewCompositionalLayoutConfiguration new];
    configuration.boundarySupplementaryItems = @[counter];
    SimpleSwappedGridLayout *layout = [[SimpleSwappedGridLayout alloc]
        initWithSectionProvider:^NSCollectionLayoutSection *(NSInteger index,
                                                             id<NSCollectionLayoutEnvironment> env) {
            CGFloat width = env.container.effectiveContentSize.width;
            CGFloat available = MAX(1, width - 32);
            NSInteger columns = MAX(1, MIN(SimpleGridColumns(), (NSInteger)(available / 48)));
            SimpleCurrentColumns = columns;
            CGFloat cellWidth = available / columns;
            // Batch484: two-column scheme keeps the Ying
            // desktop icon at 64 (row 100 = 64 + 36 caption)
            // instead of ballooning to the 76 cap.
            // Batch492 (user: 图标组高改68):
            // two-column row is 76 = 68 card + 8 row gap.
            CGFloat iconSide = (columns == 4 ||
                SimpleTwoColumnDisplay()) ? 64 : floor(MIN(76, cellWidth * 0.8));
            CGFloat rowHeight = SimpleTwoColumnDisplay()
                ? 76 : iconSide + 36;
            NSCollectionLayoutSize *size = [NSCollectionLayoutSize
                sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                       heightDimension:[NSCollectionLayoutDimension absoluteDimension:rowHeight]];
            NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:size];
            NSCollectionLayoutGroup *row = [NSCollectionLayoutGroup
                horizontalGroupWithLayoutSize:size subitem:item count:columns];
            NSCollectionLayoutSection *section = [NSCollectionLayoutSection sectionWithGroup:row];
            // Batch487: two-column glass cards inset 6pt
            // inside the cell, so the section inset drops
            // to 10 and the card edge lands at 16pt.
            CGFloat sideInset = SimpleTwoColumnDisplay() ? 10 : 16;
            section.contentInsets = NSDirectionalEdgeInsetsMake(
                4, sideInset, 0, sideInset);
            if (index == 1) {
                section.boundarySupplementaryItems = @[
                    [NSCollectionLayoutBoundarySupplementaryItem
                        boundarySupplementaryItemWithLayoutSize:
                            [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                                                          heightDimension:[NSCollectionLayoutDimension estimatedDimension:48]]
                        elementKind:UICollectionElementKindSectionHeader
                        alignment:NSRectAlignmentTop]];
            }
            return section;
        } configuration:configuration];
    [collection setCollectionViewLayout:layout animated:NO];
    [collection reloadData];
}
static UIImageView *SimpleWallpaperView = nil;
static UIView *SimpleWallpaperDimView = nil;
static UIImage *SimpleWallpaperCached = nil;
static BOOL SimpleWallpaperLoaded = NO;
static NSString *SimpleWallpaperPath(void) {
    return [SimpleSupportDir()
        stringByAppendingPathComponent:@"wallpaper.jpg"];
}
// Batch544 (user: 冷启动黑闪/改): imageWithContentsOfFile
// is lazy -- the first frame that showed the wallpaper
// paid the JPEG decode (or showed blank/gray for one
// frame while it decoded). Decode synchronously at load
// time, in the constructor, so the first presented frame
// already carries the finished bitmap.
static UIImage *SimpleLoadWallpaperImage(void) {
    UIImage *image = [UIImage
        imageWithContentsOfFile:SimpleWallpaperPath()];
    if (image && [image respondsToSelector:
            @selector(imageByPreparingForDisplay)]) {
        UIImage *decoded = [image imageByPreparingForDisplay];
        if (decoded) image = decoded;
    }
    return image;
}
static BOOL SimpleWallpaperDark = NO;
static UIImage *SimpleLuminanceImage = nil;
static CGFloat SimpleLuminanceDim = -1;
static BOOL SimpleImageIsDark(UIImage *image, CGFloat dim) {
    if (image == SimpleLuminanceImage && fabs(dim - SimpleLuminanceDim) < 0.01)
        return SimpleWallpaperDark;
    SimpleLuminanceImage = image; SimpleLuminanceDim = dim;
    const int N = 24;
    uint8_t px[N * N * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, N, N, 8, N * 4, cs,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;
    // Flip so pixel row 0 is the image top; the band
    // split below depends on it (the whole-image average
    // never did).
    CGContextTranslateCTM(ctx, 0, N);
    CGContextScaleCTM(ctx, 1, -1);
    CGContextDrawImage(ctx, CGRectMake(0, 0, N, N), image.CGImage);
    CGContextRelease(ctx);
    double sum = 0, topSum = 0, belowSum = 0;
    int topCount = 0, belowCount = 0;
    for (int row = 0; row < N; row++) {
        for (int col = 0; col < N; col++) {
            int i = row * N + col;
            double r = px[i*4] / 255.0, g = px[i*4+1] / 255.0, b = px[i*4+2] / 255.0;
            double lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            sum += lum;
            // Header band: roughly the top 8-33% the fixed
            // group occupies; cards live below it.
            if (row >= 2 && row < 8) { topSum += lum; topCount++; }
            else if (row >= 8) { belowSum += lum; belowCount++; }
        }
    }
    double dimFactor = 1.0 - MIN(MAX(dim, 0), 0.6);
    double luminance = (sum / (N * N)) * dimFactor;
    SimpleWallpaperDark = luminance < 0.45;
    SimpleWallpaperTopDark = topCount &&
        (topSum / topCount) * dimFactor < 0.45;
    SimpleWallpaperBelowDark = belowCount &&
        (belowSum / belowCount) * dimFactor < 0.45;
    SimpleWallpaperBandsValid = YES;
    return SimpleWallpaperDark;
}
static UIUserInterfaceStyle SimpleWallpaperStyle(void) {
    // Top chrome (nav group, privacy shield) follows the
    // top band; the card area uses the below band where
    // it applies its own colours.
    if (!SimpleWallpaperCached) return UIUserInterfaceStyleUnspecified;
    BOOL dark = SimpleWallpaperBandsValid
        ? SimpleWallpaperTopDark : SimpleWallpaperDark;
    return dark ? UIUserInterfaceStyleDark
                : UIUserInterfaceStyleLight;
}
static NSInteger SimpleNavAppliedStyle = -1;
static __weak UITabBar *SimpleNavStyledBar = nil;
static void SimpleApplyNavStyle(UITabBar *tabBar, UIWindow *window,
                                CGRect rightRect,
                                NSArray<UIView *> *allViews, BOOL active) {
    NSString *selected = SimpleSelectedTab();
    BOOL onApps = !selected.length || [selected isEqualToString:@"apps"];
    BOOL onStyled = onApps;
    UIUserInterfaceStyle style = (active && onStyled) ? SimpleWallpaperStyle()
                                        : UIUserInterfaceStyleUnspecified;
    UIColor *primary = SimpleTopNavPrimary(style);
    NSString *selectedTitle = [selected isEqualToString:@"sources"] ? @"源"
        : [selected isEqualToString:@"tweaks"] ? @"模块"
        : [selected isEqualToString:@"settings"] ? @"设置" : @"App";
    if (window.overrideUserInterfaceStyle != style)
        window.overrideUserInterfaceStyle = style;
    UIView *pill = nil;
    if (tabBar) {
        if (SimpleNavStyledBar != tabBar) {
            SimpleNavStyledBar = tabBar;
            SimpleNavAppliedStyle = -1;
        }
        pill = tabBar.superview ?: tabBar;
        NSMutableArray<UIView *> *subtree = [NSMutableArray array];
        SimpleCollectViews(pill, subtree);
        for (UIView *view in subtree) {
            if (view.overrideUserInterfaceStyle !=
                    UIUserInterfaceStyleUnspecified)
                view.overrideUserInterfaceStyle =
                    UIUserInterfaceStyleUnspecified;
            if ([view isKindOfClass:UILabel.class]) {
                UILabel *label = (UILabel *)view;
                UIColor *want = [label.text isEqualToString:selectedTitle]
                    ? UIColor.systemBlueColor : primary;
                if (![label.textColor isEqual:want]) label.textColor = want;
            } else if ([view isKindOfClass:UIImageView.class]) {
                UIImageView *image = (UIImageView *)view;
                if (![image.tintColor isEqual:primary])
                    image.tintColor = primary;
            }
        }
        if (SimpleNavAppliedStyle != (NSInteger)style) {
            SimpleNavAppliedStyle = (NSInteger)style;
            tabBar.barTintColor = nil;
            tabBar.unselectedItemTintColor =
                style == UIUserInterfaceStyleUnspecified ? nil : primary;
            tabBar.tintColor = UIColor.systemBlueColor;
        }
    }
    UIViewController *appList = SimpleFindAppListVC(window.rootViewController);
    UINavigationBar *navBar = appList.navigationController.navigationBar;
    if (navBar && navBar.overrideUserInterfaceStyle !=
            UIUserInterfaceStyleUnspecified)
        navBar.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    if (active && !CGRectIsNull(rightRect) && !CGRectIsEmpty(rightRect)) {
        CGRect zone = CGRectInset(rightRect, -6, -6);
        NSArray<UIView *> *all = allViews;
        if (!all) {
            NSMutableArray<UIView *> *collected = [NSMutableArray array];
            SimpleCollectChromeViews(window, collected);
            all = collected;
        }
        for (UIView *view in all) {
            if (view.hidden || view.alpha < 0.1 ||
                CGRectIsEmpty(view.bounds)) continue;
            if (![view isKindOfClass:UIImageView.class]) continue;
            CGRect frame = [view convertRect:view.bounds toView:window];
            if (frame.size.width > 64 || frame.size.height > 64)
                continue;
            CGPoint centre = CGPointMake(CGRectGetMidX(frame),
                                         CGRectGetMidY(frame));
            if (!CGRectContainsPoint(zone, centre)) continue;
            if (pill && [view isDescendantOfView:pill]) continue;
            if (SimpleInScrollView(view)) continue;
            if (SimpleInGuestView(view)) continue; // Batch481: guest title bar is not host chrome
            {
                UIImageView *image = (UIImageView *)view;
                if (![image.tintColor isEqual:primary])
                    image.tintColor = primary;
            }
        }
    }
}
// Batch428: resident short-content offset clamp. Batch426
// only reset the offset inside the async category refresh,
// so an offset changed afterwards (uninstall shrinking the
// list, edit restore, host reload clamp, tab return) stayed
// scrolled: the first icon row slid ~100pt up under the
// pinned fixed header, fully exposed because the short-
// content progress=0 exemption no longer dissolved it.
// Clamp from the resident fade channel (display link, KVO,
// 0.5s tick) instead: whenever the grid is idle and its
// content no longer fills a screen, the only valid offset
// is the rest offset.
static BOOL SimpleClampingShortGrid = NO;
static void SimpleClampShortGridOffset(UICollectionView *grid) {
    if (!grid || SimpleClampingShortGrid) return;
    if (grid.isDragging || grid.isDecelerating) return;
    if (grid.bounds.size.height <= 0) return;
    CGFloat restOffset = -grid.adjustedContentInset.top;
    if (fabs(grid.contentOffset.y - restOffset) <= 0.5) return;
    BOOL scrollable = grid.contentSize.height >
        grid.bounds.size.height -
        grid.adjustedContentInset.top -
        grid.adjustedContentInset.bottom + 0.5;
    if (scrollable) return;
    SimpleClampingShortGrid = YES;
    grid.contentOffset =
        CGPointMake(grid.contentOffset.x, restOffset);
    SimpleClampingShortGrid = NO;
    // Offset moved: force mask/header recompute this pass.
    SimpleFadeHasLastOffset = NO;
}
static void SimpleRefreshTopFade(void) {
    UICollectionView *grid = SimpleFadeGrid;
    if (!SimpleFadeActive || !grid || !SimpleTopFadeMask) return;
    // Before the idle early-exit: a stuck offset can match
    // the last signature exactly and would be skipped.
    SimpleClampShortGridOffset(grid);
    // Batch426: the idle early-exit must key on everything the
    // mask/header position depends on, not offset alone. A
    // category switch can clamp offset back to a previously
    // seen value while layout/header/content changed, which
    // left the old gradient band over the first icon row and
    // the fixed header at a stale position.
    static CGRect lastBounds = {{0,0},{0,0}};
    static CGRect lastNav = {{0,0},{0,0}};
    static CGRect lastHeader = {{0,0},{0,0}};
    static CGSize lastContent = {0,0};
    static CGFloat lastStick = -1, lastInsetTop = -1;
    static __weak UICollectionView *lastGrid = nil;
    CGRect headerFrameNow = CGRectZero;
    CGFloat stickNow = 0;
    if ([grid.collectionViewLayout
            isKindOfClass:SimpleSwappedGridLayout.class]) {
        SimpleSwappedGridLayout *layout =
            (SimpleSwappedGridLayout *)grid.collectionViewLayout;
        headerFrameNow = layout.simpleHeaderFrame;
        stickNow = layout.simpleHeaderStickOffset;
    }
    if (SimpleFadeHasLastOffset && lastGrid == grid &&
        CGPointEqualToPoint(grid.contentOffset, SimpleFadeLastOffset) &&
        CGRectEqualToRect(grid.bounds, lastBounds) &&
        CGRectEqualToRect(SimpleFadeNavRect, lastNav) &&
        CGRectEqualToRect(headerFrameNow, lastHeader) &&
        CGSizeEqualToSize(grid.contentSize, lastContent) &&
        fabs(stickNow - lastStick) < 0.5 &&
        fabs(grid.adjustedContentInset.top - lastInsetTop) < 0.5 &&
        !grid.isDragging && !grid.isDecelerating) {
        SimpleFadeLink.paused = YES;
        return;
    }
    SimpleFadeLastOffset = grid.contentOffset;
    SimpleFadeHasLastOffset = YES;
    lastBounds = grid.bounds; lastNav = SimpleFadeNavRect;
    lastHeader = headerFrameNow; lastContent = grid.contentSize;
    lastStick = stickNow; lastInsetTop = grid.adjustedContentInset.top;
    lastGrid = grid;
    SimplePositionFixedHeader(grid, YES);
    CGFloat w = grid.bounds.size.width, h = grid.bounds.size.height;
    if (w <= 0 || h <= 0) return;
    CGFloat gridTop = grid.superview
        ? [grid.superview convertRect:grid.frame toView:grid.window].origin.y
        : 0;
    CGFloat navBottom = CGRectGetMaxY(SimpleFadeNavRect) - gridTop;
    CGFloat fadeTop = MAX(navBottom - MIN(MAX(w * 0.065, 22), 30), 0);
    CGFloat fadeEnd = MIN(navBottom + MIN(MAX(w * 0.04, 13), 18), h);
    if (fadeEnd <= fadeTop) fadeEnd = MIN(fadeTop + 1, h);
    if ([grid.collectionViewLayout
            isKindOfClass:SimpleSwappedGridLayout.class]) {
        SimpleSwappedGridLayout *layout =
            (SimpleSwappedGridLayout *)grid.collectionViewLayout;
        CGRect headerFrame = layout.simpleHeaderFrame;
        if (!CGRectIsEmpty(headerFrame)) {
            CGFloat stick = layout.simpleHeaderStickOffset;
            CGFloat headerH = headerFrame.size.height;
            CGFloat travel = grid.contentOffset.y + stick -
                headerFrame.origin.y;
            CGFloat progress = MIN(MAX(travel / 40, 0), 1);
            // Batch426/428: at rest the band stays under the
            // nav group and never eats the first icon row.
            // Short content reaches rest via the resident
            // clamp above; the exemption must not also hide
            // a genuinely scrolled offset (that masking is
            // what let the row slide under the fixed header
            // unnoticed, then appear fully exposed).
            CGFloat restOffset = -grid.adjustedContentInset.top;
            if (grid.contentOffset.y <= restOffset + 0.5)
                progress = 0;
            if (progress > 0) {
                CGFloat targetTop = stick + headerH - 24;
                CGFloat targetEnd = stick + headerH + 24;
                fadeTop += (targetTop - fadeTop) * progress;
                fadeEnd += (targetEnd - fadeEnd) * progress;
                fadeTop = MAX(fadeTop, 0);
                fadeEnd = MIN(MAX(fadeEnd, fadeTop + 1), h);
            }
        }
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGRect maskFrame = CGRectMake(0, grid.contentOffset.y, w, h);
    if (!CGRectEqualToRect(SimpleTopFadeMask.frame, maskFrame))
        SimpleTopFadeMask.frame = maskFrame;
    static CGFloat lastFadeTop = -1, lastFadeEnd = -1, lastH = -1;
    static __weak UICollectionView *lastMaskGrid = nil;
    static CGRect lastMaskNav = {{0,0},{0,0}};
    if (fabs(fadeTop - lastFadeTop) > 0.5 ||
        fabs(fadeEnd - lastFadeEnd) > 0.5 || fabs(h - lastH) > 0.5 ||
        lastMaskGrid != grid ||
        !CGRectEqualToRect(SimpleFadeNavRect, lastMaskNav)) {
        lastFadeTop = fadeTop; lastFadeEnd = fadeEnd; lastH = h;
        lastMaskGrid = grid; lastMaskNav = SimpleFadeNavRect;
        SimpleTopFadeMask.startPoint = CGPointMake(0.5, 0);
        SimpleTopFadeMask.endPoint = CGPointMake(0.5, 1);
        CGFloat span = fadeEnd - fadeTop;
        static NSArray *fadeColors;
        if (!fadeColors)
            fadeColors = @[
                (id)UIColor.clearColor.CGColor,
                (id)UIColor.clearColor.CGColor,
                (id)[UIColor.blackColor colorWithAlphaComponent:0.02].CGColor,
                (id)[UIColor.blackColor colorWithAlphaComponent:0.07].CGColor,
                (id)[UIColor.blackColor colorWithAlphaComponent:0.22].CGColor,
                (id)[UIColor.blackColor colorWithAlphaComponent:0.55].CGColor,
                (id)UIColor.blackColor.CGColor,
                (id)UIColor.blackColor.CGColor];
        if (SimpleTopFadeMask.colors != fadeColors)
            SimpleTopFadeMask.colors = fadeColors;
        SimpleTopFadeMask.locations = @[@0, @(fadeTop / h),
            @((fadeTop + span * 0.30) / h),
            @((fadeTop + span * 0.55) / h),
            @((fadeTop + span * 0.75) / h),
            @((fadeTop + span * 0.90) / h),
            @(fadeEnd / h), @1];
    }
    [CATransaction commit];
}
static void SimpleApplyTopFade(UIWindow *window, CGRect navRect,
                               BOOL active, id linkTarget) {
    if (!active) { SimpleClearTopFade(); return; }
    UICollectionView *grid =
        (SimpleFadeGrid && SimpleFadeGrid.window == window)
            ? SimpleFadeGrid : SimpleFindAppCollection(window);
    if (!grid) { SimpleClearTopFade(); return; }
    if (!SimpleTopFadeMask) SimpleTopFadeMask = [CAGradientLayer layer];
    SimpleFadeGrid = grid;
    SimpleFadeNavRect = navRect;
    SimpleFadeActive = YES;
    if (grid.layer.mask != SimpleTopFadeMask)
        grid.layer.mask = SimpleTopFadeMask;
    if (!SimpleFadeLink && linkTarget) {
        SimpleFadeLink = [CADisplayLink displayLinkWithTarget:linkTarget
                                                      selector:@selector(fadeFrame)];
        SimpleConfigureAnimationLink(SimpleFadeLink);
        [SimpleFadeLink addToRunLoop:NSRunLoop.mainRunLoop
                             forMode:NSRunLoopCommonModes];
    }
    if (linkTarget) SimpleFadeObserver = linkTarget;
    if (SimpleFadeObservedGrid != grid) {
        SimpleStopFadeObservation();
        SimpleFadeObservedGrid = grid;
        if (SimpleFadeObserver)
            [grid addObserver:SimpleFadeObserver
                forKeyPath:@"contentOffset"
                options:NSKeyValueObservingOptionNew context:NULL];
    }
    SimpleFadeHasLastOffset = NO;
    // Perf: single scroll channel -- contentOffset KVO
    // drives the fade/header synchronously with scrolling
    // (full display rate, no polling link wakeups); the
    // display link stays paused as a fallback only.
    SimpleFadeLink.paused = YES;
    SimpleRefreshTopFade();
}
static void SimpleApplyAdaptiveText(UIViewController *appList,
                                    UICollectionView *grid) {
    BOOL has = SimpleWallpaperCached != nil;
    CGFloat dim = SimpleWallpaperDim();
    BOOL dark = has && SimpleImageIsDark(SimpleWallpaperCached, dim);
    if (!has) SimpleWallpaperBandsValid = NO;
    // Cards/grid follow the below band; the fixed header
    // overrides itself with the top band.
    if (has && SimpleWallpaperBandsValid)
        dark = SimpleWallpaperBelowDark;
    UIUserInterfaceStyle style = !has
        ? UIUserInterfaceStyleUnspecified
        : (dark ? UIUserInterfaceStyleDark
                : UIUserInterfaceStyleLight);
    if (appList.overrideUserInterfaceStyle != style)
        appList.overrideUserInterfaceStyle = style;
    UIColor *primary = !has ? UIColor.labelColor
        : (dark ? UIColor.whiteColor : UIColor.blackColor);
    static UIColor *secondaryDark, *secondaryLight;
    if (!secondaryDark) {
        secondaryDark = [UIColor.whiteColor colorWithAlphaComponent:0.75];
        secondaryLight = [UIColor.blackColor colorWithAlphaComponent:0.75];
    }
    UIColor *secondary = !has ? UIColor.secondaryLabelColor
        : (dark ? secondaryDark : secondaryLight);
    if (!grid) return;
    static NSInteger appliedStyle = -2;
    static UIImage *appliedImage = nil;
    static CGFloat appliedDim = -1;
    BOOL styleChanged = appliedStyle != (NSInteger)style ||
        appliedImage != SimpleWallpaperCached ||
        fabs(appliedDim - dim) > 0.001;
    appliedStyle = (NSInteger)style;
    appliedImage = SimpleWallpaperCached;
    appliedDim = dim;
    if (!styleChanged) return;
    for (UICollectionViewCell *cell in grid.visibleCells) {
        if (!SimpleClassNameContains(cell.class, @"LCAppIconCell"))
            continue;
        for (UIView *sub in cell.contentView.subviews)
            if ([sub isKindOfClass:UILabel.class] &&
                sub != objc_getAssociatedObject(
                    cell, @selector(simpleVersionLabel)) &&
                ![((UILabel *)sub).textColor isEqual:primary])
                ((UILabel *)sub).textColor = primary;
    }
    for (NSString *kind in @[UICollectionElementKindSectionHeader,
                             UICollectionElementKindSectionFooter]) {
        for (UICollectionReusableView *view in
                [grid visibleSupplementaryViewsOfKind:kind]) {
            if (!SimpleClassNameContains(view.class,
                    @"LCAppGridLabel")) continue;
            for (UIView *sub in view.subviews) {
                if (![sub isKindOfClass:UILabel.class]) continue;
                UILabel *label = (UILabel *)sub;
                BOOL header = label.font.pointSize > 18;
                UIColor *want = header ? primary : secondary;
                if (![label.textColor isEqual:want])
                    label.textColor = want;
            }
        }
    }
}
// Batch544: core takes the app-list VC directly so the
// viewDidLoad hook can insert the wallpaper before the
// view has a window (cold start first frame); the window
// wrapper below keeps every existing call site unchanged.
static void SimpleApplyWallpaperToAppList(
        UIViewController *appList, UIWindow *window) {
    // Batch481: never leave the host window background
    // unset/black behind the clear apps page -- that is
    // what showed on return from the system before the
    // wallpaper view was reframed.
    if (window && ![window.backgroundColor
            isEqual:UIColor.systemBackgroundColor])
        window.backgroundColor = UIColor.systemBackgroundColor;
    if (!appList.isViewLoaded) return;
    if (!SimpleWallpaperLoaded) {
        SimpleWallpaperLoaded = YES;
        SimpleWallpaperCached = SimpleLoadWallpaperImage();
    }
    UICollectionView *grid = window
        ? SimpleFindAppCollection(window) : nil;
    if (!grid) {
        NSMutableArray<UIView *> *all = [NSMutableArray array];
        SimpleCollectViews(appList.view, all);
        for (UIView *view in all)
            if ([view isKindOfClass:UICollectionView.class]) {
                grid = (UICollectionView *)view;
                break;
            }
    }
    if (!SimpleWallpaperCached) {
        [SimpleWallpaperView removeFromSuperview];
        SimpleWallpaperView = nil; SimpleWallpaperDimView = nil;
        SimpleApplyAdaptiveText(appList, grid);
        return;
    }
    if (!SimpleWallpaperView) {
        SimpleWallpaperView = [UIImageView new];
        SimpleWallpaperView.contentMode = UIViewContentModeScaleToFill;
        SimpleWallpaperView.clipsToBounds = YES;
        SimpleWallpaperView.userInteractionEnabled = NO;
        SimpleWallpaperView.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        SimpleWallpaperDimView = [UIView new];
        SimpleWallpaperDimView.backgroundColor = UIColor.blackColor;
        SimpleWallpaperDimView.userInteractionEnabled = NO;
        SimpleWallpaperDimView.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [SimpleWallpaperView addSubview:SimpleWallpaperDimView];
    }
    if (SimpleWallpaperView.contentMode != UIViewContentModeScaleToFill)
        SimpleWallpaperView.contentMode = UIViewContentModeScaleToFill;
    if (SimpleWallpaperView.image != SimpleWallpaperCached)
        SimpleWallpaperView.image = SimpleWallpaperCached;
    CGFloat dim = SimpleWallpaperDim();
    CGFloat alpha = MIN(MAX(dim, 0), 0.6);
    if (fabs(SimpleWallpaperDimView.alpha - alpha) > 0.001)
        SimpleWallpaperDimView.alpha = alpha;
    if (SimpleWallpaperView.superview != appList.view)
        [appList.view insertSubview:SimpleWallpaperView atIndex:0];
    if (!CGRectEqualToRect(SimpleWallpaperView.frame, appList.view.bounds))
        SimpleWallpaperView.frame = appList.view.bounds;
    if (!CGRectEqualToRect(SimpleWallpaperDimView.frame, SimpleWallpaperView.bounds))
        SimpleWallpaperDimView.frame = SimpleWallpaperView.bounds;
    if (![appList.view.backgroundColor isEqual:UIColor.clearColor])
        appList.view.backgroundColor = UIColor.clearColor;
    if (grid && ![grid.backgroundColor isEqual:UIColor.clearColor])
        grid.backgroundColor = UIColor.clearColor;
    SimpleApplyAdaptiveText(appList, grid);
}
static void SimpleApplyWallpaper(UIWindow *window) {
    if (!window) return;
    SimpleApplyWallpaperToAppList(
        SimpleFindAppListVC(window.rootViewController),
        window);
}
static NSInteger SimpleWallpaperFileState = -1;
static void SimpleSaveWallpaper(UIImage *image, CGFloat dim) {
    SimpleWallpaperLoaded = YES;
    SimpleWallpaperCached = image;
    SimpleWallpaperFileState = image ? 1 : 0;
    SimpleWallpaperDimCached = dim;
    [NSUserDefaults.standardUserDefaults setDouble:dim forKey:@"SimpleWallpaperDim"];
    if (image) {
        NSString *path = SimpleWallpaperPath();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [UIImageJPEGRepresentation(image, 0.9) writeToFile:path atomically:YES];
        });
    } else {
        [NSFileManager.defaultManager removeItemAtPath:SimpleWallpaperPath() error:nil];
        [SimpleWallpaperView removeFromSuperview];
        SimpleWallpaperView = nil; SimpleWallpaperDimView = nil;
    }
}

@interface SimpleWallpaperEditorVC : UIViewController <UIScrollViewDelegate>
@property (nonatomic, strong) UIImage *image;
@property (nonatomic) CGFloat dim;
@property (nonatomic, copy) void (^onDone)(UIImage *image, CGFloat dim, BOOL clear);
@end
@implementation SimpleWallpaperEditorVC {
    UIScrollView *_scroll;
    UIImageView *_imageView;
    UIView *_dimView;
    UISlider *_slider;
    BOOL _laidOut;
    BOOL _finishing;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    UIImage *src = self.image;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIGraphicsImageRendererFormat *normFormat =
            [UIGraphicsImageRendererFormat defaultFormat];
        normFormat.scale = src.scale;
        UIGraphicsImageRenderer *norm = [[UIGraphicsImageRenderer alloc]
            initWithSize:src.size format:normFormat];
        UIImage *normalized = [norm imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [src drawInRect:CGRectMake(0, 0, src.size.width, src.size.height)];
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakSelf || weakSelf.image != src) return;
            weakSelf.image = normalized;
        });
    });
    _scroll = [UIScrollView new];
    _scroll.delegate = self;
    _scroll.minimumZoomScale = 1;
    _scroll.maximumZoomScale = 4;
    _scroll.showsHorizontalScrollIndicator = NO;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.bouncesZoom = YES;
    [self.view addSubview:_scroll];
    _imageView = [[UIImageView alloc] initWithImage:self.image];
    _imageView.contentMode = UIViewContentModeScaleToFill;
    [_scroll addSubview:_imageView];
    _dimView = [UIView new];
    _dimView.backgroundColor = UIColor.blackColor;
    _dimView.userInteractionEnabled = NO;
    _dimView.alpha = self.dim;
    [self.view addSubview:_dimView];
    UIButton *cancel = [self barButton:@"取消" action:@selector(cancelTapped)];
    UIButton *done = [self barButton:@"完成" action:@selector(doneTapped)];
    UILabel *title = [UILabel new];
    title.text = @"编辑壁纸";
    title.textColor = UIColor.whiteColor;
    title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleHeadline] scaledFontForFont:[UIFont boldSystemFontOfSize:17]];
    title.adjustsFontForContentSizeCategory = YES;
    title.textAlignment = NSTextAlignmentCenter;
    cancel.tag = 1; done.tag = 2; title.tag = 3;
    [self.view addSubview:cancel]; [self.view addSubview:done]; [self.view addSubview:title];
    UILabel *dimLabel = [UILabel new];
    dimLabel.text = @"暗化";
    dimLabel.textColor = UIColor.whiteColor;
    dimLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:14]];
    dimLabel.adjustsFontForContentSizeCategory = YES;
    dimLabel.tag = 4;
    [self.view addSubview:dimLabel];
    _slider = [UISlider new];
    _slider.minimumValue = 0; _slider.maximumValue = 0.6; _slider.value = self.dim;
    [_slider addTarget:self action:@selector(sliderChanged)
      forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:_slider];
    UIButton *clear = [self barButton:@"恢复默认" action:@selector(clearTapped)];
    clear.tag = 5;
    [self.view addSubview:clear];
}
- (UIButton *)barButton:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:17]];
    b.titleLabel.adjustsFontForContentSizeCategory = YES;
    b.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.35];
    b.layer.cornerRadius = 18;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    CGFloat top = self.view.safeAreaInsets.top + 8;
    CGFloat bottom = b.size.height - self.view.safeAreaInsets.bottom - 16;
    _scroll.frame = b;
    _dimView.frame = b;
    [self.view viewWithTag:1].frame = CGRectMake(16, top, 72, 36);
    [self.view viewWithTag:2].frame = CGRectMake(b.size.width - 88, top, 72, 36);
    [self.view viewWithTag:3].frame = CGRectMake(96, top, b.size.width - 192, 36);
    [self.view viewWithTag:4].frame = CGRectMake(16, bottom - 36, 44, 36);
    _slider.frame = CGRectMake(64, bottom - 36, b.size.width - 64 - 116, 36);
    [self.view viewWithTag:5].frame = CGRectMake(b.size.width - 108, bottom - 36, 92, 36);
    if (!_laidOut && b.size.width > 0 && self.image.size.width > 0) {
        _laidOut = YES;
        CGFloat scale = MAX(b.size.width / self.image.size.width,
                            b.size.height / self.image.size.height);
        CGSize size = CGSizeMake(self.image.size.width * scale,
                                 self.image.size.height * scale);
        _imageView.frame = CGRectMake(0, 0, size.width, size.height);
        _scroll.contentSize = size;
        _scroll.contentOffset = CGPointMake((size.width - b.size.width) / 2,
                                            (size.height - b.size.height) / 2);
    }
}
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView { return _imageView; }
- (void)sliderChanged { self.dim = _slider.value; _dimView.alpha = self.dim; }
- (void)cancelTapped { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)clearTapped {
    void (^done)(UIImage *, CGFloat, BOOL) = self.onDone;
    [self dismissViewControllerAnimated:YES completion:^{ if (done) done(nil, 0, YES); }];
}
- (void)doneTapped {
    if (_finishing) return;
    if (self.image.imageOrientation != UIImageOrientationUp) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf doneTapped];
        });
        return;
    }
    _finishing = YES;
    CGFloat baseScale = _imageView.bounds.size.width / self.image.size.width;
    CGFloat z = _scroll.zoomScale;
    if (baseScale <= 0 || z <= 0) { _finishing = NO; return; }
    CGRect crop = CGRectMake(_scroll.contentOffset.x / (baseScale * z),
                             _scroll.contentOffset.y / (baseScale * z),
                             self.view.bounds.size.width / (baseScale * z),
                             self.view.bounds.size.height / (baseScale * z));
    crop.size.width = MIN(crop.size.width, self.image.size.width);
    crop.size.height = MIN(crop.size.height, self.image.size.height);
    crop.origin.x = MIN(MAX(crop.origin.x, 0),
                        self.image.size.width - crop.size.width);
    crop.origin.y = MIN(MAX(crop.origin.y, 0),
                        self.image.size.height - crop.size.height);
    UIImage *source = self.image;
    CGSize out = self.view.bounds.size;
    CGFloat displayScale = self.view.traitCollection.displayScale;
    void (^done)(UIImage *, CGFloat, BOOL) = self.onDone;
    CGFloat dim = self.dim;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGFloat sc = source.scale;
        CGRect pixelCrop = CGRectIntegral(CGRectMake(crop.origin.x * sc,
                                                     crop.origin.y * sc,
                                                     crop.size.width * sc,
                                                     crop.size.height * sc));
        pixelCrop = CGRectIntersection(pixelCrop,
            CGRectMake(0, 0, CGImageGetWidth(source.CGImage),
                       CGImageGetHeight(source.CGImage)));
        UIImage *result = source;
        CGImageRef cg = source.CGImage ?
            CGImageCreateWithImageInRect(source.CGImage, pixelCrop) : NULL;
        if (cg) {
            UIImage *cropped = [UIImage imageWithCGImage:cg scale:sc
                                             orientation:UIImageOrientationUp];
            CGImageRelease(cg);
            UIGraphicsImageRendererFormat *format =
                [UIGraphicsImageRendererFormat defaultFormat];
            format.scale = displayScale > 0 ? displayScale : sc;
            UIGraphicsImageRenderer *renderer =
                [[UIGraphicsImageRenderer alloc] initWithSize:out format:format];
            result = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [cropped drawInRect:CGRectMake(0, 0, out.width, out.height)];
            }];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf dismissViewControllerAnimated:YES completion:^{
                if (done) done(result, dim, NO);
            }];
        });
    });
}
@end

@interface SimplePrivacyTarget : NSObject
    <PHPickerViewControllerDelegate>
+ (instancetype)shared;
- (void)shieldTapped;
- (void)checkPendingPrivacyOpen;
- (void)chooseWallpaper;
- (void)resetWallpaper;
- (void)renameCustomAppForKey:(NSString *)key
                 originalName:(NSString *)originalName;
- (void)changeCustomIconForKey:(NSString *)key;
- (void)restoreCustomAppForKey:(NSString *)key;
- (void)uninstallAppForKey:(NSString *)key
             originalName:(NSString *)originalName;
- (void)tick;
- (void)fadeFrame;
- (void)memoryWarning;
- (void)tabSelectionChanged:(NSNotification *)note;
- (void)appListDidChange:(NSNotification *)note;
@end
static UIBarButtonItem *SimpleWallpaperItem = nil;
static UIBarButtonItem *SimpleOverflowItem = nil;
static NSString *SimpleOverflowMenuSignature = nil;
static UIBarButtonItemGroup *SimplePrivacyGroup = nil;
static NSArray<UIBarButtonItem *> *SimpleLeftOverflow = nil;
static NSArray<UIBarButtonItem *> *SimpleRightOverflow = nil;
// Batch484 (user: 有时候添加应用会消失): the host replaces
// the add item with a spinner while installing (and drops
// it entirely in multi-LC status), and the left/right
// setters are written separately, so a side write that
// lands while the editing flag is stale used to clear the
// other side. Cache the last real add/edit items and
// reinsert them whenever a transform comes back without
// them, so the entries never vanish from the menu.
static UIBarButtonItem *SimpleCachedAddItem = nil;
static UIBarButtonItem *SimpleCachedEditItem = nil;
static BOOL SimpleApplyingToolbar = NO;
static BOOL SimpleAppListEditing = NO;
static BOOL SimpleEditEntryAllowed = NO;
static NSUInteger SimpleEditExitGeneration = 0;
static Class SimpleIconCellClass = Nil;
static BOOL SimpleEditingNow(void) {
    if (SimpleAppListVCRef && SimpleAppListVCRef.isEditing) return YES;
    return SimpleAppListEditing;
}
static void SimpleSyncEditingState(void) {
    if (SimpleAppListVCRef && !SimpleAppListVCRef.isEditing &&
        !SimpleAppListVCRef.presentedViewController)
        SimpleAppListEditing = NO;
}
static BOOL SimpleIsIconCell(UIView *view) {
    if (!SimpleIconCellClass)
        SimpleIconCellClass = SimpleHostClass(@"LCAppIconCell");
    if (SimpleIconCellClass)
        return [view isKindOfClass:SimpleIconCellClass];
    return SimpleClassNameContains(view.class, @"LCAppIconCell");
}
static void SimpleClearCellJiggle(UICollectionViewCell *cell) {
    if (!cell) return;
    [cell.contentView.layer removeAnimationForKey:@"LCEditLayout"];
    [cell.layer removeAnimationForKey:@"LCEditLayout"];
    if ([cell respondsToSelector:@selector(setEditingLayout:)])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(
            cell, @selector(setEditingLayout:), NO);
    else {
        @try { [cell setValue:@NO forKey:@"editingLayout"]; }
        @catch (NSException *e) {}
    }
}
static void SimpleClearAllJiggle(UIView *root) {
    if (!root) return;
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(root, all);
    for (UIView *view in all)
        if (SimpleIsIconCell(view))
            SimpleClearCellJiggle((UICollectionViewCell *)view);
}
// Batch479: jiggle is only (re)applied by the host when
// editing starts or a cell is dequeued. A category reload,
// or leaving to a guest and coming back, dropped the
// animation while editing stayed on (no jiggle, still
// editing). Residently re-apply it to visible icon cells
// whenever editing is on and the animation is missing.
static void SimpleEnsureCellJiggle(UICollectionViewCell *cell) {
    if (!cell || cell.hidden || cell.alpha < 0.1) return;
    if (!SimpleEditingNow()) return;
    if ([cell.contentView.layer animationForKey:@"LCEditLayout"])
        return;
    if ([cell respondsToSelector:@selector(setEditingLayout:)])
        ((void (*)(id, SEL, BOOL))objc_msgSend)(
            cell, @selector(setEditingLayout:), YES);
}
static IMP SimpleOrigSetLeftItems = NULL;
static IMP SimpleOrigSetRightItems = NULL;
static IMP SimpleOrigSetLeftItem = NULL;
static IMP SimpleOrigSetRightItem = NULL;
static IMP SimpleOrigSetLeadingGroups = NULL;
static IMP SimpleOrigSetTrailingGroups = NULL;
static IMP SimpleOrigLabelSetText = NULL;
static Class SimpleGridLabelClass = Nil;

static NSMutableDictionary<NSString *, NSMutableDictionary *> *SimpleCustomApps = nil;
static NSCache<NSString *, UIImage *> *SimpleCustomIconCache = nil;
static NSInteger SimplePickerMode = 0; // 0 wallpaper, 1 app icon
static NSString *SimpleIconEditKey = nil;
static NSString *SimpleCustomPlistPath(void) {
    return [SimpleSupportDir()
        stringByAppendingPathComponent:@"customApps.plist"];
}
static NSMutableDictionary *SimpleCustomLoad(void) {
    if (!SimpleCustomApps) {
        SimpleCustomApps = [NSMutableDictionary dictionary];
        NSDictionary *raw = [NSDictionary
            dictionaryWithContentsOfFile:SimpleCustomPlistPath()];
        for (NSString *key in raw ?: @{}) {
            id entry = raw[key];
            if ([entry isKindOfClass:NSDictionary.class])
                SimpleCustomApps[key] = [entry mutableCopy];
        }
        SimpleCustomIconCache = [NSCache new];
        SimpleCustomIconCache.countLimit = 64;
        SimpleCustomIconCache.totalCostLimit = 32 * 1024 * 1024;
    }
    return SimpleCustomApps;
}
static void SimpleCustomSave(void) {
    SimpleCustomGeneration++;
    SimpleWritePlistAsync([SimpleCustomLoad() copy],
                          SimpleCustomPlistPath());
}
static NSString *SimpleCustomIconFileName(NSString *key) {
    const unsigned char *bytes =
        (const unsigned char *)key.UTF8String;
    unsigned long long hash = 1469598103934665603ULL;
    for (NSUInteger i = 0; bytes && bytes[i]; i++) {
        hash ^= bytes[i];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%016llx.jpg", hash];
}
static NSString *SimpleCustomIconPath(NSString *fileName) {
    if (!SimpleSafePathComponent(fileName)) return nil;
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dir = [[SimpleSupportDir()
            stringByAppendingPathComponent:@"icons"] copy];
        [NSFileManager.defaultManager createDirectoryAtPath:dir
            withIntermediateDirectories:YES attributes:nil error:nil];
    });
    return SimpleValidatedChildPath(dir, fileName);
}
static UIImage *SimpleCustomIconImage(NSString *key) {
    NSDictionary *entry = SimpleCustomLoad()[key];
    NSString *file = entry[@"icon"];
    if (![file isKindOfClass:NSString.class] || !file.length)
        return nil;
    UIImage *cached = [SimpleCustomIconCache objectForKey:key];
    if (cached) return cached;
    // Perf: negative cache so a missing icon file is not
    // re-decoded on every layout; custom generation
    // changes (icon set/restore) clear it via the stamp.
    static NSMutableDictionary<NSString *, NSNumber *> *missAt;
    if (!missAt) missAt = [NSMutableDictionary dictionary];
    NSNumber *missed = missAt[key];
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (missed && now - missed.doubleValue < 5.0) return nil;
    NSString *path = SimpleCustomIconPath(file);
    if (!path) return nil;
    UIImage *image = [UIImage imageWithContentsOfFile:path];
    if (image) {
        CGFloat scale = image.scale;
        NSUInteger cost = (NSUInteger)(image.size.width * scale *
            image.size.height * scale * 4);
        [SimpleCustomIconCache setObject:image forKey:key
                                    cost:cost];
        [missAt removeObjectForKey:key];
    } else {
        if (missAt.count > 256) [missAt removeAllObjects];
        missAt[key] = @(now);
    }
    return image;
}
static UILabel *SimpleCellNameLabel(UICollectionViewCell *cell) {
    UILabel *cached = objc_getAssociatedObject(
        cell, @selector(simpleNameLabelRef));
    if (cached && cached.superview == cell.contentView)
        return cached;
    UILabel *version = objc_getAssociatedObject(
        cell, @selector(simpleVersionLabel));
    for (UIView *sub in cell.contentView.subviews)
        if ([sub isKindOfClass:UILabel.class] && sub != version) {
            objc_setAssociatedObject(cell,
                @selector(simpleNameLabelRef), sub,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return (UILabel *)sub;
        }
    return nil;
}
static UIImageView *SimpleCellIconView(UICollectionViewCell *cell) {
    UIImageView *cached = objc_getAssociatedObject(
        cell, @selector(simpleIconViewRef));
    if (cached && cached.superview == cell.contentView)
        return cached;
    for (UIView *sub in cell.contentView.subviews)
        if ([sub isKindOfClass:UIImageView.class]) {
            objc_setAssociatedObject(cell,
                @selector(simpleIconViewRef), sub,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return (UIImageView *)sub;
        }
    return nil;
}
// Batch518 (user: 自定义标签每次进入先显示原标签):
// identity comes from the official model cache and
// the persisted grid order first; the host's private
// groups KVC (unreadable on device, 5s global
// throttle on failure) is only a last resort.
static void SimpleRefreshModelCache(BOOL force);
static NSString *SimpleModelKeyForDisplayName(NSString *display);
static NSArray<NSString *> *SimpleFilteredGridOrderKeys(BOOL hidden);
static NSTimeInterval SimpleGroupsKVCNextTry = 0;
static id SimpleCellModel(UICollectionViewCell *cell,
                          UICollectionView *collection) {
    if (!cell || NSDate.timeIntervalSinceReferenceDate <
            SimpleGroupsKVCNextTry) return nil;
    if (!collection) {
        for (UIView *v = cell.superview; v; v = v.superview)
            if ([v isKindOfClass:UICollectionView.class]) {
                collection = (UICollectionView *)v; break;
            }
    }
    NSIndexPath *indexPath = collection
        ? [collection indexPathForCell:cell] : nil;
    if (!indexPath || !collection.delegate) return nil;
    @try {
        id groups = [(id)collection.delegate valueForKey:@"groups"];
        if ([groups isKindOfClass:NSArray.class] &&
            indexPath.section >= 0 &&
            indexPath.section < (NSInteger)[groups count]) {
            id section = groups[indexPath.section];
            if ([section isKindOfClass:NSArray.class] &&
                indexPath.item >= 0 &&
                indexPath.item < (NSInteger)[section count]) {
                id candidate = section[indexPath.item];
                if (candidate && candidate != NSNull.null) {
                    SimpleGroupsKVCNextTry = 0;
                    return candidate;
                }
            }
        }
    } @catch (NSException *e) {}
    SimpleGroupsKVCNextTry =
        NSDate.timeIntervalSinceReferenceDate + 5.0;
    return nil;
}
static NSString *SimpleResolveCellKey(UICollectionViewCell *cell,
        UICollectionView *collection, NSString **originalName) {
    if (!cell) { if (originalName) *originalName = nil; return nil; }
    if (!collection) {
        for (UIView *v = cell.superview; v; v = v.superview)
            if ([v isKindOfClass:UICollectionView.class]) {
                collection = (UICollectionView *)v; break;
            }
    }
    NSString *key = nil, *original = nil;
    // Perf: identity cache -- same indexPath, same grid
    // order generation, and the label still shows the
    // original or applied custom name. A reorder changes
    // the label text (host reconfigures) or the
    // generation (edit exit), so stale identity is caught.
    NSIndexPath *identityIP = collection
        ? [collection indexPathForCell:cell] : nil;
    if (identityIP) {
        NSString *cachedKey = objc_getAssociatedObject(
            cell, @selector(simpleCustomKey));
        NSIndexPath *cachedIP = objc_getAssociatedObject(
            cell, @selector(simpleIdentityIndexPath));
        NSNumber *cachedGen = objc_getAssociatedObject(
            cell, @selector(simpleIdentityGeneration));
        if (cachedKey.length &&
            [cachedIP isEqual:identityIP] &&
            cachedGen.unsignedIntegerValue ==
                SimpleGridOrderGeneration) {
            UILabel *label = SimpleCellNameLabel(cell);
            NSString *applied = objc_getAssociatedObject(
                cell, @selector(simpleCustomAppliedLabel));
            NSString *knownOriginal = objc_getAssociatedObject(
                cell, @selector(simpleCustomOriginal));
            if (!label.text.length ||
                [label.text isEqualToString:applied] ||
                [label.text isEqualToString:knownOriginal]) {
                if (originalName) *originalName = knownOriginal;
                return cachedKey;
            }
        }
    }
    key = SimpleGridOrderKeyForCell(cell, collection);
    if (!key.length) {
        UILabel *nameLabel = SimpleCellNameLabel(cell);
        NSString *applied = objc_getAssociatedObject(
            cell, @selector(simpleCustomAppliedLabel));
        if (nameLabel.text.length &&
            ![nameLabel.text isEqualToString:applied]) {
            key = SimpleModelKeyForDisplayName(nameLabel.text);
            if (key.length) original = nameLabel.text;
        }
    }
    if (!key.length) {
        id model = SimpleCellModel(cell, collection);
        if (model) key = SimpleModelKey(model, &original);
    }
    if (!key.length) {
        NSString *cachedKey = objc_getAssociatedObject(
            cell, @selector(simpleCustomKey));
        if (cachedKey.length && [cachedKey containsString:@"|"]) {
            (void)SimpleGridOrderKeys(NO);
            (void)SimpleGridOrderKeys(YES);
            BOOL known =
                [SimpleGridOrderKeySets[NO] containsObject:cachedKey] ||
                [SimpleGridOrderKeySets[YES] containsObject:cachedKey];
            if (known) key = cachedKey;
        }
    }
    if (!original.length && key.length)
        original = SimpleCapturedDisplayByKey[key];
    if (!original.length) {
        NSString *applied = objc_getAssociatedObject(
            cell, @selector(simpleCustomAppliedLabel));
        UILabel *label = SimpleCellNameLabel(cell);
        if (label.text.length && ![label.text isEqualToString:applied])
            original = label.text;
        else
            original = objc_getAssociatedObject(
                cell, @selector(simpleCustomOriginal));
    }
    if (key.length) {
        objc_setAssociatedObject(cell, @selector(simpleCustomKey),
            key, OBJC_ASSOCIATION_COPY_NONATOMIC);
        if (identityIP) {
            objc_setAssociatedObject(cell,
                @selector(simpleIdentityIndexPath), identityIP,
                OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(cell,
                @selector(simpleIdentityGeneration),
                @(SimpleGridOrderGeneration),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (original.length) {
            objc_setAssociatedObject(cell,
                @selector(simpleCustomOriginal), original,
                OBJC_ASSOCIATION_COPY_NONATOMIC);
            SimpleCaptureIdentity(key, original);
        }
    }
    if (originalName) *originalName = original;
    return key;
}
// Batch499: the hidden section sits directly under the
// fixed header, in the wallpaper's top band, while the
// normal cards live in the below band. Colouring hidden
// cards by the below band put white text on the light
// top background (unreadable in the video). Section 1
// follows the top band, section 0 the below band --
// each group by the background it actually sits on.
static BOOL SimpleCellDarkForSection(NSInteger section) {
    if (!SimpleWallpaperBandsValid) return SimpleWallpaperDark;
    return section == 1 ? SimpleWallpaperTopDark
                        : SimpleWallpaperBelowDark;
}
// Batch506: one colour per band (see above); a cell's
// band is its section only, never its scroll position.
static BOOL SimpleCellDarkForCell(UICollectionViewCell *cell,
                                  UICollectionView *collection);
static UIColor *SimpleCellPrimaryTextColorForCell(
        UICollectionViewCell *cell,
        UICollectionView *collection) {
    if (!SimpleWallpaperCached) return UIColor.labelColor;
    return SimpleCellDarkForCell(cell, collection)
        ? UIColor.whiteColor : UIColor.blackColor;
}
static NSInteger SimpleCellSection(UICollectionViewCell *cell,
                                   UICollectionView *collection) {
    if (!collection) {
        for (UIView *v = cell.superview; v; v = v.superview)
            if ([v isKindOfClass:UICollectionView.class]) {
                collection = (UICollectionView *)v; break;
            }
    }
    NSIndexPath *ip = collection
        ? [collection indexPathForCell:cell] : nil;
    return ip ? ip.section : 0;
}
static BOOL SimpleCellDarkForCell(UICollectionViewCell *cell,
                                  UICollectionView *collection) {
    return SimpleCellDarkForSection(
        SimpleCellSection(cell, collection));
}
static void SimpleForceCellIcon64(UICollectionViewCell *cell) {
    if (SimpleCurrentColumns != 4 && !SimpleTwoColumnDisplay())
        return;
    UIImageView *icon = SimpleCellIconView(cell);
    if (!icon || CGRectIsEmpty(icon.frame)) return;
    if (fabs(icon.frame.size.width - 64) < 0.5 &&
        fabs(icon.frame.size.height - 64) < 0.5) return;
    CGRect frame = icon.frame;
    frame.origin.x = CGRectGetMidX(frame) - 32;
    frame.size = CGSizeMake(64, 64);
    icon.frame = frame;
}

static NSString *SimpleVersionForKey(NSString *key);
// Batch487 (user: 一行两列用这个显示方案, 显示用影的
// 玻璃效果; shot = Ying two-column glass cards): the
// two-column scheme is no longer a bare icon+caption at
// two columns -- each app is a Ying glass card, icon
// left, name + version right. Glass is the Ying recipe
// verbatim (LCDGlassView): single UIGlassEffect Clear,
// no self-drawn rim (system edge is the one contour),
// folder/Dock top/bottom white 1pt edge, shadow radius
// 6 offset y2, continuous corners. Batch490 (user:
// 图标玻璃再透点): effect alpha 0.85, veil tint removed,
// edge white 0.55, shadow dark 0.22 / light 0.06.
// Batch492 (user: 底再透一点): effect alpha 0.50, edge
// white 0.25, shadow dark 0.10 / light 0.03.
// Reduce Transparency: solid veil, effect hidden.
@interface SimpleGlassCardView : UIView
- (void)simpleApplyDark:(BOOL)dark radius:(CGFloat)radius;
@end
@implementation SimpleGlassCardView {
    UIView *_veil;
    UIVisualEffectView *_effect;
    CAGradientLayer *_edge;
    BOOL _systemGlass;
    BOOL _dark;
    BOOL _reduce;
    CGFloat _radius;
    CGRect _laidBounds;
    CGFloat _laidRadius;
    BOOL _laidValid;
    CAShapeLayer *_edgeMask;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.clipsToBounds = NO;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.contentsScale = UIScreen.mainScreen.scale;
        _veil = [UIView new];
        _veil.userInteractionEnabled = NO;
        // Batch490 (user: 图标玻璃再透点): no veil tint
        // under the clear glass.
        _veil.backgroundColor = UIColor.clearColor;
        [self addSubview:_veil];
        UIVisualEffect *effect = nil;
        {
            static Class glassCls;
            static BOOL glassTried = NO;
            if (!glassTried) {
                glassTried = YES;
                glassCls = NSClassFromString(@"UIGlassEffect");
            }
            if (glassCls &&
                [glassCls respondsToSelector:
                    @selector(effectWithStyle:)]) {
                effect = [glassCls effectWithStyle:1]; // clear
                @try {
                    [effect setValue:nil forKey:@"tintColor"];
                } @catch (NSException *e) {}
                _systemGlass = YES;
            }
        }
        if (!effect)
            effect = [UIBlurEffect effectWithStyle:
                UIBlurEffectStyleSystemUltraThinMaterial];
        _effect = [[UIVisualEffectView alloc]
            initWithEffect:effect];
        _effect.userInteractionEnabled = NO;
        [self addSubview:_effect];
        // Folder/Dock edge: 1pt stroke on the exact
        // bounds contour, vertical gradient white 0.80
        // top/bottom, clear sides.
        _edge = [CAGradientLayer layer];
        _edge.startPoint = CGPointMake(0.5, 0);
        _edge.endPoint = CGPointMake(0.5, 1);
        CGColorRef w = [UIColor colorWithWhite:1
            alpha:0.25].CGColor;
        CGColorRef c = UIColor.clearColor.CGColor;
        _edge.colors = @[(__bridge id)w, (__bridge id)c,
            (__bridge id)c, (__bridge id)w];
        _edge.locations = @[@0, @0.22, @0.78, @1];
        [self.layer addSublayer:_edge];
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.03;
        self.layer.shadowRadius = 6;
        self.layer.shadowOffset = CGSizeMake(0, 2);
    }
    return self;
}
- (void)simpleApplyDark:(BOOL)dark radius:(CGFloat)radius {
    BOOL reduce = UIAccessibilityIsReduceTransparencyEnabled();
    if (_dark == dark && _reduce == reduce &&
        fabs(_radius - radius) < 0.01 && _laidValid)
        return;
    _dark = dark;
    _reduce = reduce;
    _radius = radius;
    self.layer.cornerRadius = radius;
    self.layer.shadowOpacity = dark ? 0.10 : 0.03;
    _veil.backgroundColor = reduce
        ? (dark ? [UIColor colorWithWhite:0.14 alpha:0.96]
                : [UIColor colorWithWhite:0.96 alpha:0.96])
        : UIColor.clearColor;
    _effect.hidden = reduce;
    // Batch492 (user: 底再透一点): clear glass at 0.50
    // so more wallpaper shows through the card.
    _effect.alpha = 0.50;
    _laidValid = NO;
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (CGRectIsEmpty(self.bounds)) {
        _edge.hidden = YES;
        return;
    }
    _edge.hidden = NO;
    if (_laidValid &&
        CGRectEqualToRect(_laidBounds, self.bounds) &&
        fabs(_laidRadius - _radius) < 0.01)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.shadowPath = [UIBezierPath
        bezierPathWithRoundedRect:self.bounds
        cornerRadius:_radius].CGPath;
    _veil.frame = self.bounds;
    _veil.layer.cornerRadius = _radius;
    _veil.layer.cornerCurve = kCACornerCurveContinuous;
    _veil.clipsToBounds = YES;
    _effect.frame = self.bounds;
    if (_systemGlass) {
        {
            static Class cfgCls, radCls;
            static BOOL cornerClassesTried = NO;
            if (!cornerClassesTried) {
                cornerClassesTried = YES;
                cfgCls = NSClassFromString(
                    @"UICornerConfiguration");
                radCls = NSClassFromString(@"UICornerRadius");
            }
            if (cfgCls && radCls &&
                [cfgCls respondsToSelector:
                    @selector(configurationWithUniformRadius:)]) {
                id rad = [radCls performSelector:
                    @selector(fixedRadius:)
                    withObject:@(_radius)];
                id cfg = [cfgCls performSelector:
                    @selector(configurationWithUniformRadius:)
                    withObject:rad];
                @try { [_effect setValue:cfg
                    forKey:@"cornerConfiguration"]; }
                @catch (NSException *e) {}
            }
        }
        _effect.clipsToBounds = NO;
        _effect.layer.cornerRadius = 0;
    } else {
        _effect.clipsToBounds = YES;
        _effect.layer.cornerRadius = _radius;
        _effect.layer.cornerCurve = kCACornerCurveContinuous;
    }
    _edge.frame = self.bounds;
    if (!_edgeMask) {
        _edgeMask = [CAShapeLayer layer];
        _edgeMask.fillColor = UIColor.clearColor.CGColor;
        _edgeMask.strokeColor = UIColor.whiteColor.CGColor;
        _edgeMask.lineWidth = 1;
    }
    _edgeMask.frame = self.bounds;
    _edgeMask.path = [UIBezierPath
        bezierPathWithRoundedRect:
            CGRectInset(self.bounds, 0.5, 0.5)
        cornerRadius:MAX(_radius - 0.5, 0)].CGPath;
    if (_edge.mask != _edgeMask) _edge.mask = _edgeMask;
    [CATransaction commit];
    _laidBounds = self.bounds;
    _laidRadius = _radius;
    _laidValid = YES;
}
@end
static void SimpleApplyTwoColumnCard(UICollectionViewCell *cell,
                                     UICollectionView *collection) {
    if (!cell) return;
    SimpleGlassCardView *card = objc_getAssociatedObject(
        cell, @selector(simpleGlassCard));
    UILabel *version = objc_getAssociatedObject(
        cell, @selector(simpleVersionLabel));
    UILabel *name = SimpleCellNameLabel(cell);
    UIImageView *icon = SimpleCellIconView(cell);
    if (!SimpleTwoColumnDisplay()) {
        // Perf: hidden glass cards are truly removed in
        // standard mode (no effect view in the tree);
        // associated objects keep them for re-adding.
        if (card.superview) [card removeFromSuperview];
        if (version.superview) [version removeFromSuperview];
        if (name && name.textAlignment != NSTextAlignmentCenter)
            name.textAlignment = NSTextAlignmentCenter;
        return;
    }
    if (!icon || !name || CGRectIsEmpty(cell.bounds)) return;
    if (!card) {
        card = [[SimpleGlassCardView alloc]
            initWithFrame:CGRectZero];
        objc_setAssociatedObject(cell,
            @selector(simpleGlassCard), card,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (card.superview != cell.contentView)
        [cell.contentView insertSubview:card atIndex:0];
    if (!version) {
        version = [UILabel new];
        version.adjustsFontSizeToFitWidth = YES;
        version.minimumScaleFactor = 0.85;
        version.lineBreakMode = NSLineBreakByTruncatingTail;
        objc_setAssociatedObject(cell,
            @selector(simpleVersionLabel), version,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (version.superview != cell.contentView)
        [cell.contentView addSubview:version];
    // Batch492 (user: 图标组高改68,内容自适应显示):
    // card height is 68 inside the 76pt row (8pt gap),
    // inset 6 horizontally so cards sit 16pt from the
    // screen edge with a 12pt column gap. Content
    // scales with the card: icon, fonts, padding and
    // radius all derive from the card height, and the
    // name/version block centres itself, so nothing is
    // pinned to the old 92pt card metrics.
    CGRect bounds = cell.contentView.bounds;
    CGFloat cardH = MIN(68, MAX(0, bounds.size.height - 8));
    CGRect cardFrame = CGRectMake(6,
        (bounds.size.height - cardH) / 2,
        MAX(0, bounds.size.width - 12), cardH);
    if (!CGRectEqualToRect(card.frame, cardFrame))
        card.frame = cardFrame;
    if (card.hidden) card.hidden = NO;
    BOOL dark = SimpleWallpaperCached
        ? SimpleCellDarkForCell(cell, collection)
        : cell.traitCollection.userInterfaceStyle ==
              UIUserInterfaceStyleDark;
    [card simpleApplyDark:dark radius:cardH * 0.25];
    // Icon left, sized to the card (44 at card 68),
    // vertically centred; never wider than the card
    // can hold beside the text.
    CGFloat iconSide = floor(MIN(64, MAX(40, cardH - 24)));
    iconSide = MIN(iconSide,
        MAX(32, cardFrame.size.width * 0.42));
    CGFloat pad = MAX(10, cardH * 0.15);
    CGRect iconFrame = CGRectMake(
        CGRectGetMinX(cardFrame) + pad,
        CGRectGetMidY(cardFrame) - iconSide / 2,
        iconSide, iconSide);
    if (!CGRectEqualToRect(icon.frame, iconFrame))
        icon.frame = iconFrame;
    CGFloat iconRadius = iconSide * 16.0 / 60.0;
    if (fabs(icon.layer.cornerRadius - iconRadius) > 0.01)
        icon.layer.cornerRadius = iconRadius;
    // Badges (lock/shared/JIT) stay on the icon's
    // bottom-right, as the host lays them out.
    NSArray<UIView *> *badges = objc_getAssociatedObject(
        cell, @selector(simpleBadgeStacksRef));
    NSNumber *badgeSubviewCount = objc_getAssociatedObject(
        cell, @selector(simpleBadgeSubviewCount));
    if (!badges ||
        badgeSubviewCount.unsignedIntegerValue !=
            cell.contentView.subviews.count ||
        (badges.count &&
            badges.firstObject.superview != cell.contentView)) {
        NSMutableArray<UIView *> *found = [NSMutableArray array];
        for (UIView *sub in cell.contentView.subviews)
            if ([sub isKindOfClass:UIStackView.class])
                [found addObject:sub];
        badges = [found copy];
        objc_setAssociatedObject(cell,
            @selector(simpleBadgeStacksRef), badges,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(cell,
            @selector(simpleBadgeSubviewCount),
            @(cell.contentView.subviews.count),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (UIView *badge in badges) {
        if (badge.superview != cell.contentView) continue;
        CGRect bf = badge.frame;
        bf.origin.x = CGRectGetMaxX(iconFrame) + 4 - bf.size.width;
        bf.origin.y = CGRectGetMaxY(iconFrame) + 3 - bf.size.height;
        if (!CGRectEqualToRect(badge.frame, bf)) badge.frame = bf;
    }
    UIColor *primary =
        SimpleCellPrimaryTextColorForCell(cell, collection);
    CGFloat textGap = MAX(8, cardH * 0.125);
    CGFloat textX = CGRectGetMaxX(iconFrame) + textGap;
    CGFloat textW = MAX(0,
        CGRectGetMaxX(cardFrame) - pad - textX);
    // Fonts follow the card height (name ~14.5,
    // version ~12 at card 68); the block is centred
    // as one piece and shrinks/truncates to the width
    // the card actually has.
    CGFloat nameSize = MIN(19, MAX(14, cardH * 0.2125));
    CGFloat versionSize = MIN(16, MAX(12, cardH * 0.175));
    CGFloat nameH = ceil(nameSize * 1.25);
    CGFloat versionH = ceil(versionSize * 1.25);
    CGFloat blockH = nameH + 2 + versionH;
    CGFloat blockY = CGRectGetMidY(cardFrame) - blockH / 2;
    if (name.textAlignment != NSTextAlignmentLeft)
        name.textAlignment = NSTextAlignmentLeft;
    static UIFont *nameFont;
    static CGFloat nameFontSize = -1;
    if (fabs(nameSize - nameFontSize) > 0.01) {
        nameFontSize = nameSize;
        nameFont = [UIFont systemFontOfSize:nameSize
                                     weight:UIFontWeightMedium];
    }
    if (name.font != nameFont) name.font = nameFont;
    if (!name.adjustsFontSizeToFitWidth)
        name.adjustsFontSizeToFitWidth = YES;
    if (fabs(name.minimumScaleFactor - 0.85) > 0.001)
        name.minimumScaleFactor = 0.85;
    if (name.lineBreakMode != NSLineBreakByTruncatingTail)
        name.lineBreakMode = NSLineBreakByTruncatingTail;
    if (name.textColor != primary) name.textColor = primary;
    CGRect nameFrame = CGRectMake(textX, blockY,
                                  textW, nameH);
    if (!CGRectEqualToRect(name.frame, nameFrame))
        name.frame = nameFrame;
    static UIFont *versionFont;
    static CGFloat versionFontSize = -1;
    if (fabs(versionSize - versionFontSize) > 0.01) {
        versionFontSize = versionSize;
        versionFont = [UIFont systemFontOfSize:versionSize];
    }
    if (version.font != versionFont) version.font = versionFont;
    static UIColor *versionDark, *versionLight, *versionLabel;
    if (!versionDark) {
        versionDark = [UIColor.whiteColor colorWithAlphaComponent:0.80];
        versionLight = [UIColor.blackColor colorWithAlphaComponent:0.80];
        versionLabel = [UIColor.labelColor colorWithAlphaComponent:0.80];
    }
    UIColor *versionColor = primary == UIColor.whiteColor
        ? versionDark
        : (primary == UIColor.blackColor
               ? versionLight : versionLabel);
    if (version.textColor != versionColor)
        version.textColor = versionColor;
    CGRect versionFrame = CGRectMake(textX,
        CGRectGetMaxY(nameFrame) + 2, textW, versionH);
    if (!CGRectEqualToRect(version.frame, versionFrame))
        version.frame = versionFrame;
    if (version.hidden) version.hidden = NO;
    // Version text follows the cell's identity; resolve
    // only when the identity changed (reuse clears it).
    NSString *key = objc_getAssociatedObject(
        cell, @selector(simpleCustomKey));
    if (!key.length)
        key = SimpleResolveCellKey(cell, collection, NULL);
    NSString *shownKey = objc_getAssociatedObject(
        cell, @selector(simpleVersionKey));
    if (key.length && ![key isEqualToString:shownKey]) {
        NSString *text = SimpleVersionForKey(key);
        version.text = text;
        version.hidden = !text.length;
        objc_setAssociatedObject(cell,
            @selector(simpleVersionKey),
            text.length ? key : nil,
            OBJC_ASSOCIATION_COPY_NONATOMIC);
    } else if (!key.length) {
        version.text = nil;
        version.hidden = YES;
    }
}
// Batch499 (user: 已隐藏刚打开显示图标有问题): while
// locked the host shows LCAppSkeletonCell placeholders
// (centred grey block + caption bar), which none of the
// two-column styling touched, so opening privacy first
// showed black/grey blocks that did not match the glass
// cards below. The skeleton now wears the same card:
// glass card, icon placeholder left, name/version
// placeholder bars right, coloured by the top band it
// sits in. Standard scheme hides the card and the host
// layout (which runs before this hook) restores the
// native placeholder frames.
static void SimpleApplySkeletonCard(UICollectionViewCell *cell) {
    if (!cell || CGRectIsEmpty(cell.bounds)) return;
    SimpleGlassCardView *card = objc_getAssociatedObject(
        cell, @selector(simpleGlassCard));
    UIView *versionBar = objc_getAssociatedObject(
        cell, @selector(simpleSkeletonVersionBar));
    if (!SimpleTwoColumnDisplay()) {
        if (card.superview) [card removeFromSuperview];
        if (versionBar.superview) [versionBar removeFromSuperview];
        UIView *lock = objc_getAssociatedObject(
            cell, @selector(simpleSkeletonLock));
        if (lock.superview) [lock removeFromSuperview];
        return;
    }
    // Host skeleton subviews, in creation order: icon
    // placeholder, caption placeholder.
    NSMutableArray<UIView *> *placeholders =
        [NSMutableArray array];
    for (UIView *sub in cell.contentView.subviews)
        if (sub != card && sub != versionBar)
            [placeholders addObject:sub];
    if (placeholders.count < 2) return;
    UIView *icon = placeholders[0];
    UIView *caption = placeholders[1];
    if (!card) {
        card = [[SimpleGlassCardView alloc]
            initWithFrame:CGRectZero];
        objc_setAssociatedObject(cell,
            @selector(simpleGlassCard), card,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (card.superview != cell.contentView)
        [cell.contentView insertSubview:card atIndex:0];
    if (!versionBar) {
        versionBar = [UIView new];
        versionBar.layer.cornerRadius = 4;
        versionBar.userInteractionEnabled = NO;
        objc_setAssociatedObject(cell,
            @selector(simpleSkeletonVersionBar), versionBar,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (versionBar.superview != cell.contentView)
        [cell.contentView addSubview:versionBar];
    CGRect bounds = cell.contentView.bounds;
    CGFloat cardH = MIN(68, MAX(0, bounds.size.height - 8));
    CGRect cardFrame = CGRectMake(6,
        (bounds.size.height - cardH) / 2,
        MAX(0, bounds.size.width - 12), cardH);
    if (!CGRectEqualToRect(card.frame, cardFrame))
        card.frame = cardFrame;
    if (card.hidden) card.hidden = NO;
    BOOL dark = SimpleWallpaperCached
        ? SimpleCellDarkForSection(1)
        : cell.traitCollection.userInterfaceStyle ==
              UIUserInterfaceStyleDark;
    [card simpleApplyDark:dark radius:cardH * 0.25];
    // Batch501 (user: 已隐藏刚打开还是空白页了显示
    // 图标): 499's placeholder fill (white 0.28 on the
    // clear glass over a light wallpaper) was nearly
    // invisible, so the locked section read as a blank
    // page until Face ID finished. Fill is now strong
    // enough to read as placeholders at a glance.
    static UIColor *fillDark, *fillLight;
    if (!fillDark) {
        fillDark = [UIColor colorWithWhite:1 alpha:0.55];
        fillLight = [UIColor colorWithWhite:0 alpha:0.38];
    }
    UIColor *fill = dark ? fillDark : fillLight;
    CGFloat iconSide = floor(MIN(64, MAX(40, cardH - 24)));
    iconSide = MIN(iconSide,
        MAX(32, cardFrame.size.width * 0.42));
    CGFloat pad = MAX(10, cardH * 0.15);
    CGRect iconFrame = CGRectMake(
        CGRectGetMinX(cardFrame) + pad,
        CGRectGetMidY(cardFrame) - iconSide / 2,
        iconSide, iconSide);
    if (!CGRectEqualToRect(icon.frame, iconFrame))
        icon.frame = iconFrame;
    if (icon.backgroundColor != fill) icon.backgroundColor = fill;
    CGFloat skeletonRadius = iconSide * 16.0 / 60.0;
    if (fabs(icon.layer.cornerRadius - skeletonRadius) > 0.01)
        icon.layer.cornerRadius = skeletonRadius;
    if (icon.layer.cornerCurve != kCACornerCurveContinuous)
        icon.layer.cornerCurve = kCACornerCurveContinuous;
    // Batch501: a lock glyph on the icon placeholder, so
    // the locked section reads as locked apps waiting
    // for Face ID, not a blank page.
    UIImageView *lock = objc_getAssociatedObject(
        cell, @selector(simpleSkeletonLock));
    if (!lock) {
        lock = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"lock.fill"]];
        lock.contentMode = UIViewContentModeScaleAspectFit;
        lock.userInteractionEnabled = NO;
        [icon addSubview:lock];
        objc_setAssociatedObject(cell,
            @selector(simpleSkeletonLock), lock,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (lock.superview != icon) [icon addSubview:lock];
    CGFloat lockSide = floor(iconSide * 0.45);
    CGRect lockFrame = CGRectMake(
        (iconSide - lockSide) / 2, (iconSide - lockSide) / 2,
        lockSide, lockSide);
    if (!CGRectEqualToRect(lock.frame, lockFrame))
        lock.frame = lockFrame;
    static UIColor *lockDark, *lockLight;
    if (!lockDark) {
        lockDark = [UIColor colorWithWhite:0 alpha:0.55];
        lockLight = [UIColor colorWithWhite:1 alpha:0.85];
    }
    UIColor *lockTint = dark ? lockDark : lockLight;
    if (lock.tintColor != lockTint) lock.tintColor = lockTint;
    if (lock.hidden) lock.hidden = NO;
    CGFloat textGap = MAX(8, cardH * 0.125);
    CGFloat textX = CGRectGetMaxX(iconFrame) + textGap;
    CGFloat textW = MAX(0,
        CGRectGetMaxX(cardFrame) - pad - textX);
    CGFloat blockH = 12 + 8 + 9;
    CGFloat blockY = CGRectGetMidY(cardFrame) - blockH / 2;
    CGRect captionFrame = CGRectMake(textX, blockY,
        textW * 0.62, 12);
    if (!CGRectEqualToRect(caption.frame, captionFrame))
        caption.frame = captionFrame;
    if (caption.backgroundColor != fill)
        caption.backgroundColor = fill;
    if (fabs(caption.layer.cornerRadius - 6) > 0.01)
        caption.layer.cornerRadius = 6;
    CGRect versionFrame = CGRectMake(textX,
        CGRectGetMaxY(captionFrame) + 8, textW * 0.38, 9);
    if (!CGRectEqualToRect(versionBar.frame, versionFrame))
        versionBar.frame = versionFrame;
    if (versionBar.backgroundColor != fill)
        versionBar.backgroundColor = fill;
    if (versionBar.hidden) versionBar.hidden = NO;
}
static void SimpleApplyCustomVisible(UIWindow *window);
static void SimpleApplyCustomToCell(UICollectionViewCell *cell,
                                    UICollectionView *collection) {
    if (!cell || objc_getAssociatedObject(
            cell, @selector(simpleCustomApplying))) return;
    if (!collection) {
        for (UIView *v = cell.superview; v; v = v.superview)
            if ([v isKindOfClass:UICollectionView.class]) {
                collection = (UICollectionView *)v; break;
            }
    }
    SimpleForceCellIcon64(cell);
    // Batch487: two-column is the Ying glass card (icon
    // left, name + version right); standard scheme
    // removes the card and the host layout restores
    // icon/caption. Card positioning runs every layout
    // (the host resets frames first); identity/custom
    // work below is stamp-gated.
    SimpleApplyTwoColumnCard(cell, collection);
    UILabel *earlyLabel = SimpleCellNameLabel(cell);
    UIColor *primary = SimpleCellPrimaryTextColorForCell(
        cell, collection);
    if (earlyLabel && earlyLabel.textColor != primary)
        earlyLabel.textColor = primary;
    // Perf: stamp check before identity resolution. The
    // stamp (key + indexPath + generations, stored as
    // fields, no string built) plus a label-text check
    // prove this cell already carries the right custom
    // label/icon; cellForItem and reuse clear the stamp,
    // so a host reconfigure always reapplies once.
    {
        NSString *stampKey = objc_getAssociatedObject(
            cell, @selector(simpleStampKey));
        if (stampKey.length) {
            NSIndexPath *ip = collection
                ? [collection indexPathForCell:cell] : nil;
            NSIndexPath *stampIP = objc_getAssociatedObject(
                cell, @selector(simpleStampIndexPath));
            NSNumber *stampGridGen = objc_getAssociatedObject(
                cell, @selector(simpleStampGridGeneration));
            NSNumber *stampCustomGen = objc_getAssociatedObject(
                cell, @selector(simpleStampCustomGeneration));
            NSString *applied = objc_getAssociatedObject(
                cell, @selector(simpleCustomAppliedLabel));
            NSString *knownOriginal = objc_getAssociatedObject(
                cell, @selector(simpleCustomOriginal));
            if (ip && [stampIP isEqual:ip] &&
                stampGridGen.unsignedIntegerValue ==
                    SimpleGridOrderGeneration &&
                stampCustomGen.unsignedIntegerValue ==
                    SimpleCustomGeneration &&
                (!earlyLabel.text.length ||
                 [earlyLabel.text isEqualToString:applied] ||
                 [earlyLabel.text isEqualToString:knownOriginal]))
                return;
        }
    }
    // Batch518: identity resolves in the same pass that
    // first shows the cell; the stamp is written only
    // after a successful resolve.
    NSString *original = nil;
    NSString *key = SimpleResolveCellKey(cell, collection, &original);
    if (!key.length) {
        objc_setAssociatedObject(cell,
            @selector(simpleStampKey), nil,
            OBJC_ASSOCIATION_COPY_NONATOMIC);
        // Retry next runloop turn (model list may land
        // a beat after first layout), capped per cell and
        // coalesced globally so a grid of unresolved
        // cells schedules one refresh, not one per cell.
        NSNumber *retries = objc_getAssociatedObject(cell,
            @selector(simpleCustomRetries));
        static BOOL retryScheduled = NO;
        if (retries.integerValue < 10 && !retryScheduled) {
            objc_setAssociatedObject(cell,
                @selector(simpleCustomRetries),
                @(retries.integerValue + 1),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            retryScheduled = YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                retryScheduled = NO;
                SimpleRefreshModelCache(YES);
                UIWindow *window = SimpleHostWindow();
                if (window) SimpleApplyCustomVisible(window);
            });
        }
        return;
    }
    objc_setAssociatedObject(cell,
        @selector(simpleCustomRetries), nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSIndexPath *ip = collection
        ? [collection indexPathForCell:cell] : nil;
    NSDictionary *entry = SimpleCustomLoad()[key];
    UILabel *label = SimpleCellNameLabel(cell);
    UIImageView *icon = SimpleCellIconView(cell);
    NSString *appliedLabel = objc_getAssociatedObject(
        cell, @selector(simpleCustomAppliedLabel));
    UIImage *appliedIcon = objc_getAssociatedObject(
        cell, @selector(simpleCustomAppliedIcon));
    if (!entry && !appliedLabel && !appliedIcon) {
        objc_setAssociatedObject(cell,
            @selector(simpleStampKey), key,
            OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(cell,
            @selector(simpleStampIndexPath), ip,
            OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(cell,
            @selector(simpleStampGridGeneration),
            @(SimpleGridOrderGeneration),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(cell,
            @selector(simpleStampCustomGeneration),
            @(SimpleCustomGeneration),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    objc_setAssociatedObject(cell, @selector(simpleCustomApplying),
        @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSString *customLabel = entry[@"label"];
    if (![customLabel isKindOfClass:NSString.class] ||
        !customLabel.length)
        customLabel = nil;
    if (label && customLabel) {
        if (![label.text isEqualToString:customLabel]) {
            label.text = customLabel;
            [label setNeedsLayout];
        }
        cell.accessibilityLabel = customLabel;
        objc_setAssociatedObject(cell,
            @selector(simpleCustomAppliedLabel), customLabel,
            OBJC_ASSOCIATION_COPY_NONATOMIC);
    } else if (label && !customLabel && appliedLabel &&
               [label.text isEqualToString:appliedLabel] &&
               original.length) {
        label.text = original;
        cell.accessibilityLabel = original;
        objc_setAssociatedObject(cell,
            @selector(simpleCustomAppliedLabel), nil,
            OBJC_ASSOCIATION_COPY_NONATOMIC);
        [label setNeedsLayout];
    }
    UIImage *customIcon = entry ? SimpleCustomIconImage(key) : nil;
    if (icon && customIcon && icon.image != customIcon) {
        if (icon.image && icon.image != appliedIcon)
            objc_setAssociatedObject(cell,
                @selector(simpleCustomOriginalIcon), icon.image,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        icon.image = customIcon;
        icon.contentMode = UIViewContentModeScaleAspectFill;
        objc_setAssociatedObject(cell,
            @selector(simpleCustomAppliedIcon), customIcon,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [icon setNeedsDisplay];
    } else if (icon && !customIcon && appliedIcon &&
               icon.image == appliedIcon) {
        icon.image = objc_getAssociatedObject(
            cell, @selector(simpleCustomOriginalIcon));
        icon.contentMode = UIViewContentModeScaleAspectFit;
        objc_setAssociatedObject(cell,
            @selector(simpleCustomAppliedIcon), nil,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(cell,
            @selector(simpleCustomOriginalIcon), nil,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [icon setNeedsDisplay];
    }
    objc_setAssociatedObject(cell, @selector(simpleCustomApplying),
        nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell,
        @selector(simpleStampKey), key,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(cell,
        @selector(simpleStampIndexPath), ip,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(cell,
        @selector(simpleStampGridGeneration),
        @(SimpleGridOrderGeneration),
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell,
        @selector(simpleStampCustomGeneration),
        @(SimpleCustomGeneration),
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void SimpleApplyCustomVisible(UIWindow *window) {
    if (!window) return;
    UICollectionView *grid = SimpleFindAppCollection(window);
    for (UICollectionViewCell *cell in grid.visibleCells)
        if (SimpleIsIconCell(cell))
            SimpleApplyCustomToCell(cell, grid);
}
static void SimpleRefreshCustomNow(void) {
    UIWindow *window = SimpleHostWindow();
    if (window) {
        SimpleApplyCustomVisible(window);
        [SimpleFindAppCollection(window) layoutIfNeeded];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = SimpleHostWindow();
        if (!w) return;
        SimpleApplyCustomVisible(w);
        [SimpleFindAppCollection(w) layoutIfNeeded];
    });
}
@interface SimpleIconEditorVC : UIViewController <UIScrollViewDelegate>
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, copy) void (^onDone)(UIImage *image);
@property (nonatomic, copy) void (^onCancel)(void);
@end
@implementation SimpleIconEditorVC {
    UIScrollView *_scroll;
    UIImageView *_imageView;
    BOOL _laidOut;
    BOOL _finishing;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    UIImage *src = self.image;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIGraphicsImageRendererFormat *normFormat =
            [UIGraphicsImageRendererFormat defaultFormat];
        normFormat.scale = src.scale;
        UIGraphicsImageRenderer *norm = [[UIGraphicsImageRenderer alloc]
            initWithSize:src.size format:normFormat];
        UIImage *normalized = [norm imageWithActions:
            ^(UIGraphicsImageRendererContext *ctx) {
                [src drawInRect:CGRectMake(0, 0, src.size.width,
                                           src.size.height)];
            }];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakSelf || weakSelf.image != src) return;
            weakSelf.image = normalized;
        });
    });
    _scroll = [UIScrollView new];
    _scroll.delegate = self;
    _scroll.minimumZoomScale = 1;
    _scroll.maximumZoomScale = 4;
    _scroll.showsHorizontalScrollIndicator = NO;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.bouncesZoom = YES;
    _scroll.clipsToBounds = YES;
    _scroll.backgroundColor = UIColor.secondarySystemBackgroundColor;
    [self.view addSubview:_scroll];
    _imageView = [[UIImageView alloc] initWithImage:self.image];
    _imageView.contentMode = UIViewContentModeScaleToFill;
    [_scroll addSubview:_imageView];
    UIButton *cancel = [self barButton:@"取消"
                                action:@selector(cancelTapped)];
    UIButton *done = [self barButton:@"完成"
                              action:@selector(doneTapped)];
    UILabel *title = [UILabel new];
    title.text = @"编辑图标";
    title.textColor = UIColor.whiteColor;
    title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleHeadline] scaledFontForFont:[UIFont boldSystemFontOfSize:17]];
    title.adjustsFontForContentSizeCategory = YES;
    title.textAlignment = NSTextAlignmentCenter;
    UILabel *hint = [UILabel new];
    hint.text = @"双指缩放、拖动调整";
    hint.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.7];
    hint.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:14]];
    hint.adjustsFontForContentSizeCategory = YES;
    hint.textAlignment = NSTextAlignmentCenter;
    cancel.tag = 1; done.tag = 2; title.tag = 3; hint.tag = 4;
    [self.view addSubview:cancel];
    [self.view addSubview:done];
    [self.view addSubview:title];
    [self.view addSubview:hint];
}
- (UIButton *)barButton:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor
            forState:UIControlStateNormal];
    b.titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:17]];
    b.titleLabel.adjustsFontForContentSizeCategory = YES;
    b.backgroundColor =
        [UIColor.blackColor colorWithAlphaComponent:0.35];
    b.layer.cornerRadius = 18;
    [b addTarget:self action:action
        forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    CGFloat top = self.view.safeAreaInsets.top + 8;
    [self.view viewWithTag:1].frame = CGRectMake(16, top, 72, 36);
    [self.view viewWithTag:2].frame =
        CGRectMake(b.size.width - 88, top, 72, 36);
    [self.view viewWithTag:3].frame =
        CGRectMake(96, top, b.size.width - 192, 36);
    CGFloat side = MIN(b.size.width, b.size.height) - 64;
    side = MAX(side, 120);
    CGRect guide = CGRectMake((b.size.width - side) / 2,
                              (b.size.height - side) / 2 - 16,
                              side, side);
    _scroll.frame = guide;
    _scroll.layer.cornerRadius = side * 0.225;
    _scroll.layer.cornerCurve = kCACornerCurveContinuous;
    _scroll.layer.borderWidth = 1;
    _scroll.layer.borderColor =
        [UIColor.whiteColor colorWithAlphaComponent:0.5].CGColor;
    [self.view viewWithTag:4].frame =
        CGRectMake(16, CGRectGetMaxY(guide) + 16,
                   b.size.width - 32, 24);
    if (!_laidOut && side > 0 && self.image.size.width > 0) {
        _laidOut = YES;
        CGFloat scale = MAX(side / self.image.size.width,
                            side / self.image.size.height);
        CGSize size = CGSizeMake(self.image.size.width * scale,
                                 self.image.size.height * scale);
        _imageView.frame = CGRectMake(0, 0, size.width, size.height);
        _scroll.contentSize = size;
        _scroll.contentOffset =
            CGPointMake((size.width - side) / 2,
                        (size.height - side) / 2);
    }
}
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _imageView;
}
- (void)cancelTapped {
    void (^cancel)(void) = self.onCancel;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cancel) cancel();
    }];
}
- (void)doneTapped {
    if (_finishing) return;
    if (self.image.imageOrientation != UIImageOrientationUp) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf doneTapped];
        });
        return;
    }
    _finishing = YES;
    CGFloat side = _scroll.bounds.size.width;
    CGFloat baseScale =
        _imageView.bounds.size.width / self.image.size.width;
    CGFloat z = _scroll.zoomScale;
    if (baseScale <= 0 || z <= 0) { _finishing = NO; return; }
    CGRect crop = CGRectMake(
        _scroll.contentOffset.x / (baseScale * z),
        _scroll.contentOffset.y / (baseScale * z),
        side / (baseScale * z), side / (baseScale * z));
    crop.size.width = MIN(crop.size.width, self.image.size.width);
    crop.size.height =
        MIN(crop.size.height, self.image.size.height);
    crop.origin.x = MIN(MAX(crop.origin.x, 0),
                        self.image.size.width - crop.size.width);
    crop.origin.y = MIN(MAX(crop.origin.y, 0),
                        self.image.size.height - crop.size.height);
    UIImage *source = self.image;
    void (^done)(UIImage *) = self.onDone;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGFloat sc = source.scale;
        CGRect pixelCrop = CGRectIntegral(CGRectMake(
            crop.origin.x * sc, crop.origin.y * sc,
            crop.size.width * sc, crop.size.height * sc));
        pixelCrop = CGRectIntersection(pixelCrop,
            CGRectMake(0, 0, CGImageGetWidth(source.CGImage),
                       CGImageGetHeight(source.CGImage)));
        UIImage *result = source;
        CGImageRef cg = source.CGImage ?
            CGImageCreateWithImageInRect(source.CGImage, pixelCrop) : NULL;
        if (cg) {
            UIImage *cropped = [UIImage imageWithCGImage:cg scale:sc
                orientation:UIImageOrientationUp];
            CGImageRelease(cg);
            UIGraphicsImageRendererFormat *format =
                [UIGraphicsImageRendererFormat defaultFormat];
            format.scale = 1;
            UIGraphicsImageRenderer *renderer =
                [[UIGraphicsImageRenderer alloc]
                    initWithSize:CGSizeMake(512, 512) format:format];
            result = [renderer imageWithActions:
                ^(UIGraphicsImageRendererContext *ctx) {
                    [cropped drawInRect:CGRectMake(0, 0, 512, 512)];
                }];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf dismissViewControllerAnimated:YES completion:^{
                if (done) done(result);
            }];
        });
    });
}
@end
static UIMenu *SimpleCategorySubmenu(NSString *key,
                                     NSString *original) {
    NSMutableArray<UIMenuElement *> *catActions =
        [NSMutableArray array];
    if (!key.length || ![key containsString:@"|"]) {
        UIAction *none = [UIAction actionWithTitle:@"暂无分类"
            image:nil identifier:nil handler:^(__kindof UIAction *a) {}];
        none.attributes = UIMenuElementAttributesDisabled;
        return [UIMenu menuWithTitle:@"分类"
            image:[UIImage systemImageNamed:@"folder"]
            identifier:nil options:0 children:@[none]];
    }
    for (NSDictionary *cat in SimpleCategoryLoad()) {
        NSString *cid = cat[@"id"];
        if (![cid isKindOfClass:NSString.class] ||
            ![cat[@"name"] isKindOfClass:NSString.class]) continue;
        BOOL in = SimpleKeyInCategory(cat, key, original);
        UIAction *act = [UIAction
            actionWithTitle:cat[@"name"]
            image:[UIImage systemImageNamed:@"folder"]
            identifier:nil
            handler:^(__kindof UIAction *action) {
                NSMutableDictionary *c = SimpleCategoryByID(cid);
                if (!c) return;
                NSMutableArray *keys = c[@"apps"];
                if (SimpleKeyInCategory(c, key, original)) {
                    [keys removeObject:key];
                } else if (key.length) {
                    // Batch483: same one-category rule as the
                    // picker; choosing a category here moves
                    // the app out of any other category.
                    SimpleRemoveKeyFromOtherCategories(cid, key);
                    [keys addObject:key];
                }
                SimpleGridOrderGeneration++;
                SimpleGridOrderCacheInvalidate();
                SimpleCategorySave();
                SimpleRefreshCategoryUI();
            }];
        act.state = in ? UIMenuElementStateOn
                       : UIMenuElementStateOff;
        [catActions addObject:act];
    }
    if (!catActions.count) {
        UIAction *none = [UIAction
            actionWithTitle:@"暂无分类"
            image:nil identifier:nil
            handler:^(__kindof UIAction *action) {}];
        none.attributes = UIMenuElementAttributesDisabled;
        [catActions addObject:none];
    }
    return [UIMenu menuWithTitle:@"分类"
        image:[UIImage systemImageNamed:@"folder"]
        identifier:nil options:0 children:catActions];
}
static BOOL SimpleIsUninstallAction(UIMenuElement *element) {
    if (![element isKindOfClass:UIAction.class]) return NO;
    UIAction *action = (UIAction *)element;
    if (!(action.attributes &
          UIMenuElementAttributesDestructive)) return NO;
    NSString *title = action.title ?: @"";
    return [title isEqualToString:@"卸载"] ||
        [title hasPrefix:@"卸载"] ||
        [title.lowercaseString hasPrefix:@"uninstall"];
}
static UIMenu *SimpleMenuRemovingUninstall(UIMenu *menu) {
    NSMutableArray<UIMenuElement *> *children =
        [NSMutableArray array];
    for (UIMenuElement *child in menu.children) {
        if (SimpleIsUninstallAction(child)) continue;
        if ([child isKindOfClass:UIMenu.class]) {
            UIMenu *sub = SimpleMenuRemovingUninstall(
                (UIMenu *)child);
            if (sub.children.count) [children addObject:sub];
        } else {
            [children addObject:child];
        }
    }
    return [UIMenu menuWithTitle:menu.title ?: @""
        image:menu.image identifier:menu.identifier
        options:menu.options children:children];
}
static NSString *SimpleBundlePathForAppInfo(id appInfo);
static NSString *SimplePrivateBundlePathForKey(NSString *key);
static NSDictionary<NSString *, id> *SimpleModelByKeyCache = nil;
static NSSet<NSString *> *SimpleModelAppKeys = nil;
static NSSet<NSString *> *SimpleModelHiddenKeys = nil;
static NSDictionary<NSString *, NSSet<NSString *> *>
    *SimpleModelKeysByDisplay = nil;
static NSTimeInterval SimpleModelCacheAt = 0;
static void SimpleInvalidateModelCache(void) {
    SimpleModelCacheAt = 0;
}
static void SimpleRefreshModelCache(BOOL force) {
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    // Perf: coalesce refresh storms (per-cell retries,
    // tick + category + uninstall in one turn). A forced
    // refresh inside 0.1s of the last fill reuses it;
    // an empty result is negative-cached for 0.25s so a
    // not-yet-ready host list is not re-read per cell.
    static NSTimeInterval lastAttemptAt = 0;
    if (SimpleModelByKeyCache.count &&
        now - SimpleModelCacheAt < (force ? 0.1 : 1.0))
        return;
    if (!SimpleModelByKeyCache.count &&
        now - lastAttemptAt < 0.25)
        return;
    lastAttemptAt = now;
    NSMutableDictionary<NSString *, id> *byKey =
        [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *appKeys = [NSMutableSet set];
    NSMutableSet<NSString *> *hiddenKeys = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *>
        *byDisplay = [NSMutableDictionary dictionary];
    static Class helper;
    if (!helper) helper = NSClassFromString(@"LCUITweakHelper");
    for (NSString *selName in @[@"apps", @"hiddenApps"]) {
        SEL sel = NSSelectorFromString(selName);
        if (!helper || ![helper respondsToSelector:sel]) continue;
        id list = nil;
        @try {
            list = ((id (*)(id, SEL))objc_msgSend)(helper, sel);
        } @catch (NSException *e) {}
        if (![list isKindOfClass:NSArray.class]) continue;
        NSMutableSet<NSString *> *sectionKeys =
            [selName isEqualToString:@"hiddenApps"]
                ? hiddenKeys : appKeys;
        for (id model in list) {
            if (!model || model == NSNull.null) continue;
            NSString *display = nil;
            NSString *key = SimpleModelKey(model, &display);
            if (!key.length) continue;
            if (!byKey[key]) byKey[key] = model;
            [sectionKeys addObject:key];
            if (display.length) {
                if (!byDisplay[display])
                    byDisplay[display] = [NSMutableSet set];
                [byDisplay[display] addObject:key];
                SimpleCaptureIdentity(key, display);
            }
        }
    }
    if (!byKey.count) {
        // Batch518: an empty early read (constructor,
        // before the host list exists) must not arm
        // the 1s throttle and block the first real
        // fill on page entry.
        SimpleModelCacheAt = 0;
        return;
    }
    SimpleModelCacheAt = now;
    SimpleModelGeneration++;
    SimpleModelByKeyCache = [byKey copy];
    SimpleModelAppKeys = [appKeys copy];
    SimpleModelHiddenKeys = [hiddenKeys copy];
    SimpleModelKeysByDisplay = [byDisplay copy];
}
// Batch518: original display name -> identity, only
// when exactly one installed app carries that name.
static NSString *SimpleModelKeyForDisplayName(NSString *display) {
    if (!display.length) return nil;
    SimpleRefreshModelCache(NO);
    NSSet<NSString *> *keys = SimpleModelKeysByDisplay[display];
    return keys.count == 1 ? keys.anyObject : nil;
}
// Batch518: persisted grid order filtered to apps
// that still exist in that section (see
// SimpleGridOrderKeyForCell).
static NSArray<NSString *> *SimpleFilteredGridOrderKeys(BOOL hidden) {
    SimpleRefreshModelCache(NO);
    NSSet<NSString *> *live = hidden
        ? SimpleModelHiddenKeys : SimpleModelAppKeys;
    if (!live.count) return nil;
    // Perf: cached per grid-order + model generation;
    // dedupe via set instead of O(N^2) contains.
    static NSArray<NSString *> *cachedFiltered[2];
    static NSUInteger cachedOrderGen[2];
    static NSUInteger cachedModelGen[2];
    NSArray<NSString *> *order = SimpleGridOrderKeys(hidden);
    if (cachedFiltered[hidden] &&
        cachedOrderGen[hidden] == SimpleGridOrderGeneration &&
        cachedModelGen[hidden] == SimpleModelGeneration)
        return cachedFiltered[hidden];
    NSMutableArray<NSString *> *filtered =
        [NSMutableArray arrayWithCapacity:order.count];
    NSMutableSet<NSString *> *seen =
        [NSMutableSet setWithCapacity:order.count];
    for (NSString *key in order)
        if ([live containsObject:key] &&
            ![seen containsObject:key]) {
            [seen addObject:key];
            [filtered addObject:key];
        }
    cachedFiltered[hidden] = [filtered copy];
    cachedOrderGen[hidden] = SimpleGridOrderGeneration;
    cachedModelGen[hidden] = SimpleModelGeneration;
    return cachedFiltered[hidden];
}
// Batch487: card version line -- host appInfo version
// (CFBundleShortVersionString, else CFBundleVersion),
// via the official apps/hiddenApps model cache; bundle
// Info.plist only as a cache-miss fallback.
static NSString *SimpleVersionForKey(NSString *key) {
    if (!key.length) return nil;
    // A miss retries on later layouts (model cache may
    // fill in), but never re-reads a bundle plist per
    // layout pass.
    static NSMutableDictionary<NSString *, NSNumber *> *missAt;
    static NSMutableDictionary<NSString *, NSString *> *hitCache;
    static NSUInteger hitModelGen = NSUIntegerMax;
    if (!missAt) missAt = [NSMutableDictionary dictionary];
    if (hitModelGen != SimpleModelGeneration) {
        hitModelGen = SimpleModelGeneration;
        hitCache = [NSMutableDictionary dictionary];
    }
    NSString *hit = hitCache[key];
    if (hit) return hit;
    NSNumber *missed = missAt[key];
    if (missed &&
        NSDate.timeIntervalSinceReferenceDate -
            missed.doubleValue < 5.0)
        return nil;
    SimpleRefreshModelCache(NO);
    id model = SimpleModelByKeyCache[key];
    NSString *bundlePath = nil;
    @try {
        id info = [model valueForKey:@"appInfo"];
        if (info && [info respondsToSelector:@selector(version)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(
                info, @selector(version));
            if ([v isKindOfClass:NSString.class] &&
                [v length] && ![v isEqualToString:@"Unknown"]) {
                [missAt removeObjectForKey:key];
                if (hitCache.count > 256) [hitCache removeAllObjects];
                hitCache[key] = v;
                return v;
            }
        }
        bundlePath = SimpleBundlePathForAppInfo(info);
    } @catch (NSException *e) {}
    if (!bundlePath.length)
        bundlePath = SimplePrivateBundlePathForKey(key);
    if (bundlePath.length) {
        NSDictionary *plist = [NSDictionary
            dictionaryWithContentsOfFile:
                [bundlePath stringByAppendingPathComponent:
                    @"Info.plist"]];
        NSString *v = plist[@"CFBundleShortVersionString"];
        if (![v isKindOfClass:NSString.class] || !v.length)
            v = plist[@"CFBundleVersion"];
        if ([v isKindOfClass:NSString.class] && v.length) {
            [missAt removeObjectForKey:key];
            if (hitCache.count > 256) [hitCache removeAllObjects];
            hitCache[key] = v;
            return v;
        }
    }
    if (missAt.count > 256) [missAt removeAllObjects];
    missAt[key] = @(NSDate.timeIntervalSinceReferenceDate);
    return nil;
}
static NSString *SimpleApplicationsRoot(void) {
    static NSString *root;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        root = docs
            ? [[docs stringByAppendingPathComponent:@"Applications"] copy]
            : nil;
    });
    return root;
}
static NSString *SimplePrivateBundlePathForKey(NSString *key) {
    NSRange bar = [key rangeOfString:@"|"];
    if (bar.location == NSNotFound) return nil;
    NSString *relative = [key substringFromIndex:bar.location + 1];
    if (![relative.pathExtension isEqualToString:@"app"]) return nil;
    NSString *path = SimpleValidatedChildPath(
        SimpleApplicationsRoot(), relative);
    if (!path) return nil;
    // Perf: existence cached (positive until uninstall
    // generation changes, negative for 5s).
    static NSMutableDictionary<NSString *, id> *existsCache;
    static NSMutableDictionary<NSString *, NSNumber *> *existsAt;
    static NSUInteger existsGen = NSUIntegerMax;
    if (existsGen != SimpleGridOrderGeneration) {
        existsGen = SimpleGridOrderGeneration;
        existsCache = [NSMutableDictionary dictionary];
        existsAt = [NSMutableDictionary dictionary];
    }
    id hit = existsCache[key];
    if (hit == NSNull.null) {
        if (NSDate.timeIntervalSinceReferenceDate -
                existsAt[key].doubleValue < 5.0)
            return nil;
    } else if (hit) {
        return hit;
    }
    BOOL exists = [NSFileManager.defaultManager
        fileExistsAtPath:path];
    if (existsCache.count > 256) {
        [existsCache removeAllObjects];
        [existsAt removeAllObjects];
    }
    existsCache[key] = exists ? path : NSNull.null;
    existsAt[key] = @(NSDate.timeIntervalSinceReferenceDate);
    return exists ? path : nil;
}
static BOOL SimpleIsValidatedPrivateBundlePath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || !path.length) return NO;
    if (![path.pathExtension isEqualToString:@"app"]) return NO;
    NSString *root = SimpleApplicationsRoot().stringByStandardizingPath;
    NSString *std = path.stringByStandardizingPath;
    return root.length &&
        [std hasPrefix:[root stringByAppendingString:@"/"]] &&
        ![std isEqualToString:root];
}
static NSString *SimpleBundlePathForAppInfo(id appInfo) {
    NSString *path = nil;
    @try {
        if ([appInfo respondsToSelector:@selector(bundlePath)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(
                appInfo, @selector(bundlePath));
            if ([v isKindOfClass:NSString.class]) path = v;
        }
    } @catch (NSException *e) {}
    return path;
}
static BOOL SimpleUninstallTargetForKey(NSString *key,
        NSString *original, id *modelOut,
        NSString **bundlePathOut) {
    (void)original;
    if (modelOut) *modelOut = nil;
    if (bundlePathOut) *bundlePathOut = nil;
    if (!key.length || ![key containsString:@"|"]) return NO;
    if ([SimpleDeletedKeys containsObject:key]) return NO;
    SimpleRefreshModelCache(NO);
    id model = SimpleModelByKeyCache[key];
    NSString *privatePath = SimplePrivateBundlePathForKey(key);
    if (model) {
        NSNumber *shared = nil;
        @try {
            id v = [model valueForKey:@"uiIsShared"];
            if ([v isKindOfClass:NSNumber.class]) shared = v;
        } @catch (NSException *e) {}
        if (shared) {
            if (shared.boolValue) return NO;
            if (!privatePath) {
                id appInfo = nil;
                @try { appInfo = [model valueForKey:@"appInfo"]; }
                @catch (NSException *e) {}
                NSString *bundlePath = SimpleBundlePathForAppInfo(appInfo);
                if (SimpleIsValidatedPrivateBundlePath(bundlePath))
                    privatePath = bundlePath;
            }
        } else {
            id appInfo = nil;
            @try { appInfo = [model valueForKey:@"appInfo"]; }
            @catch (NSException *e) {}
            NSString *bundlePath = SimpleBundlePathForAppInfo(appInfo);
            if (bundlePath.length) {
                if (!SimpleIsValidatedPrivateBundlePath(bundlePath))
                    return NO;
                privatePath = bundlePath;
            } else if (!privatePath) {
                return NO;
            }
        }
        if (modelOut) *modelOut = model;
        if (bundlePathOut) *bundlePathOut = privatePath;
        return privatePath.length > 0;
    }
    if (!privatePath) return NO;
    if (bundlePathOut) *bundlePathOut = privatePath;
    return YES;
}
static IMP SimpleOrigCellLayout = NULL;
static IMP SimpleOrigCellReuse = NULL;
static IMP SimpleOrigContextMenu = NULL;
static IMP SimpleOrigCellForItem = NULL;
static id SimpleGridCellForItem(id self, SEL _cmd,
        UICollectionView *collectionView,
        NSIndexPath *indexPath) {
    UICollectionViewCell *cell =
        ((id (*)(id, SEL, id, id))SimpleOrigCellForItem)(
            self, _cmd, collectionView, indexPath);
    // Batch505 (user: 先验证再出已隐藏): a real section 1
    // icon cell materializing while authentication is
    // pending means Face ID just succeeded -- open the
    // section now instead of waiting for the next tick.
    // Until then the probe cells stay alpha-0 and out of
    // the accessibility tree, so nothing of the hidden
    // section shows or reads out before verification.
    if (cell && indexPath.section == 1 &&
        SimpleIsIconCell(cell)) {
        SimpleHostUnlockedKnown = YES;
        cell.accessibilityElementsHidden =
            SimplePrivacyPendingOpen && !SimplePrivacyOpened;
        if (SimplePrivacyPendingOpen && !SimplePrivacyOpened)
            dispatch_async(dispatch_get_main_queue(), ^{
                [SimplePrivacyTarget.shared
                    checkPendingPrivacyOpen];
            });
    }
    if (cell && indexPath.section <= 1 &&
        SimpleIsIconCell(cell)) {
        // Batch499: section 1 (hidden) cells were skipped
        // here and only styled by the layout/tick path, so
        // they materialized with stale geometry/colour on
        // unlock. Both sections apply in cellForItem now;
        // identity comes from each section's own order.
        NSString *display = cell.accessibilityLabel;
        NSString *key = nil, *known = nil;
        if (indexPath.section == 0) {
            SimpleIdentityForItem(indexPath.item,
                [collectionView numberOfItemsInSection:0],
                &key, &known);
        } else {
            NSArray<NSString *> *order1 =
                SimpleGridOrderKeys(YES);
            NSInteger total1 = [collectionView
                numberOfItemsInSection:1];
            if (total1 > 0 &&
                (NSInteger)order1.count == total1 &&
                indexPath.item >= 0 &&
                indexPath.item < total1)
                key = order1[indexPath.item];
            if (!key.length) {
                NSArray<NSString *> *filtered1 =
                    SimpleFilteredGridOrderKeys(YES);
                if (total1 > 0 &&
                    (NSInteger)filtered1.count == total1 &&
                    indexPath.item >= 0 &&
                    indexPath.item < total1)
                    key = filtered1[indexPath.item];
            }
            if (key.length)
                known = SimpleCapturedDisplayByKey[key];
        }
        SimpleCaptureIdentity(key,
                              display.length ? display : known);
        if (key.length) {
            objc_setAssociatedObject(cell,
                @selector(simpleCustomKey), key,
                OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(cell,
                @selector(simpleIdentityIndexPath), indexPath,
                OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(cell,
                @selector(simpleIdentityGeneration),
                @(SimpleGridOrderGeneration),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            NSString *originalName = display.length ? display : known;
            if (originalName.length)
                objc_setAssociatedObject(cell,
                    @selector(simpleCustomOriginal), originalName,
                    OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        objc_setAssociatedObject(cell, @selector(simpleStampKey),
            nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        SimpleApplyCustomToCell(cell, collectionView);
    }
    return cell;
}
static void SimpleCellLayout(id self, SEL _cmd) {
    ((void (*)(id, SEL))SimpleOrigCellLayout)(self, _cmd);
    SimpleApplyCustomToCell((UICollectionViewCell *)self, nil);
    UICollectionViewCell *cell = (UICollectionViewCell *)self;
    if (!SimpleEditingNow()) {
        if ([cell.contentView.layer animationForKey:@"LCEditLayout"])
            SimpleClearCellJiggle(cell);
    } else {
        SimpleEnsureCellJiggle(cell);
    }
}
static void SimpleCellReuse(id self, SEL _cmd) {
    ((void (*)(id, SEL))SimpleOrigCellReuse)(self, _cmd);
    objc_setAssociatedObject(self, @selector(simpleCustomKey),
        nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self, @selector(simpleCustomOriginal),
        nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self,
        @selector(simpleCustomAppliedLabel), nil,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self,
        @selector(simpleCustomAppliedIcon), nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self,
        @selector(simpleCustomOriginalIcon), nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, @selector(simpleStampKey),
        nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self,
        @selector(simpleIdentityIndexPath), nil,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self, @selector(simpleVersionKey),
        nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self,
        @selector(simpleCustomRetries), nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self,
        @selector(simpleCustomRetryScheduled), nil,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UILabel *version = objc_getAssociatedObject(
        self, @selector(simpleVersionLabel));
    if (version) version.text = nil;
}
static id SimpleGridContextMenu(id self, SEL _cmd,
        UICollectionView *collectionView, NSIndexPath *indexPath,
        CGPoint point) {
    UIViewController *appList = SimpleAppListVCRef;
    BOOL editing = SimpleEditingNow() ||
        (appList && appList.isEditing);
    UICollectionViewCell *cell =
        [collectionView cellForItemAtIndexPath:indexPath];
    // Batch479: in a category the lookup could land on a
    // filtered-out (hidden) cell overlapping the visible
    // icon, or on no cell at all, and the editing menu
    // never appeared. Fall back to the visible icon cell
    // actually under the touch point.
    if (!cell || cell.hidden || cell.alpha < 0.1 ||
        !SimpleIsIconCell(cell)) {
        for (UICollectionViewCell *visible in
                collectionView.visibleCells) {
            if (visible.hidden || visible.alpha < 0.1) continue;
            if (!SimpleIsIconCell(visible)) continue;
            if (CGRectContainsPoint(visible.frame, point)) {
                cell = visible;
                indexPath = [collectionView
                    indexPathForCell:visible] ?: indexPath;
                break;
            }
        }
    }
    if (cell && [cell.contentView.layer
            animationForKey:@"LCEditLayout"])
        editing = YES;
    if (!cell || cell.hidden || cell.alpha < 0.1 ||
        !SimpleIsIconCell(cell)) {
        return ((id (*)(id, SEL, id, id, CGPoint))
            SimpleOrigContextMenu)(self, _cmd, collectionView,
                                   indexPath, point);
    }
    if (!editing) {
        UIContextMenuConfiguration *host =
            ((id (*)(id, SEL, id, id, CGPoint))
                SimpleOrigContextMenu)(self, _cmd, collectionView,
                                       indexPath, point);
        if (!host) return nil;
        NSString *original = nil;
        NSString *key = SimpleResolveCellKey(cell, collectionView,
                                             &original);
        NSString *keyCopy = [key copy];
        NSString *originalCopy = [original copy];
        UIContextMenuActionProvider hostProvider = nil;
        UIContextMenuContentPreviewProvider hostPreview = nil;
        @try {
            hostProvider = [host valueForKey:@"actionProvider"];
            hostPreview = [host valueForKey:@"previewProvider"];
        } @catch (NSException *e) {}
        return [UIContextMenuConfiguration
            configurationWithIdentifier:host.identifier
            previewProvider:hostPreview
            actionProvider:^UIMenu *(
                    NSArray<UIMenuElement *> *suggested) {
                UIMenu *menu = hostProvider
                    ? hostProvider(suggested) : nil;
                NSMutableArray<UIMenuElement *> *children =
                    [NSMutableArray array];
                if (menu) {
                    UIMenu *stripped =
                        SimpleMenuRemovingUninstall(menu);
                    [children addObjectsFromArray:stripped.children];
                }
                if (keyCopy.length)
                    [children addObject:SimpleCategorySubmenu(
                        keyCopy, originalCopy)];
                return [UIMenu menuWithTitle:menu.title ?: @""
                                    children:children];
            }];
    }
    NSString *original = nil;
    NSString *key = SimpleResolveCellKey(cell, collectionView,
                                         &original);
    if (!key.length && indexPath &&
        indexPath.section >= 0 && indexPath.section <= 1) {
        // Batch479: never dead-end the editing long press on
        // a key-resolution miss; the grid order at the real
        // indexPath is the same identity source.
        NSArray<NSString *> *order =
            SimpleGridOrderKeys(indexPath.section == 1);
        NSInteger total = [collectionView
            numberOfItemsInSection:indexPath.section];
        if (total > 0 && (NSInteger)order.count == total &&
            indexPath.item >= 0 && indexPath.item < total)
            key = order[indexPath.item];
        if (key.length && !original.length)
            original = SimpleCapturedDisplayByKey[key];
    }
    if (!key.length) return nil;
    NSString *keyCopy = [key copy];
    NSString *originalCopy = [original copy];
    return [UIContextMenuConfiguration
        configurationWithIdentifier:indexPath
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            NSMutableArray<UIMenuElement *> *actions =
                [NSMutableArray array];
            [actions addObject:[UIAction
                actionWithTitle:@"改标签"
                image:[UIImage systemImageNamed:@"pencil"]
                identifier:nil
                handler:^(__kindof UIAction *action) {
                    [(id)SimplePrivacyTarget.shared
                        renameCustomAppForKey:keyCopy
                                 originalName:originalCopy];
                }]];
            [actions addObject:[UIAction
                actionWithTitle:@"改图标"
                image:[UIImage systemImageNamed:@"photo.on.rectangle"]
                identifier:nil
                handler:^(__kindof UIAction *action) {
                    [(id)SimplePrivacyTarget.shared
                        changeCustomIconForKey:keyCopy];
                }]];
            if (SimpleCustomLoad()[keyCopy]) {
                UIAction *restore = [UIAction
                    actionWithTitle:@"恢复默认"
                    image:[UIImage
                        systemImageNamed:@"arrow.counterclockwise"]
                    identifier:nil
                    handler:^(__kindof UIAction *action) {
                        [(id)SimplePrivacyTarget.shared
                            restoreCustomAppForKey:keyCopy];
                    }];
                restore.attributes =
                    UIMenuElementAttributesDestructive;
                [actions addObject:restore];
            }
            if (SimpleUninstallTargetForKey(keyCopy, originalCopy,
                                            nil, nil)) {
                UIAction *uninstall = [UIAction
                    actionWithTitle:@"卸载"
                    image:[UIImage systemImageNamed:@"trash"]
                    identifier:nil
                    handler:^(__kindof UIAction *action) {
                        [(id)SimplePrivacyTarget.shared
                            uninstallAppForKey:keyCopy
                                  originalName:originalCopy];
                    }];
                uninstall.attributes =
                    UIMenuElementAttributesDestructive;
                [actions addObject:uninstall];
            }
            return [UIMenu menuWithTitle:@"" children:actions];
        }];
}
static IMP SimpleOrigSkeletonLayout = NULL;
static void SimpleSkeletonLayout(id self, SEL _cmd) {
    ((void (*)(id, SEL))SimpleOrigSkeletonLayout)(self, _cmd);
    // Batch505: pending-auth probe skeletons are invisible
    // and must stay out of the accessibility tree too.
    ((UICollectionViewCell *)self).accessibilityElementsHidden =
        SimplePrivacyPendingOpen && !SimplePrivacyOpened;
    SimpleApplySkeletonCard((UICollectionViewCell *)self);
}
static BOOL SimpleCustomBlockInstalled = NO;
static void SimpleInstallCustomAppBlock(void) {
    if (SimpleCustomBlockInstalled) return;
    Class cellClass = SimpleHostClass(@"LCAppIconCell");
    Class gridClass = SimpleHostClass(@"LCAppGrid");
    if (!cellClass || !gridClass) return; // retry on tick
    Method m = class_getInstanceMethod(cellClass,
                                       @selector(layoutSubviews));
    if (m && method_getImplementation(m) != (IMP)SimpleCellLayout)
        SimpleOrigCellLayout =
            method_setImplementation(m, (IMP)SimpleCellLayout);
    m = class_getInstanceMethod(cellClass,
                                @selector(prepareForReuse));
    if (m && method_getImplementation(m) != (IMP)SimpleCellReuse)
        SimpleOrigCellReuse =
            method_setImplementation(m, (IMP)SimpleCellReuse);
    m = class_getInstanceMethod(gridClass, @selector(
        collectionView:contextMenuConfigurationForItemAtIndexPath:point:));
    if (m && method_getImplementation(m) != (IMP)SimpleGridContextMenu)
        SimpleOrigContextMenu =
            method_setImplementation(m, (IMP)SimpleGridContextMenu);
    m = class_getInstanceMethod(gridClass, @selector(
        collectionView:cellForItemAtIndexPath:));
    if (m && method_getImplementation(m) != (IMP)SimpleGridCellForItem)
        SimpleOrigCellForItem =
            method_setImplementation(m, (IMP)SimpleGridCellForItem);
    // Batch499: skeleton placeholders get the same
    // two-column card (see SimpleApplySkeletonCard).
    Class skeletonClass = SimpleHostClass(@"LCAppSkeletonCell");
    if (skeletonClass && !SimpleOrigSkeletonLayout) {
        Method sm = class_getInstanceMethod(skeletonClass,
            @selector(layoutSubviews));
        if (sm && method_getImplementation(sm) !=
                (IMP)SimpleSkeletonLayout)
            SimpleOrigSkeletonLayout =
                method_setImplementation(sm,
                    (IMP)SimpleSkeletonLayout);
    }
    SimpleCustomBlockInstalled =
        SimpleOrigCellLayout && SimpleOrigContextMenu &&
        SimpleOrigCellForItem && SimpleOrigSkeletonLayout;
}

static IMP SimpleOrigAppListSetEditing = NULL;
static IMP SimpleOrigGridDragItems = NULL;
static void SimpleAppListSetEditing(id self, SEL _cmd,
                                    BOOL editing, BOOL animated) {
    if (editing) {
        if (!SimpleEditEntryAllowed) return; // dropped: not "..."
        SimpleAppListEditing = YES;
        ((void (*)(id, SEL, BOOL, BOOL))
            SimpleOrigAppListSetEditing)(self, _cmd, editing, animated);
        if (!((UIViewController *)self).isEditing)
            SimpleAppListEditing = NO; // host canEditLayout refused
        return;
    }
    BOOL wasEditing = ((UIViewController *)self).isEditing;
    ((void (*)(id, SEL, BOOL, BOOL))
        SimpleOrigAppListSetEditing)(self, _cmd, editing, animated);
    SimpleAppListEditing = NO;
    SimpleGridOrderGeneration++;
    SimpleGridOrderCacheInvalidate();
    SimpleInvalidateModelCache();
    if (wasEditing) SimpleEditExitGeneration++;
    if (((UIViewController *)self).isViewLoaded)
        SimpleClearAllJiggle(((UIViewController *)self).view);
}
static void SimpleGridHoldBackground(id self, SEL _cmd, id gesture) {
}
static void SimpleGridDragWillBegin(id self, SEL _cmd, id session) {
}
static id SimpleGridDragItems(id self, SEL _cmd,
        UICollectionView *collectionView, id session,
        NSIndexPath *indexPath) {
    if (!SimpleEditingNow()) return @[];
    return ((id (*)(id, SEL, id, id, id))SimpleOrigGridDragItems)(
        self, _cmd, collectionView, session, indexPath);
}
static Method SimpleOwnMethod(Class cls, SEL sel) {
    unsigned count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method found = NULL;
    for (unsigned i = 0; i < count; i++)
        if (method_getName(methods[i]) == sel) {
            found = methods[i]; break;
        }
    free(methods);
    return found;
}
static BOOL SimpleEditGateInstalled = NO;
static void SimpleInstallEditGateBlock(void) {
    if (SimpleEditGateInstalled) return;
    Class appListClass = SimpleHostClass(@"LCAppListViewController");
    Class gridClass = SimpleHostClass(@"LCAppGrid");
    if (!appListClass || !gridClass) return; // retry on tick
    Method m = SimpleOwnMethod(appListClass,
        @selector(setEditing:animated:));
    if (m && method_getImplementation(m) !=
            (IMP)SimpleAppListSetEditing)
        SimpleOrigAppListSetEditing =
            method_setImplementation(m, (IMP)SimpleAppListSetEditing);
    BOOL holdInstalled = NO, dragWillBeginInstalled = NO;
    m = SimpleOwnMethod(gridClass, @selector(holdBackground:));
    if (m && method_getImplementation(m) !=
            (IMP)SimpleGridHoldBackground)
        holdInstalled =
            method_setImplementation(m, (IMP)SimpleGridHoldBackground) != NULL;
    m = SimpleOwnMethod(gridClass,
        @selector(collectionView:dragSessionWillBegin:));
    if (m && method_getImplementation(m) !=
            (IMP)SimpleGridDragWillBegin)
        dragWillBeginInstalled =
            method_setImplementation(m, (IMP)SimpleGridDragWillBegin) != NULL;
    m = SimpleOwnMethod(gridClass, @selector(
        collectionView:itemsForBeginningDragSession:atIndexPath:));
    if (m && method_getImplementation(m) != (IMP)SimpleGridDragItems)
        SimpleOrigGridDragItems =
            method_setImplementation(m, (IMP)SimpleGridDragItems);
    SimpleEditGateInstalled =
        SimpleOrigAppListSetEditing && SimpleOrigGridDragItems &&
        holdInstalled && dragWillBeginInstalled;
}


static void SimpleSetTwoColumnDisplay(BOOL twoColumn) {
    if (SimpleTwoColumnDisplay() == twoColumn) return;
    SimpleTwoColumnCached = twoColumn ? 1 : 0;
    [NSUserDefaults.standardUserDefaults
        setBool:twoColumn forKey:@"SimpleTwoColumnDisplay"];
    [NSUserDefaults.standardUserDefaults synchronize];
    // Menu checkmarks must rebuild on next apply.
    SimpleOverflowMenuSignature = nil;
    UIWindow *window = SimpleHostWindow();
    UICollectionView *grid = window
        ? SimpleFindAppCollection(window) : nil;
    if (grid) {
        [grid.collectionViewLayout invalidateLayout];
        [grid reloadData];
        [grid layoutIfNeeded];
    }
    if (window) SimpleApplyToolbar(window);
}
static UIMenu *SimpleDisplaySchemeMenu(void) {
    BOOL twoColumn = SimpleTwoColumnDisplay();
    UIAction *standard = [UIAction
        actionWithTitle:@"标准显示"
        image:[UIImage systemImageNamed:@"square.grid.3x3"]
        identifier:nil handler:^(__kindof UIAction *action) {
            SimpleSetTwoColumnDisplay(NO);
        }];
    standard.state = twoColumn ? UIMenuElementStateOff
                               : UIMenuElementStateOn;
    UIAction *two = [UIAction
        actionWithTitle:@"一行两列"
        image:[UIImage systemImageNamed:@"square.grid.2x2"]
        identifier:nil handler:^(__kindof UIAction *action) {
            SimpleSetTwoColumnDisplay(YES);
        }];
    two.state = twoColumn ? UIMenuElementStateOn
                          : UIMenuElementStateOff;
    return [UIMenu menuWithTitle:@"显示方案"
        image:[UIImage systemImageNamed:@"rectangle.grid.2x2"]
        identifier:nil options:0 children:@[standard, two]];
}
static void SimpleEnsureToolbarItems(void) {
    if (SimpleWallpaperFileState < 0)
        SimpleWallpaperFileState =
            [NSFileManager.defaultManager
                fileExistsAtPath:SimpleWallpaperPath()] ? 1 : 0;
    BOOL hasWallpaper = SimpleWallpaperFileState == 1;
    static NSInteger SimpleWallpaperMenuState = -1;
    if (!SimpleWallpaperItem) {
        SimpleWallpaperItem = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"photo.on.rectangle"]
            menu:nil];
        SimpleWallpaperItem.title = @"更换壁纸";
        SimpleWallpaperItem.accessibilityLabel = @"更换壁纸";
        SimpleWallpaperMenuState = -1;
    }
    if (SimpleWallpaperMenuState != (NSInteger)hasWallpaper) {
        SimpleWallpaperMenuState = (NSInteger)hasWallpaper;
        UIAction *choose = [UIAction actionWithTitle:@"选择图片"
            image:[UIImage systemImageNamed:@"photo.on.rectangle"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [SimplePrivacyTarget.shared chooseWallpaper];
            }];
        UIAction *reset = [UIAction actionWithTitle:@"恢复默认"
            image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [SimplePrivacyTarget.shared resetWallpaper];
            }];
        if (!hasWallpaper) reset.attributes = UIMenuElementAttributesDisabled;
        SimpleWallpaperItem.menu = [UIMenu menuWithTitle:@""
            children:@[choose, reset]];
    }
    if (!SimplePrivacyItem) {
        SimplePrivacyItem = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"shield.lefthalf.filled"]
            style:UIBarButtonItemStylePlain
            target:SimplePrivacyTarget.shared
            action:@selector(shieldTapped)];
        SimplePrivacyItem.title = @"隐私空间";
        SimplePrivacyItem.accessibilityLabel = @"隐私空间";
    }
    // Batch486: never let a rebuild leave it visible but
    // unwired/disabled.
    if (!SimplePrivacyItem.enabled) SimplePrivacyItem.enabled = YES;
    if (SimplePrivacyItem.target != SimplePrivacyTarget.shared)
        SimplePrivacyItem.target = SimplePrivacyTarget.shared;
    if (SimplePrivacyItem.action != @selector(shieldTapped))
        SimplePrivacyItem.action = @selector(shieldTapped);
    {
        // Perf: capability + dlsym resolved once; the
        // writes themselves are idempotent constants.
        static NSInteger visibilityHigh = 0;
        static BOOL visibilityKnown = NO;
        static BOOL sharesKnown = NO;
        if (!visibilityKnown) {
            visibilityKnown = YES;
            NSInteger *high = (NSInteger *)dlsym(RTLD_DEFAULT,
                "UIBarButtonItemVisibilityPriorityHigh");
            if (high) visibilityHigh = *high;
            sharesKnown = [SimplePrivacyItem respondsToSelector:
                @selector(setSharesBackground:)];
        }
        if (sharesKnown)
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                SimplePrivacyItem, @selector(setSharesBackground:), NO);
        if (visibilityHigh &&
            [SimplePrivacyItem respondsToSelector:
                @selector(setVisibilityPriority:)])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                SimplePrivacyItem,
                @selector(setVisibilityPriority:),
                visibilityHigh);
    }
    if (!SimplePrivacyGroup ||
        ![SimplePrivacyGroup.barButtonItems
            containsObject:SimplePrivacyItem])
        SimplePrivacyGroup = [UIBarButtonItemGroup
            fixedGroupWithRepresentativeItem:nil
            items:@[SimplePrivacyItem]];
    if (!SimpleOverflowItem) {
        // Batch550: outline gear at light weight — the
        // filled variant read as a solid blob in the
        // glass circle; the outline keeps teeth and hub
        // detail fine.
        SimpleOverflowItem = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"gearshape"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithWeight:
                        UIImageSymbolWeightLight]]
            menu:nil];
        SimpleOverflowItem.accessibilityLabel = @"更多";
        SimpleOverflowMenuSignature = nil;
    }
    {
        // Perf: capability + dlsym resolved once; the
        // writes themselves are idempotent constants.
        static NSInteger visibilityHigh = 0;
        static BOOL visibilityKnown = NO;
        static BOOL sharesKnown = NO;
        if (!visibilityKnown) {
            visibilityKnown = YES;
            NSInteger *high = (NSInteger *)dlsym(RTLD_DEFAULT,
                "UIBarButtonItemVisibilityPriorityHigh");
            if (high) visibilityHigh = *high;
            sharesKnown = [SimpleOverflowItem respondsToSelector:
                @selector(setSharesBackground:)];
        }
        if (sharesKnown)
            ((void (*)(id, SEL, BOOL))objc_msgSend)(
                SimpleOverflowItem, @selector(setSharesBackground:), NO);
        if (visibilityHigh &&
            [SimpleOverflowItem respondsToSelector:
                @selector(setVisibilityPriority:)])
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                SimpleOverflowItem,
                @selector(setVisibilityPriority:),
                visibilityHigh);
    }
}
static NSString *SimpleBarItemTitle(UIBarButtonItem *barItem) {
    return barItem.primaryAction.title ?: barItem.title ?:
        barItem.accessibilityLabel ?: @"";
}
static BOOL SimpleTitleLooksLikeEdit(NSString *title) {
    static NSArray<NSString *> *words;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        words = @[@"edit", @"编辑", @"編輯", @"編集", @"수정",
            @"bearbeiten", @"modifier", @"editar", @"modifica",
            @"bewerk", @"redigera", @"düzenle", @"chỉnh", @"sửa",
            @"редакт", @"edytuj", @"upravit", @"szerkeszt", @"muokkaa",
            @"rediger", @"редагувати", @"uredi", @"editare"];
    });
    NSString *t = title.lowercaseString;
    for (NSString *word in words)
        if ([t containsString:word]) return YES;
    return NO;
}
static BOOL SimpleTitleLooksLikeAdd(NSString *title) {
    static NSArray<NSString *> *words;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        words = @[@"add", @"添加", @"新增", @"追加", @"추가",
            @"hinzufügen", @"ajouter", @"añadir", @"aggiungi",
            @"toevoegen", @"lägg till", @"ekle", @"thêm", @"добавить",
            @"dodaj", @"adicionar", @"přidat", @"hozzáad", @"lisää",
            @"tilføj", @"додати"];
    });
    NSString *t = title.lowercaseString;
    for (NSString *word in words)
        if ([t containsString:word]) return YES;
    return NO;
}
static NSArray<UIBarButtonItem *> *SimpleTransformHostItems(
        NSArray<UIBarButtonItem *> *hostItems,
        UIViewController *appList) {
    SimpleEnsureToolbarItems();
    static NSSet<NSString *> *helpTitles, *linkTitles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        helpTitles = [NSSet setWithArray:@[
            @"LiveContainer帮助", @"LiveContainer 協助", @"LiveContainer Help",
            @"Hilfe für LiveContainer", @"Ayuda de LiveContainer",
            @"Aide LiveContainer", @"Aiuto LiveContainer",
            @"LiveContainerの使いかた", @"LiveContainer 도움말",
            @"Pomoc z LiveContainer", @"Ajuda do LiveContainer",
            @"Помощь по LiveContainer", @"LiveContainer hjälp",
            @"LiveContainer Yardım", @"Trợ giúp LiveContainer"]];
        linkTitles = [NSSet setWithArray:@[
            @"打开链接", @"開啟連結", @"Open Link", @"Link öffnen",
            @"Abrir enlace", @"Ouvrir le lien", @"Apri link",
            @"リンクを開く", @"링크 열기", @"Otwórz Łącze",
            @"Abrir Link", @"Открыть ссылку", @"Öppna länk",
            @"Bağlantıyı aç", @"Mở Liên kết"]];
    });
    NSMutableArray<UIBarButtonItem *> *candidates = [NSMutableArray array];
    for (UIBarButtonItem *barItem in hostItems ?: @[]) {
        if (barItem == SimplePrivacyItem || barItem == SimpleOverflowItem)
            continue;
        [candidates addObject:barItem];
    }
    NSMutableArray<UIBarButtonItem *> *menuItems = [NSMutableArray array];
    NSMutableArray<UIBarButtonItem *> *actionItems = [NSMutableArray array];
    for (UIBarButtonItem *barItem in candidates) {
        NSString *t = SimpleBarItemTitle(barItem);
        if ([helpTitles containsObject:t] || [linkTitles containsObject:t] ||
            barItem == SimpleWallpaperItem) continue;
        if (barItem.menu) [menuItems addObject:barItem];
        else if (barItem.primaryAction || barItem.action)
            [actionItems addObject:barItem];
    }
    UIBarButtonItem *addItem = nil, *editItem = nil;
    for (UIBarButtonItem *barItem in menuItems) {
        if ([barItem.title isEqualToString:@"添加 App"] ||
            SimpleTitleLooksLikeAdd(SimpleBarItemTitle(barItem))) {
            addItem = barItem; break;
        }
        for (UIMenuElement *child in barItem.menu.children ?: @[]) {
            NSString *ct = child.title.lowercaseString ?: @"";
            if ([ct containsString:@"ipa"] || [ct containsString:@"url"] ||
                SimpleTitleLooksLikeAdd(child.title ?: @"")) {
                addItem = barItem; break;
            }
        }
        if (addItem) break;
    }
    if (!addItem && menuItems.count == 1) addItem = menuItems.firstObject;
    for (UIBarButtonItem *barItem in actionItems) {
        if ([barItem.title isEqualToString:@"编辑桌面"] ||
            SimpleTitleLooksLikeEdit(SimpleBarItemTitle(barItem))) {
            editItem = barItem; break;
        }
    }
    if (!editItem && actionItems.count == 1)
        editItem = actionItems.firstObject;
    NSMutableArray<UIBarButtonItem *> *overflow = [NSMutableArray array];
    for (UIBarButtonItem *barItem in candidates) {
        if (barItem == SimpleWallpaperItem) {
            if (![overflow containsObject:barItem])
                [overflow addObject:barItem];
            continue;
        }
        NSString *t = SimpleBarItemTitle(barItem);
        if ([helpTitles containsObject:t]) {
            if (SimpleWallpaperItem &&
                ![overflow containsObject:SimpleWallpaperItem])
                [overflow addObject:SimpleWallpaperItem];
            continue;
        }
        if ([linkTitles containsObject:t]) continue;
        if (barItem == addItem &&
            ![barItem.title isEqualToString:@"添加 App"]) {
            barItem.title = @"添加 App";
            barItem.accessibilityLabel = @"添加 App";
            if (!barItem.image)
                barItem.image = [UIImage systemImageNamed:@"plus"];
            UIMenu *old = barItem.menu;
            if (old)
                barItem.menu = [UIMenu menuWithTitle:@"添加 App"
                    image:old.image ?: [UIImage systemImageNamed:@"plus"]
                    identifier:old.identifier
                    options:old.options children:old.children ?: @[]];
        }
        if (barItem == editItem &&
            ![barItem.title isEqualToString:@"编辑桌面"]) {
            __weak UIViewController *weakList =
                appList ?: SimpleAppListVCRef;
            barItem.primaryAction = [UIAction
                actionWithTitle:@"编辑桌面"
                image:[UIImage systemImageNamed:@"square.grid.2x2"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    SimpleEditEntryAllowed = YES;
                    [weakList setEditing:YES animated:YES];
                    SimpleEditEntryAllowed = NO;
                    SimpleSyncEditingState();
                }];
            barItem.title = @"编辑桌面";
            barItem.accessibilityLabel = @"编辑桌面";
        }
        if (!barItem.menu && !barItem.primaryAction &&
            !(barItem.target && barItem.action))
            continue;
        if (![overflow containsObject:barItem])
            [overflow addObject:barItem];
    }
    if (addItem) SimpleCachedAddItem = addItem;
    if (editItem) SimpleCachedEditItem = editItem;
    return overflow;
}
static void SimpleApplyTransformedToolbar(UINavigationItem *item) {
    SimpleEnsureToolbarItems();
    // Perf: unchanged overflow inputs + already-pinned
    // groups skip the rebuild/signature/menu work. Host
    // writes arrive through the setter hooks, which
    // replace the stored overflow arrays.
    {
        static NSArray *lastLeft, *lastRight;
        static NSInteger lastScheme = -1;
        static NSInteger lastWallpaperState = -1;
        static UIMenu *lastAddMenu;
        static NSUInteger lastAddMenuChildren = 0;
        static NSUInteger lastOverflowHash = 0;
        // Cheap in-place-mutation fingerprint: item count
        // plus title hashes, no allocation.
        NSUInteger overflowHash = SimpleLeftOverflow.count * 31 +
            SimpleRightOverflow.count;
        for (UIBarButtonItem *barItem in SimpleLeftOverflow)
            overflowHash = overflowHash * 31 +
                SimpleBarItemTitle(barItem).hash;
        for (UIBarButtonItem *barItem in SimpleRightOverflow)
            overflowHash = overflowHash * 31 +
                SimpleBarItemTitle(barItem).hash;
        NSInteger scheme = SimpleTwoColumnDisplay() ? 1 : 0;
        if (lastLeft == SimpleLeftOverflow &&
            lastRight == SimpleRightOverflow &&
            lastOverflowHash == overflowHash &&
            lastScheme == scheme &&
            lastWallpaperState == SimpleWallpaperFileState &&
            lastAddMenu == SimpleCachedAddItem.menu &&
            lastAddMenuChildren ==
                SimpleCachedAddItem.menu.children.count &&
            SimpleOverflowMenuSignature &&
            [item.leadingItemGroups isEqual:@[SimplePrivacyGroup]] &&
            [@[SimpleOverflowItem]
                isEqual:item.rightBarButtonItems ?: @[]])
            return;
        lastLeft = SimpleLeftOverflow;
        lastRight = SimpleRightOverflow;
        lastScheme = scheme;
        lastWallpaperState = SimpleWallpaperFileState;
        lastAddMenu = SimpleCachedAddItem.menu;
        lastAddMenuChildren =
            SimpleCachedAddItem.menu.children.count;
        lastOverflowHash = overflowHash;
    }
    NSMutableArray<UIBarButtonItem *> *overflow =
        [NSMutableArray array];
    for (UIBarButtonItem *barItem in SimpleLeftOverflow ?: @[])
        if (![overflow containsObject:barItem])
            [overflow addObject:barItem];
    for (UIBarButtonItem *barItem in SimpleRightOverflow ?: @[])
        if (![overflow containsObject:barItem])
            [overflow addObject:barItem];
    // Batch484: host dropped the add item (installing
    // spinner / multi-LC) or a stale-editing side write
    // cleared it -- put the cached entries back and pin a
    // canonical order so the menu never loses or shuffles
    // 添加 App / 编辑桌面 / 更换壁纸 between writes.
    if (SimpleCachedAddItem &&
        ![overflow containsObject:SimpleCachedAddItem])
        [overflow insertObject:SimpleCachedAddItem atIndex:0];
    if (SimpleCachedEditItem &&
        ![overflow containsObject:SimpleCachedEditItem])
        [overflow insertObject:SimpleCachedEditItem
            atIndex:MIN((NSUInteger)1, overflow.count)];
    NSMutableArray<UIBarButtonItem *> *ordered =
        [NSMutableArray array];
    for (NSString *want in @[@"添加 App", @"编辑桌面",
                             @"更换壁纸"])
        for (UIBarButtonItem *barItem in overflow)
            if ([barItem.title isEqualToString:want] &&
                ![ordered containsObject:barItem])
                [ordered addObject:barItem];
    for (UIBarButtonItem *barItem in overflow)
        if (![ordered containsObject:barItem])
            [ordered addObject:barItem];
    overflow = ordered;
    if (![overflow containsObject:SimpleWallpaperItem]) {
        NSUInteger at = overflow.count;
        for (NSUInteger i = 0; i < overflow.count; i++)
            if ([overflow[i].title isEqualToString:@"编辑桌面"] ||
                [overflow[i].title isEqualToString:@"添加 App"]) {
                at = i + 1;
                if ([overflow[i].title
                        isEqualToString:@"编辑桌面"]) break;
            }
        if (SimpleWallpaperItem)
            [overflow insertObject:SimpleWallpaperItem
                atIndex:MIN(at, overflow.count)];
    }
    NSMutableString *signature = [NSMutableString
        stringWithFormat:@"scheme:%d",
        SimpleTwoColumnDisplay() ? 1 : 0];
    for (UIBarButtonItem *barItem in overflow) {
        [signature appendFormat:@"|%@",
            barItem.title ?: barItem.primaryAction.title ?:
            barItem.accessibilityLabel ?: @""];
        for (UIMenuElement *child in barItem.menu.children ?: @[])
            [signature appendFormat:@"/%@:%ld", child.title,
             [child isKindOfClass:UIAction.class]
                 ? (long)((UIAction *)child).attributes : 0L];
    }
    if (![signature isEqualToString:SimpleOverflowMenuSignature]) {
        SimpleOverflowMenuSignature = [signature copy];
        NSMutableArray<UIMenuElement *> *children =
            [NSMutableArray array];
        for (UIBarButtonItem *barItem in overflow) {
            if (barItem.menu) {
                NSString *title = barItem.title ?:
                    barItem.primaryAction.title ?:
                    barItem.accessibilityLabel ?: @"";
                UIImage *image = barItem.image ?:
                    barItem.primaryAction.image;
                if (!image &&
                    [title isEqualToString:@"添加 App"])
                    image = [UIImage systemImageNamed:@"plus"];
                [children addObject:[UIMenu menuWithTitle:title
                    image:image identifier:nil options:0
                    children:barItem.menu.children ?: @[]]];
            } else if (barItem.primaryAction) {
                [children addObject:barItem.primaryAction];
            } else if (barItem.target && barItem.action) {
                __weak UIBarButtonItem *weakItem = barItem;
                [children addObject:[UIAction
                    actionWithTitle:barItem.title ?:
                        barItem.accessibilityLabel ?: @""
                    image:barItem.image identifier:nil
                    handler:^(__kindof UIAction *action) {
                        UIBarButtonItem *strongItem = weakItem;
                        if (strongItem && strongItem.target &&
                            [strongItem.target
                                respondsToSelector:strongItem.action])
                            ((void (*)(id, SEL, id))objc_msgSend)(
                                strongItem.target, strongItem.action,
                                strongItem);
                    }]];
            }
            // Batch484: display scheme selector sits right
            // under 编辑桌面 in the same menu.
            if ([barItem.title isEqualToString:@"编辑桌面"])
                [children addObject:SimpleDisplaySchemeMenu()];
        }
        BOOL hasScheme = NO;
        for (UIMenuElement *child in children)
            if ([child.title isEqualToString:@"显示方案"])
                hasScheme = YES;
        if (!hasScheme)
            [children addObject:SimpleDisplaySchemeMenu()];
        SimpleOverflowItem.menu = [UIMenu menuWithTitle:@""
            children:children];
    }
    SimpleApplyingToolbar = YES;
    if (![item.leadingItemGroups isEqual:@[SimplePrivacyGroup]]) {
        if (SimpleOrigSetLeadingGroups)
            ((void (*)(id, SEL, id))SimpleOrigSetLeadingGroups)(
                item, @selector(setLeadingItemGroups:),
                @[SimplePrivacyGroup]);
        else
            item.leadingItemGroups = @[SimplePrivacyGroup];
    }
    if (![@[SimpleOverflowItem]
            isEqual:item.rightBarButtonItems ?: @[]]) {
        if (SimpleOrigSetRightItems)
            ((void (*)(id, SEL, id))SimpleOrigSetRightItems)(
                item, @selector(setRightBarButtonItems:),
                @[SimpleOverflowItem]);
        else
            item.rightBarButtonItems = @[SimpleOverflowItem];
    }
    SimpleApplyingToolbar = NO;
}
static BOOL SimpleToolbarInterceptable(id item) {
    return !SimpleApplyingToolbar && SimpleIsAppListNavItem(item);
}
// Batch486 (移动位置来回调): the shield kept shifting
// back and forth because editing writes went through raw
// (leading groups left to whatever the host last set) and
// the next non-editing transform pinned it again. Pin the
// same leading group in every state so its position never
// moves between editing / installing / normal writes.
static void SimplePinPrivacyGroup(UINavigationItem *item) {
    if (!item) return;
    SimpleEnsureToolbarItems();
    if (!SimplePrivacyGroup) return;
    if ([item.leadingItemGroups isEqual:@[SimplePrivacyGroup]])
        return;
    BOOL wasApplying = SimpleApplyingToolbar;
    SimpleApplyingToolbar = YES;
    if (SimpleOrigSetLeadingGroups)
        ((void (*)(id, SEL, id))SimpleOrigSetLeadingGroups)(
            item, @selector(setLeadingItemGroups:),
            @[SimplePrivacyGroup]);
    else
        item.leadingItemGroups = @[SimplePrivacyGroup];
    SimpleApplyingToolbar = wasApplying;
}
static void SimpleSetLeftItems(id self, SEL _cmd,
                               NSArray<UIBarButtonItem *> *items) {
    if (!SimpleToolbarInterceptable(self)) {
        ((void (*)(id, SEL, id))SimpleOrigSetLeftItems)(
            self, _cmd, items);
        return;
    }
    if (SimpleEditingNow()) {
        // Batch484: do not clear the stored sides here; a
        // stale editing flag on the exit write wiped the
        // add item until the next full toolbar rebuild.
        SimpleApplyingToolbar = YES;
        ((void (*)(id, SEL, id))SimpleOrigSetLeftItems)(
            self, _cmd, items);
        SimpleApplyingToolbar = NO;
        SimplePinPrivacyGroup((UINavigationItem *)self);
        return;
    }
    SimpleLeftOverflow = SimpleTransformHostItems(
        items ?: @[], SimpleAppListVCRef);
    SimpleApplyTransformedToolbar((UINavigationItem *)self);
}
static void SimpleSetRightItems(id self, SEL _cmd,
                                NSArray<UIBarButtonItem *> *items) {
    if (!SimpleToolbarInterceptable(self) || SimpleEditingNow()) {
        BOOL interceptable = SimpleToolbarInterceptable(self);
        SimpleApplyingToolbar = YES;
        ((void (*)(id, SEL, id))SimpleOrigSetRightItems)(
            self, _cmd, items);
        SimpleApplyingToolbar = NO;
        if (interceptable)
            SimplePinPrivacyGroup((UINavigationItem *)self);
        return;
    }
    SimpleRightOverflow = SimpleTransformHostItems(
        items, SimpleAppListVCRef);
    SimpleApplyTransformedToolbar((UINavigationItem *)self);
}
static void SimpleSetLeftItem(id self, SEL _cmd,
                              UIBarButtonItem *item) {
    if (!SimpleToolbarInterceptable(self)) {
        ((void (*)(id, SEL, id))SimpleOrigSetLeftItem)(
            self, _cmd, item);
        return;
    }
    SimpleSetLeftItems(self, @selector(setLeftBarButtonItems:),
                       item ? @[item] : nil);
}
static void SimpleSetRightItem(id self, SEL _cmd,
                               UIBarButtonItem *item) {
    if (!SimpleToolbarInterceptable(self)) {
        ((void (*)(id, SEL, id))SimpleOrigSetRightItem)(
            self, _cmd, item);
        return;
    }
    SimpleSetRightItems(self, @selector(setRightBarButtonItems:),
                        item ? @[item] : nil);
}
static NSArray<UIBarButtonItem *> *SimpleGroupItems(
        NSArray<UIBarButtonItemGroup *> *groups) {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
    for (UIBarButtonItemGroup *group in groups ?: @[])
        [items addObjectsFromArray:group.barButtonItems ?: @[]];
    return items;
}
static void SimpleSetLeadingGroups(id self, SEL _cmd,
                                   NSArray<UIBarButtonItemGroup *> *groups) {
    if (!SimpleToolbarInterceptable(self)) {
        ((void (*)(id, SEL, id))SimpleOrigSetLeadingGroups)(
            self, _cmd, groups);
        return;
    }
    SimpleSetLeftItems(self, @selector(setLeftBarButtonItems:),
                       SimpleGroupItems(groups));
}
static void SimpleSetTrailingGroups(id self, SEL _cmd,
                                    NSArray<UIBarButtonItemGroup *> *groups) {
    if (!SimpleToolbarInterceptable(self)) {
        ((void (*)(id, SEL, id))SimpleOrigSetTrailingGroups)(
            self, _cmd, groups);
        return;
    }
    SimpleSetRightItems(self, @selector(setRightBarButtonItems:),
                        SimpleGroupItems(groups));
}
static NSString *SimpleStripCountParagraph(NSString *text) {
    if (!text.length) return text;
    NSMutableArray<NSString *> *keep = [NSMutableArray array];
    BOOL changed = NO;
    for (NSString *para in [text componentsSeparatedByString:@"\n\n"]) {
        BOOL isCount = para.length < 40 &&
            ([para rangeOfString:@"个 App"].location != NSNotFound ||
             [para rangeOfString:@"个App"].location != NSNotFound ||
             [para.lowercaseString rangeOfString:@" apps"].location
                 != NSNotFound);
        if (isCount) changed = YES;
        else [keep addObject:para];
    }
    return changed ? [keep componentsJoinedByString:@"\n\n"] : text;
}
static void SimpleLabelSetText(id self, SEL _cmd, NSString *text) {
    // Perf: this swizzle sees every UILabel in the app.
    // Only text that could carry a count paragraph pays
    // the superview/class check.
    if (text.length &&
        ([text containsString:@"个 App"] ||
         [text containsString:@"个App"] ||
         [text rangeOfString:@" apps"
                     options:NSCaseInsensitiveSearch].location !=
             NSNotFound)) {
        UIView *superview = ((UILabel *)self).superview;
        if (superview) {
            if (!SimpleGridLabelClass)
                SimpleGridLabelClass =
                    SimpleHostClass(@"LCAppGridLabel");
            BOOL gridLabel = SimpleGridLabelClass
                ? [superview isKindOfClass:SimpleGridLabelClass]
                : SimpleClassNameContains(superview.class,
                      @"LCAppGridLabel");
            if (gridLabel) text = SimpleStripCountParagraph(text);
        }
    }
    ((void (*)(id, SEL, NSString *))SimpleOrigLabelSetText)(
        self, _cmd, text);
}
static void SimpleInstallToolbarBlock(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method m;
        m = class_getInstanceMethod(UINavigationItem.class,
            @selector(setLeftBarButtonItems:));
        if (m) SimpleOrigSetLeftItems =
            method_setImplementation(m, (IMP)SimpleSetLeftItems);
        m = class_getInstanceMethod(UINavigationItem.class,
            @selector(setRightBarButtonItems:));
        if (m) SimpleOrigSetRightItems =
            method_setImplementation(m, (IMP)SimpleSetRightItems);
        m = class_getInstanceMethod(UINavigationItem.class,
            @selector(setLeftBarButtonItem:));
        if (m) SimpleOrigSetLeftItem =
            method_setImplementation(m, (IMP)SimpleSetLeftItem);
        m = class_getInstanceMethod(UINavigationItem.class,
            @selector(setRightBarButtonItem:));
        if (m) SimpleOrigSetRightItem =
            method_setImplementation(m, (IMP)SimpleSetRightItem);
        m = class_getInstanceMethod(UINavigationItem.class,
            @selector(setLeadingItemGroups:));
        if (m) SimpleOrigSetLeadingGroups =
            method_setImplementation(m, (IMP)SimpleSetLeadingGroups);
        m = class_getInstanceMethod(UINavigationItem.class,
            @selector(setTrailingItemGroups:));
        if (m) SimpleOrigSetTrailingGroups =
            method_setImplementation(m, (IMP)SimpleSetTrailingGroups);
        m = class_getInstanceMethod(UILabel.class,
            @selector(setText:));
        if (m) SimpleOrigLabelSetText =
            method_setImplementation(m, (IMP)SimpleLabelSetText);
    });
}
static void SimpleApplyToolbar(UIWindow *window) {
    UIViewController *appList = SimpleFindAppListVC(window.rootViewController);
    if (!appList) return;
    SimpleAppListVCRef = appList;
    SimpleSyncEditingState();
    if (appList.isEditing) {
        // Batch486: keep the shield pinned while editing
        // instead of returning with whatever leading
        // groups the host last wrote (position flip-flop).
        SimplePinPrivacyGroup(appList.navigationItem);
        return;
    }
    SimpleEnsureToolbarItems();
    UINavigationItem *item = appList.navigationItem;
    BOOL leadingOK = [item.leadingItemGroups
        isEqual:@[SimplePrivacyGroup]];
    NSMutableArray<UIBarButtonItem *> *combined =
        [NSMutableArray array];
    for (UIBarButtonItem *barItem in SimpleLeftOverflow ?: @[])
        if (![combined containsObject:barItem])
            [combined addObject:barItem];
    for (UIBarButtonItem *barItem in SimpleRightOverflow ?: @[])
        if (![combined containsObject:barItem])
            [combined addObject:barItem];
    if (SimpleCachedAddItem &&
        ![combined containsObject:SimpleCachedAddItem])
        [combined insertObject:SimpleCachedAddItem atIndex:0];
    if (SimpleCachedEditItem &&
        ![combined containsObject:SimpleCachedEditItem])
        [combined addObject:SimpleCachedEditItem];
    if (leadingOK && combined.count &&
        [@[SimpleOverflowItem]
            isEqual:item.rightBarButtonItems ?: @[]]) {
        SimpleApplyTransformedToolbar(item);
        return;
    }
    if (leadingOK && !combined.count &&
        [item.rightBarButtonItems containsObject:SimpleOverflowItem])
        return; // already transformed, stored sides just not seeded
    NSMutableArray<UIBarButtonItem *> *hostItems =
        [NSMutableArray array];
    [hostItems addObjectsFromArray:
        SimpleGroupItems(item.leadingItemGroups)];
    [hostItems addObjectsFromArray:item.rightBarButtonItems ?: @[]];
    SimpleLeftOverflow = SimpleTransformHostItems(hostItems, appList);
    SimpleRightOverflow = nil;
    SimpleApplyTransformedToolbar(item);
}
static UIImage *SimpleCategoryRowIcon(UIImage *icon) {
    if (![icon isKindOfClass:UIImage.class] || !icon.size.width)
        return nil;
    CGFloat side = 32;
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc]
            initWithSize:CGSizeMake(side, side) format:format];
    UIImage *row = [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *ctx) {
            CGRect rect = CGRectMake(0, 0, side, side);
            [[UIBezierPath bezierPathWithRoundedRect:rect
                cornerRadius:side * 16.0 / 60.0] addClip];
            CGFloat scale = MAX(side / icon.size.width,
                                side / icon.size.height);
            CGSize draw = CGSizeMake(icon.size.width * scale,
                                     icon.size.height * scale);
            [icon drawInRect:CGRectMake((side - draw.width) / 2,
                                        (side - draw.height) / 2,
                                        draw.width, draw.height)];
        }];
    return [row imageWithRenderingMode:
        UIImageRenderingModeAlwaysOriginal];
}
static UIImage *SimpleCategoryAppIcon(id model, NSString *key,
                                      UIWindow *window) {
    UIImage *custom = SimpleCustomIconImage(key);
    if (custom) return SimpleCategoryRowIcon(custom);
    BOOL dark = window.traitCollection
        .userInterfaceStyle == UIUserInterfaceStyleDark;
    NSString *bundlePath = nil;
    @try {
        id info = [model valueForKey:@"appInfo"];
        SEL sel = @selector(iconIsDarkIcon:);
        if (info && [info respondsToSelector:sel]) {
            UIImage *icon = ((UIImage *(*)(id, SEL, BOOL))
                objc_msgSend)(info, sel, dark);
            if ([icon isKindOfClass:UIImage.class] &&
                icon.size.width)
                return SimpleCategoryRowIcon(icon);
        }
        if (info && [info respondsToSelector:
                @selector(bundlePath)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(
                info, @selector(bundlePath));
            if ([v isKindOfClass:NSString.class]) bundlePath = v;
        }
    } @catch (NSException *e) {}
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    if (bundlePath.length &&
        [bundlePath.pathExtension isEqualToString:@"app"] &&
        ![bundlePath.stringByStandardizingPath containsString:@"/../"])
        [dirs addObject:bundlePath];
    NSRange bar = [key rangeOfString:@"|"];
    if (bar.location != NSNotFound) {
        NSString *relative =
            [key substringFromIndex:bar.location + 1];
        if (SimpleSafeRelativePath(relative)) {
            NSString *privateDir = SimpleValidatedChildPath(
                SimpleApplicationsRoot(), relative);
            if (privateDir) [dirs addObject:privateDir];
            NSString *groupID = SimpleSharedGroupID();
            NSURL *groupURL = groupID.length
                ? [NSFileManager.defaultManager
                    containerURLForSecurityApplicationGroupIdentifier:
                        groupID] : nil;
            if (groupURL.path) {
                NSString *groupDir = SimpleValidatedChildPath(
                    [groupURL.path stringByAppendingPathComponent:@"Applications"],
                    relative);
                if (groupDir) [dirs addObject:groupDir];
            }
        }
    }
    NSArray<NSString *> *names = dark
        ? @[@"LCAppIconDark.png", @"LCAppIconLight.png"]
        : @[@"LCAppIconLight.png", @"LCAppIconDark.png"];
    for (NSString *dir in dirs)
        for (NSString *name in names) {
            UIImage *icon = [UIImage imageWithContentsOfFile:
                [dir stringByAppendingPathComponent:name]];
            if (icon.size.width)
                return SimpleCategoryRowIcon(icon);
        }
    return nil;
}
static NSArray<NSDictionary *> *SimpleAllNormalApps(UIWindow *window) {
    SimpleRefreshModelCache(NO);
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    UICollectionView *grid = SimpleFindAppCollection(window);
    id groups = nil;
    @try {
        groups = [(id)grid.delegate valueForKey:@"groups"];
    } @catch (NSException *e) {}
    NSArray *section0 = ([groups isKindOfClass:NSArray.class] &&
        [groups count] > 0 &&
        [groups[0] isKindOfClass:NSArray.class]) ? groups[0] : nil;
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id model in section0 ?: @[]) {
        if (!model || model == NSNull.null) continue;
        NSString *display = nil;
        NSString *key = SimpleModelKey(model, &display);
        if (!key.length || [seen containsObject:key]) continue;
        [seen addObject:key];
        NSString *custom = SimpleCustomLoad()[key][@"label"];
        NSString *name = ([custom isKindOfClass:NSString.class] &&
            custom.length) ? custom : (display ?: key);
        [out addObject:[@{
            @"key": key, @"name": name,
            @"display": display ?: @""} mutableCopy]];
    }
    if (!out.count) {
        for (UICollectionViewCell *cell in grid.visibleCells) {
            if (!SimpleIsIconCell(cell)) continue;
            NSIndexPath *ip = [grid indexPathForCell:cell];
            if (!ip || ip.section != 0) continue;
            NSString *original = nil;
            NSString *key = SimpleResolveCellKey(cell, grid, &original);
            if (!key.length || [seen containsObject:key]) continue;
            [seen addObject:key];
            [out addObject:[@{
                @"key": key, @"name": original ?: key,
                @"display": original ?: @""} mutableCopy]];
        }
    }
    NSInteger total = grid && grid.numberOfSections > 0
        ? [grid numberOfItemsInSection:0] : 0;
    NSArray<NSString *> *order = SimpleGridOrderKeys(NO);
    if (total > 0 && (NSInteger)order.count == total &&
        (NSInteger)out.count < total) {
        NSMutableArray<NSDictionary *> *full =
            [NSMutableArray array];
        NSMutableDictionary<NSString *, NSDictionary *> *byKey =
            [NSMutableDictionary dictionary];
        for (NSDictionary *entry in out)
            byKey[entry[@"key"]] = entry;
        for (NSString *key in order) {
            NSString *display = SimpleCapturedDisplayByKey[key];
            id model = SimpleModelByKeyCache[key];
            NSDictionary *existing = byKey[key];
            if (existing) {
                [full addObject:existing];
                continue;
            }
            if (!display.length && model)
                SimpleModelKey(model, &display);
            NSString *custom = SimpleCustomLoad()[key][@"label"];
            NSString *name = ([custom isKindOfClass:NSString.class]
                && custom.length) ? custom
                : (display.length ? display
                   : [key componentsSeparatedByString:@"|"]
                         .firstObject);
            [full addObject:[@{
                @"key": key, @"name": name ?: key,
                @"display": display ?: @""} mutableCopy]];
        }
        if (full.count) return full;
    }
    return out;
}
static BOOL SimpleCategoryRefreshScheduled = NO;
static void SimpleRefreshCategoryUI(void) {
    UIWindow *window = SimpleHostWindow();
    if (window && SimpleFixedHeaderView)
        [(SimpleAppHeaderView *)SimpleFixedHeaderView simpleRefresh];
    if (SimpleCategoryRefreshScheduled) return;
    SimpleCategoryRefreshScheduled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        SimpleCategoryRefreshScheduled = NO;
        UIWindow *w = SimpleHostWindow();
        if (!w) return;
        UICollectionView *grid = SimpleFindAppCollection(w);
        if (!grid) return;
        if (SimpleFixedHeaderView)
            [(SimpleAppHeaderView *)SimpleFixedHeaderView simpleRefresh];
        [grid.collectionViewLayout invalidateLayout];
        [grid reloadData];
        // Batch426: category/privacy/edit changes relayout the
        // grid; force the mask + fixed header to recompute in
        // the same pass instead of keeping the previous
        // scroll state's gradient band over the first row.
        [grid layoutIfNeeded];
        // Batch479: reloadData above dropped the edit jiggle
        // while editing stayed on; re-apply to visible cells.
        if (SimpleEditingNow())
            for (UICollectionViewCell *cell in grid.visibleCells)
                if (SimpleIsIconCell(cell))
                    SimpleEnsureCellJiggle(cell);
        // Batch428: same resident clamp (was a duplicated
        // one-shot reset here); the fade channel keeps
        // enforcing it if the offset moves again later.
        SimpleClampShortGridOffset(grid);
        SimpleFadeHasLastOffset = NO;
        SimpleFadeLink.paused = YES;
        SimpleRefreshTopFade();
    });
}
static NSCache<NSString *, UIImage *> *SimpleCategoryIconCache = nil;
static void SimpleLoadCategoryIcon(NSString *key, UIWindow *window,
                                   void (^done)(UIImage *)) {
    if (!key.length) { if (done) done(nil); return; }
    if (!SimpleCategoryIconCache) {
        SimpleCategoryIconCache = [NSCache new];
        SimpleCategoryIconCache.countLimit = 128;
        SimpleCategoryIconCache.totalCostLimit = 8 * 1024 * 1024;
    }
    UIImage *cached = [SimpleCategoryIconCache objectForKey:key];
    if (cached) { if (done) done(cached); return; }
    // Perf/correctness: icon resolution touches UIKit
    // (host icon, renderer, window traits) and shared
    // dictionaries, so it runs on the main thread -- but
    // serially, one icon per runloop turn, so a category
    // list never blocks a frame on a batch of decodes.
    // Duplicate requests coalesce and all callbacks fire.
    static NSMutableDictionary<NSString *,
        NSMutableArray<void (^)(UIImage *)> *> *pending;
    static NSMutableArray<NSString *> *queue;
    static BOOL draining = NO;
    if (!pending) {
        pending = [NSMutableDictionary dictionary];
        queue = [NSMutableArray array];
    }
    if (pending[key]) {
        if (done) [pending[key] addObject:[done copy]];
        return;
    }
    pending[key] = done
        ? [NSMutableArray arrayWithObject:[done copy]]
        : [NSMutableArray array];
    [queue addObject:key];
    if (draining) return;
    draining = YES;
    __weak UIWindow *weakWindow = window;
    __block void (^drain)(void);
    drain = ^{
        if (!queue.count) {
            draining = NO;
            drain = nil;
            return;
        }
        NSString *nextKey = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSArray<void (^)(UIImage *)> *callbacks =
            [pending[nextKey] copy];
        [pending removeObjectForKey:nextKey];
        UIImage *icon = [SimpleCategoryIconCache
            objectForKey:nextKey];
        if (!icon) {
            SimpleRefreshModelCache(NO);
            id model = SimpleModelByKeyCache[nextKey];
            icon = SimpleCategoryAppIcon(model, nextKey,
                                         weakWindow);
            if (icon)
                [SimpleCategoryIconCache setObject:icon
                    forKey:nextKey
                    cost:(NSUInteger)(icon.size.width *
                        icon.scale * icon.size.height *
                        icon.scale * 4)];
        }
        for (void (^callback)(UIImage *) in callbacks)
            callback(icon);
        dispatch_async(dispatch_get_main_queue(), drain);
    };
    dispatch_async(dispatch_get_main_queue(), drain);
}
@interface SimpleCategoryAppsVC : UITableViewController
@property (nonatomic, copy) NSString *categoryID;
@property (nonatomic, strong) NSArray<NSDictionary *> *apps;
@property (nonatomic, copy) void (^onChange)(void);
@end
@implementation SimpleCategoryAppsVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = SimpleCategoryByID(self.categoryID)[@"name"]
        ?: @"分类";
    self.tableView.rowHeight = 44;
}
- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    return self.apps.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
    cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"app"];
    if (!cell)
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleValue1
            reuseIdentifier:@"app"];
    if (indexPath.row < 0 ||
        indexPath.row >= (NSInteger)self.apps.count) return cell;
    NSDictionary *app = self.apps[indexPath.row];
    cell.textLabel.text = app[@"name"];
    UIImage *icon = [SimpleCategoryIconCache objectForKey:app[@"key"]];
    if ([icon isKindOfClass:UIImage.class]) {
        cell.imageView.image = icon;
        cell.imageView.tintColor = nil;
    } else {
        cell.imageView.image =
            [UIImage systemImageNamed:@"app.fill"];
        cell.imageView.tintColor = UIColor.systemBlueColor;
        NSString *key = app[@"key"];
        NSIndexPath *ip = indexPath;
        __weak typeof(self) weakSelf = self;
        SimpleLoadCategoryIcon(key, SimpleHostWindow(),
            ^(UIImage *loaded) {
                if (!loaded || !weakSelf) return;
                if (ip.row < (NSInteger)weakSelf.apps.count &&
                    [weakSelf.apps[ip.row][@"key"] isEqualToString:key])
                    [weakSelf.tableView reloadRowsAtIndexPaths:@[ip]
                        withRowAnimation:UITableViewRowAnimationNone];
            });
    }
    cell.imageView.contentMode = UIViewContentModeScaleAspectFill;
    cell.imageView.clipsToBounds = YES;
    cell.imageView.layer.cornerRadius = 32 * 16.0 / 60.0;
    cell.imageView.layer.cornerCurve = kCACornerCurveContinuous;
    NSMutableDictionary *cat = SimpleCategoryByID(self.categoryID);
    BOOL in = cat && SimpleKeyInCategory(cat, app[@"key"],
                                         app[@"display"]);
    cell.accessoryType = in
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    // Batch483: apps already in another category say so on
    // the row (已在「常用」) instead of looking uncategorized
    // in every next category.
    NSArray<NSString *> *others =
        SimpleOtherCategoryNames(self.categoryID, app[@"key"]);
    cell.detailTextLabel.text = others.count
        ? [NSString stringWithFormat:@"已在「%@」",
              [others componentsJoinedByString:@"、"]]
        : nil;
    cell.detailTextLabel.font =
        [UIFont systemFontOfSize:13];
    cell.detailTextLabel.textColor =
        UIColor.secondaryLabelColor;
    return cell;
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSMutableDictionary *cat = SimpleCategoryByID(self.categoryID);
    if (!cat || indexPath.row < 0 ||
        indexPath.row >= (NSInteger)self.apps.count) return;
    NSDictionary *app = self.apps[indexPath.row];
    NSMutableArray *keys = cat[@"apps"];
    if (SimpleKeyInCategory(cat, app[@"key"], app[@"display"])) {
        [keys removeObject:app[@"key"]];
    } else if ([app[@"key"] length]) {
        // Batch483: picking an app labelled 已在「other」
        // moves it into this category; it is removed from
        // the other categories instead of duplicated.
        SimpleRemoveKeyFromOtherCategories(self.categoryID,
                                           app[@"key"]);
        [keys addObject:app[@"key"]];
    }
    SimpleGridOrderGeneration++;
    SimpleGridOrderCacheInvalidate();
    SimpleCategorySave();
    [tableView reloadRowsAtIndexPaths:@[indexPath]
                     withRowAnimation:UITableViewRowAnimationNone];
    if (self.onChange) self.onChange();
}
@end
@interface SimpleCategoryManageVC : UITableViewController
    <UITextFieldDelegate>
@property (nonatomic, copy) void (^onChange)(void);
@end
@implementation SimpleCategoryManageVC {
    UITextField *_nameField;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"分类管理";
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"编辑"
            style:UIBarButtonItemStylePlain target:self
            action:@selector(toggleEditing)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"完成"
            style:UIBarButtonItemStyleDone target:self
            action:@selector(doneTapped)];
    self.tableView.rowHeight = 48;
}
- (void)toggleEditing {
    BOOL editing = !self.tableView.editing;
    [self.tableView setEditing:editing animated:YES];
    self.navigationItem.leftBarButtonItem.title =
        editing ? @"完成编辑" : @"编辑";
}
- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)changed {
    SimpleCategorySave();
    [self.tableView reloadData];
    if (self.onChange) self.onChange();
}
- (void)addCategory {
    NSString *name = [_nameField.text
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) return;
    for (NSDictionary *cat in SimpleCategoryLoad())
        if ([cat[@"name"] caseInsensitiveCompare:name] ==
                NSOrderedSame) {
            _nameField.text = @"";
            return;
        }
    [SimpleCategoryLoad() addObject:[@{
        @"id": NSUUID.UUID.UUIDString, @"name": name,
        @"apps": [NSMutableArray array]} mutableCopy]];
    _nameField.text = @"";
    [_nameField resignFirstResponder];
    [self changed];
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self addCategory];
    return YES;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"新增自定义分类";
    return [NSString stringWithFormat:@"已创建分类 (%lu)",
            (unsigned long)SimpleCategoryLoad().count];
}
- (NSString *)tableView:(UITableView *)tableView
    titleForFooterInSection:(NSInteger)section {
    return section == 1 ? @"左滑可改名、删除；点分类选择应用" : nil;
}
- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : SimpleCategoryLoad().count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
    cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"add"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:@"add"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.imageView.image =
                [UIImage systemImageNamed:@"tag.fill"];
            cell.imageView.tintColor = UIColor.systemBlueColor;
            _nameField = [UITextField new];
            _nameField.placeholder =
                @"输入新分类名称（如：影音、办公）";
            _nameField.returnKeyType = UIReturnKeyDone;
            _nameField.delegate = self;
            _nameField.clearButtonMode =
                UITextFieldViewModeWhileEditing;
            _nameField.autoresizingMask =
                UIViewAutoresizingFlexibleWidth;
            [cell.contentView addSubview:_nameField];
            UIButton *add = [UIButton
                buttonWithType:UIButtonTypeSystem];
            [add setTitle:@"添加" forState:UIControlStateNormal];
            add.titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
                scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
            add.titleLabel.adjustsFontForContentSizeCategory = YES;
            [add addTarget:self action:@selector(addCategory)
                forControlEvents:UIControlEventTouchUpInside];
            add.tag = 77;
            add.autoresizingMask =
                UIViewAutoresizingFlexibleLeftMargin;
            [cell.contentView addSubview:add];
        }
        CGFloat w = cell.contentView.bounds.size.width;
        CGFloat h = cell.contentView.bounds.size.height;
        _nameField.frame = CGRectMake(52, 0, MAX(0, w - 52 - 64), h);
        [cell.contentView viewWithTag:77].frame =
            CGRectMake(MAX(0, w - 60), 0, 56, h);
        return cell;
    }
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"cat"];
    if (!cell)
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleValue1
            reuseIdentifier:@"cat"];
    if (indexPath.row < 0 ||
        indexPath.row >= (NSInteger)SimpleCategoryLoad().count)
        return cell;
    NSDictionary *cat = SimpleCategoryLoad()[indexPath.row];
    cell.textLabel.text = cat[@"name"];
    cell.detailTextLabel.text = [NSString stringWithFormat:
        @"%lu 个应用", (unsigned long)[cat[@"apps"] count]];
    cell.imageView.image =
        [UIImage systemImageNamed:@"folder.fill"];
    cell.imageView.tintColor = UIColor.systemBlueColor;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || tableView.editing ||
        indexPath.row < 0 ||
        indexPath.row >= (NSInteger)SimpleCategoryLoad().count) return;
    NSDictionary *cat = SimpleCategoryLoad()[indexPath.row];
    SimpleCategoryAppsVC *vc = [SimpleCategoryAppsVC new];
    vc.categoryID = cat[@"id"];
    vc.apps = SimpleAllNormalApps(SimpleHostWindow());
    __weak typeof(self) weakSelf = self;
    vc.onChange = ^{
        [weakSelf.tableView reloadData];
        if (weakSelf.onChange) weakSelf.onChange();
    };
    [self.navigationController pushViewController:vc animated:YES];
}
- (BOOL)tableView:(UITableView *)tableView
    canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1;
}
- (BOOL)tableView:(UITableView *)tableView
    canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1;
}
- (void)tableView:(UITableView *)tableView
    moveRowAtIndexPath:(NSIndexPath *)from
    toIndexPath:(NSIndexPath *)to {
    if (from.section != 1 || to.section != 1 ||
        from.row < 0 || to.row < 0 ||
        from.row >= (NSInteger)SimpleCategoryLoad().count ||
        to.row >= (NSInteger)SimpleCategoryLoad().count) return;
    NSMutableDictionary *cat = SimpleCategoryLoad()[from.row];
    [SimpleCategoryLoad() removeObjectAtIndex:from.row];
    [SimpleCategoryLoad() insertObject:cat atIndex:to.row];
    SimpleCategorySave();
    if (self.onChange) self.onChange();
}
- (void)deleteCategoryAtRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)SimpleCategoryLoad().count)
        return;
    NSString *cid = SimpleCategoryLoad()[row][@"id"];
    [SimpleCategoryLoad() removeObjectAtIndex:row];
    if ([SimpleSelectedCategoryID isEqualToString:cid])
        SimpleSelectedCategoryID = @"";
    [self changed];
}
- (void)renameCategoryAtRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)SimpleCategoryLoad().count)
        return;
    NSMutableDictionary *cat = SimpleCategoryLoad()[row];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"改名" message:nil
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:
        ^(UITextField *field) { field.text = cat[@"name"]; }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) {
            NSString *name = [weakAlert.textFields.firstObject.text
                stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!name.length) return;
            cat[@"name"] = name;
            [weakSelf changed];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:
        (NSIndexPath *)indexPath {
    if (indexPath.section != 1) return nil;
    NSInteger row = indexPath.row;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *rename = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
        title:@"改名"
        handler:^(UIContextualAction *action, UIView *view,
                  void (^done)(BOOL)) {
            [weakSelf renameCategoryAtRow:row];
            done(YES);
        }];
    rename.backgroundColor = UIColor.systemBlueColor;
    UIContextualAction *del = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"删除"
        handler:^(UIContextualAction *action, UIView *view,
                  void (^done)(BOOL)) {
            [weakSelf deleteCategoryAtRow:row];
            done(YES);
        }];
    return [UISwipeActionsConfiguration
        configurationWithActions:@[del, rename]];
}
- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)style
    forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style == UITableViewCellEditingStyleDelete &&
        indexPath.section == 1)
        [self deleteCategoryAtRow:indexPath.row];
}
@end
static void SimpleOpenCategoryManage(void) {
    if (SimpleIsGuestNow()) return;
    UIWindow *host = SimpleHostWindow();
    UIViewController *appList =
        SimpleFindAppListVC(host.rootViewController);
    if (!appList || appList.presentedViewController) return;
    SimpleCategoryManageVC *vc =
        [[SimpleCategoryManageVC alloc]
            initWithStyle:UITableViewStyleInsetGrouped];
    vc.onChange = ^{ SimpleRefreshCategoryUI(); };
    UINavigationController *nav =
        [[UINavigationController alloc]
            initWithRootViewController:vc];
    // Batch506 (user: 分类编辑抽屉顶最高固定在上半屏
    // 居中): the sheet was near-full-height with the
    // content in the top half and empty space below.
    // One fixed detent at 75% of the maximum puts the
    // drawer's top at the centre of the upper half
    // (25% down the screen) and it cannot be dragged
    // higher; scrolling inside never expands it.
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet =
        nav.sheetPresentationController;
    if (sheet) {
        if ([UISheetPresentationControllerDetent
                respondsToSelector:
                    @selector(customDetentWithIdentifier:
                              resolver:)]) {
            sheet.detents = @[
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"simpleCategory"
                    resolver:^CGFloat(
                        id<UISheetPresentationControllerDetentResolutionContext> context) {
                        return context.maximumDetentValue * 0.75;
                    }]];
        } else {
            sheet.detents = @[
                UISheetPresentationControllerDetent
                    .mediumDetent];
        }
        sheet.prefersGrabberVisible = YES;
        sheet.prefersScrollingExpandsWhenScrolledToEdge = NO;
    }
    [appList presentViewController:nav animated:YES completion:nil];
}

// Batch482: module/settings page shifted down on every
// switch-back, recovering only on scroll. Cause: the
// alignment correction was revoked on leaving the page and
// re-applied by the 0.5s tick after the list had already
// laid out at the uncorrected inset; changing
// additionalSafeAreaInsets afterwards does not move the
// list's contentOffset, so it sat ~one nav row too low
// until a scroll clamped it back to the resting offset.
// Fix: the correction now stays resident on that page's
// own host controller (never revoked), alignment also runs
// synchronously on tab change, and whenever the inset does
// change, a main scroll view resting at the top is shifted
// by the same delta so it stays at its resting offset.
static NSArray<UIScrollView *> *SimpleMainScrollViews(
        UIView *root, UIWindow *window) {
    if (!root || !window) return @[];
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    SimpleCollectViews(root, all);
    NSMutableArray<UIScrollView *> *out = [NSMutableArray array];
    for (UIView *view in all) {
        if (![view isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *scroll = (UIScrollView *)view;
        if (scroll.window != window || scroll.hidden ||
            scroll.alpha < 0.05)
            continue;
        CGRect frame = [scroll convertRect:scroll.bounds
                                    toView:window];
        if (frame.size.width < window.bounds.size.width * 0.75 ||
            frame.size.height < window.bounds.size.height * 0.5)
            continue;
        [out addObject:scroll];
    }
    return out;
}
static void SimpleAlignOtherTabNav(UIWindow *window, CGRect navRect,
                                   NSArray<UIView *> *allViews,
                                   NSString *selectedOverride) {
    NSString *selected = selectedOverride.length
        ? selectedOverride : SimpleSelectedTab();
    if (![selected isEqualToString:@"tweaks"] &&
        ![selected isEqualToString:@"settings"])
        return; // correction stays resident, never revoked
    if (!window || CGRectIsEmpty(navRect)) return;
    UIViewController *appList =
        SimpleFindAppListVC(window.rootViewController);
    UINavigationBar *appBar =
        appList.navigationController.navigationBar;
    CGFloat pillCentreY = CGRectGetMidY(navRect);
    for (UIView *view in allViews) {
        if (![view isKindOfClass:UINavigationBar.class]) continue;
        UINavigationBar *bar = (UINavigationBar *)view;
        if (bar == appBar || bar.hidden || bar.alpha < 0.1 ||
            !bar.window || bar.window != window)
            continue;
        BOOL visible = YES;
        for (UIView *v = bar; v && v != window; v = v.superview) {
            if (v.hidden || v.alpha < 0.05) { visible = NO; break; }
        }
        if (!visible) continue;
        CGRect frame = [bar convertRect:bar.bounds toView:window];
        if (frame.size.width < window.bounds.size.width * 0.75 ||
            frame.size.height < 40)
            continue;
        if (!CGRectIntersectsRect(frame, window.bounds)) continue;
        CGFloat rowCentreY = CGRectGetMinY(frame) + 25;
        CGFloat delta = rowCentreY - pillCentreY;
        if (delta < -40 || delta > 120) continue; // transient
        id delegate = bar.delegate;
        if (![delegate isKindOfClass:UINavigationController.class])
            continue;
        UINavigationController *nav =
            (UINavigationController *)delegate;
        if (nav == appList.navigationController) continue;
        if (nav.presentingViewController) continue;
        UIViewController *target = nav.parentViewController;
        if (!target || target == window.rootViewController ||
            [target isKindOfClass:UITabBarController.class] ||
            [target isKindOfClass:UINavigationController.class])
            target = nav;
        NSDictionary *stored = objc_getAssociatedObject(
            target, @selector(simpleOtherTabTopCorrection));
        if (fabs(delta) <= 2) {
            // Already one row. If our resident correction is
            // in place but the list still sits below its
            // resting offset (laid out before the correction
            // landed), snap it up instead of waiting for a
            // scroll to clamp it.
            if (stored && target.isViewLoaded) {
                for (UIScrollView *scroll in
                     SimpleMainScrollViews(target.view, window)) {
                    CGFloat rest = -scroll.adjustedContentInset.top;
                    if (!scroll.isDragging &&
                        !scroll.isDecelerating &&
                        scroll.contentOffset.y < rest - 2)
                        scroll.contentOffset = CGPointMake(
                            scroll.contentOffset.x, rest);
                }
            }
            return;
        }
        CGFloat correction = stored ? [stored[@"want"] doubleValue] : 0;
        CGFloat original = stored ? [stored[@"original"] doubleValue]
            : target.additionalSafeAreaInsets.top;
        CGFloat want = MIN(original, MAX(original - 90, correction - delta));
        if (stored && fabs(want - correction) < 0.5) return;
        // Capture main lists resting at the top before the
        // inset changes; shift them by the same delta after,
        // or they stay one nav row too low (the down-shift).
        NSMutableArray<UIScrollView *> *resting =
            [NSMutableArray array];
        if (target.isViewLoaded) {
            for (UIScrollView *scroll in
                 SimpleMainScrollViews(target.view, window)) {
                CGFloat rest = -scroll.adjustedContentInset.top;
                if (!scroll.isDragging && !scroll.isDecelerating &&
                    fabs(scroll.contentOffset.y - rest) <= 1.5)
                    [resting addObject:scroll];
            }
        }
        UIEdgeInsets insets = target.additionalSafeAreaInsets;
        CGFloat previousTop = insets.top;
        insets.top = want;
        target.additionalSafeAreaInsets = insets;
        for (UIScrollView *scroll in resting) {
            CGPoint offset = scroll.contentOffset;
            offset.y += previousTop - want;
            scroll.contentOffset = offset;
        }
        objc_setAssociatedObject(
            target, @selector(simpleOtherTabTopCorrection),
            @{@"want": @(want), @"original": @(original)},
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return; // one visible stack per pass
    }
}

#import "Browser.h"
#import "AppUpdater.h"

static UINavigationController *SimpleOldSourceNav = nil;
static UIView *SimpleSourceGlassCover = nil;
static NSMutableArray<UINavigationBar *> *SimpleSourceGlassBars = nil;

static NSTimeInterval SimpleSourceGlassAppliedAt = 0;
static __weak UIWindow *SimpleSourceGlassWindow = nil;
static CGFloat SimpleSourceGlassTop = -1;
static void SimpleSourceGlassRestore(void) {
    SimpleSourceGlassAppliedAt = 0;
    SimpleSourceGlassWindow = nil;
    SimpleSourceGlassTop = -1;
    if (!SimpleSourceGlassBars.count &&
        (!SimpleSourceGlassCover || SimpleSourceGlassCover.hidden))
        return;
    for (UINavigationBar *bar in SimpleSourceGlassBars ?: @[]) {
        NSDictionary *saved = objc_getAssociatedObject(bar, @selector(simpleSourceGlassSaved));
        if (!saved) continue;
        bar.standardAppearance = saved[@"standard"] == NSNull.null ? nil : saved[@"standard"];
        bar.scrollEdgeAppearance = saved[@"scroll"] == NSNull.null ? nil : saved[@"scroll"];
        bar.compactAppearance = saved[@"compact"] == NSNull.null ? nil : saved[@"compact"];
        objc_setAssociatedObject(bar, @selector(simpleSourceGlassSaved), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [SimpleSourceGlassBars removeAllObjects];
    if (!SimpleSourceGlassCover.hidden)
        SimpleSourceGlassCover.hidden = YES;
}
static void SimpleSourceGlassApply(UIWindow *window, CGFloat top, BOOL presented) {
    if (presented) { SimpleSourceGlassRestore(); return; }
    static UINavigationBarAppearance *transparent;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        transparent = [UINavigationBarAppearance new];
        [transparent configureWithTransparentBackground];
        transparent.shadowColor = UIColor.clearColor;
        transparent.backgroundEffect = nil;
    });
    if (!SimpleSourceGlassBars) SimpleSourceGlassBars = [NSMutableArray new];
    // Perf: the whole-window bar scan runs at most 1x/s
    // for the same window/top; tab/presented changes go
    // through Restore, which resets this throttle.
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (SimpleSourceGlassWindow == window &&
        fabs(SimpleSourceGlassTop - top) < 0.5 &&
        now - SimpleSourceGlassAppliedAt < 1.0 &&
        SimpleSourceGlassBars.count &&
        SimpleSourceGlassCover.superview == window &&
        !SimpleSourceGlassCover.hidden)
        return;
    SimpleSourceGlassWindow = window;
    SimpleSourceGlassTop = top;
    SimpleSourceGlassAppliedAt = now;
    NSMutableArray *all = [NSMutableArray new];
    SimpleCollectViews(window, all);
    for (UIView *view in all) {
        if (![view isKindOfClass:UINavigationBar.class]) continue;
        UINavigationBar *bar = (UINavigationBar *)view;
        if (bar == SimpleOldSourceNav.navigationBar) continue;
        if (SimpleIsAppListNavBar(bar)) continue;
        if (bar.hidden || bar.alpha < 0.05 || bar.window != window) continue;
        BOOL chainVisible = YES;
        for (UIView *v = bar; v && v != window; v = v.superview)
            if (v.hidden || v.alpha < 0.05) { chainVisible = NO; break; }
        if (!chainVisible) continue;
        id barDelegate = bar.delegate;
        if ([barDelegate isKindOfClass:UINavigationController.class] &&
            ((UINavigationController *)barDelegate).presentingViewController)
            continue;
        CGRect barFrame = [bar convertRect:bar.bounds toView:window];
        if (barFrame.size.width < window.bounds.size.width * 0.75 ||
            CGRectGetMinY(barFrame) > top + 80) continue;
        if (!objc_getAssociatedObject(bar, @selector(simpleSourceGlassSaved))) {
            objc_setAssociatedObject(bar, @selector(simpleSourceGlassSaved), @{
                @"standard": bar.standardAppearance ?: NSNull.null,
                @"scroll": bar.scrollEdgeAppearance ?: NSNull.null,
                @"compact": bar.compactAppearance ?: NSNull.null,
            }, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [SimpleSourceGlassBars addObject:bar];
        }
        if (bar.standardAppearance != transparent) bar.standardAppearance = transparent;
        if (bar.scrollEdgeAppearance != transparent) bar.scrollEdgeAppearance = transparent;
        if (bar.compactAppearance != transparent) bar.compactAppearance = transparent;
    }
    if (!SimpleSourceGlassCover) {
        SimpleSourceGlassCover = [UIView new];
        SimpleSourceGlassCover.userInteractionEnabled = NO;
    }
    if (SimpleSourceGlassCover.backgroundColor !=
            UIColor.systemBackgroundColor)
        SimpleSourceGlassCover.backgroundColor =
            UIColor.systemBackgroundColor;
    if (SimpleSourceGlassCover.superview != window)
        [window addSubview:SimpleSourceGlassCover];
    CGRect coverFrame = CGRectMake(0, top - 4, window.bounds.size.width, 7);
    if (!CGRectEqualToRect(SimpleSourceGlassCover.frame, coverFrame))
        SimpleSourceGlassCover.frame = coverFrame;
    if (SimpleSourceGlassCover.hidden)
        SimpleSourceGlassCover.hidden = NO;
    if (window.subviews.lastObject != SimpleSourceGlassCover)
        [window bringSubviewToFront:SimpleSourceGlassCover];
}
static BOOL SimpleOldSourceShown = NO;

static void SimpleApplySourcePage(UIWindow *window,
                                  CGRect navRect, BOOL active) {
    if (!active || !window) {
        if (SimpleOldSourceShown && SimpleOldSourceNav) {
            [SimpleOldSourceNav beginAppearanceTransition:NO animated:NO];
            SimpleOldSourceNav.view.hidden = YES;
            [SimpleOldSourceNav endAppearanceTransition];
            SimpleOldSourceShown = NO;
        }
        SimpleSourceGlassRestore();
        return;
    }
    if (!SimpleOldSourceNav) {
        LCSVBrowser *root = [[LCSVBrowser alloc] initWithAddress:nil];
        SimpleOldSourceNav = [[UINavigationController alloc]
            initWithRootViewController:root];
    }
    UIViewController *host = window.rootViewController;
    if (SimpleOldSourceNav.parentViewController != host) {
        if (SimpleOldSourceNav.parentViewController) {
            [SimpleOldSourceNav willMoveToParentViewController:nil];
            [SimpleOldSourceNav.view removeFromSuperview];
            [SimpleOldSourceNav removeFromParentViewController];
        }
        SimpleOldSourceNav.view.hidden = YES;
        [host addChildViewController:SimpleOldSourceNav];
        [host.view addSubview:SimpleOldSourceNav.view];
        [SimpleOldSourceNav didMoveToParentViewController:host];
        SimpleOldSourceShown = NO;
    } else if (SimpleOldSourceNav.view.superview != host.view) {
        [SimpleOldSourceNav.view removeFromSuperview];
        [host.view addSubview:SimpleOldSourceNav.view];
    }
    CGRect hostRect = [window convertRect:navRect toView:host.view];
    CGFloat top = CGRectIsEmpty(navRect)
        ? host.view.safeAreaInsets.top + 56
        : CGRectGetMaxY(hostRect) + 4;
    CGRect sourceFrame = CGRectMake(
        0, top, host.view.bounds.size.width,
        MAX(host.view.bounds.size.height - top, 0));
    if (!CGRectEqualToRect(SimpleOldSourceNav.view.frame,
            sourceFrame))
        SimpleOldSourceNav.view.frame = sourceFrame;
    // Batch495: never front the source overlay over a
    // covering guest; a tab switch under the guest used to
    // leave it on top of the other pages afterwards,
    // eating every tap (其他页面进不去应用).
    if (!host.presentedViewController &&
        !SimpleOldSourceNav.presentedViewController &&
        host.view.subviews.lastObject != SimpleOldSourceNav.view &&
        !SimpleGuestSceneVisible(window))
        [host.view bringSubviewToFront:SimpleOldSourceNav.view];
    if (!SimpleOldSourceShown) {
        [SimpleOldSourceNav beginAppearanceTransition:YES animated:NO];
        SimpleOldSourceNav.view.hidden = NO;
        [SimpleOldSourceNav endAppearanceTransition];
        SimpleOldSourceShown = YES;
    }
    SimpleSourceGlassApply(window, top,
        host.presentedViewController != nil ||
        SimpleOldSourceNav.presentedViewController != nil);
}


@implementation SimplePrivacyTarget
+ (instancetype)shared {
    static SimplePrivacyTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [SimplePrivacyTarget new]; });
    return target;
}
- (void)applyPrivacyState {
    if (!SimplePrivacyItem) return;
    // Batch486: re-assert the tap wiring every apply; a
    // toolbar rebuild that mutated the item left it visible
    // but dead, and its place in the leading group is what
    // kept shifting back and forth.
    if (!SimplePrivacyItem.enabled) SimplePrivacyItem.enabled = YES;
    if (SimplePrivacyItem.target != self)
        SimplePrivacyItem.target = self;
    if (SimplePrivacyItem.action != @selector(shieldTapped))
        SimplePrivacyItem.action = @selector(shieldTapped);
    UIColor *want = (SimplePrivacyOpened ||
                     SimplePrivacyPendingOpen)
        ? UIColor.systemBlueColor
        : SimpleTopNavPrimary(SimpleWallpaperStyle());
    if (![SimplePrivacyItem.tintColor isEqual:want])
        SimplePrivacyItem.tintColor = want;
    if (SimplePrivacyItem.selected != SimplePrivacyOpened)
        SimplePrivacyItem.selected = SimplePrivacyOpened;
}
- (void)openPrivacyNow:(UIWindow *)host {
    SimplePrivacyOpened = YES;
    SimplePrivacyPendingOpen = NO;
    SimpleScrolledToHidden = YES;
    [self applyPrivacyState];
    UICollectionView *grid = SimpleFindAppCollection(host);
    // Batch505: probe cells were kept out of the
    // accessibility tree while authentication was
    // pending; the section is verified and open now.
    for (UICollectionViewCell *cell in grid.visibleCells)
        if ([grid indexPathForCell:cell].section == 1)
            cell.accessibilityElementsHidden = NO;
    [grid.collectionViewLayout invalidateLayout];
    [grid layoutIfNeeded]; // Batch481: same frame, no hidden flash
    if (grid)
        [grid setContentOffset:CGPointMake(grid.contentOffset.x,
            -grid.adjustedContentInset.top) animated:YES];
}
- (void)shieldTapped {
    if (SimpleIsGuestNow()) return;
    UIWindow *host = SimpleHostWindow() ?: SimpleKeyWindow();
    if (!host) return;
    // Batch486: no guest-cover / root-page early return.
    // The tap was delivered, so the button is on screen;
    // those detectors false-positive on dead/minimized
    // guest views and presented-controller residue and
    // silently ate the tap (点隐私失效).
    static NSTimeInterval lastTap = 0;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (now - lastTap < 0.35) return;
    lastTap = now;
    if (SimplePrivacyOpened && !SimplePrivacyPendingOpen) {
        SimplePrivacyOpened = NO;
        SimpleScrolledToHidden = NO;
        [self applyPrivacyState];
        UICollectionView *grid = SimpleFindAppCollection(host);
        [grid.collectionViewLayout invalidateLayout];
        [grid layoutIfNeeded]; // Batch481: same frame, no hidden flash
        return;
    }
    // Batch486: host unlock refuses while editing
    // (unlockHiddenApps guards !isEditing), and editing
    // could stay on with the jiggle gone -- tap looked
    // dead. Leave editing first, then re-tap.
    UIViewController *appList =
        SimpleFindAppListVC(host.rootViewController);
    if (appList.isEditing) {
        [appList setEditing:NO animated:YES];
        SimpleAppListEditing = NO;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.4 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
            [self shieldTapped];
        });
        return;
    }
    // Batch505 (user: 为什么不是先验证后再出已隐藏,
    // 而是先出已隐藏再解锁): verify first, show after.
    // The section stays closed while authentication runs
    // -- no skeleton cards, no divider, no scroll jump.
    // Pending alone materializes the alpha-0 probe strip
    // (see simpleShifted) so the locked state is readable
    // this frame: already unlocked (or nothing hidden)
    // opens at once with no authentication; locked fires
    // the host unlock and checkPendingPrivacyOpen opens
    // the section only when real cells appear, i.e. after
    // Face ID succeeds. A tap while pending re-fires
    // instead of cancelling into a state that looks dead.
    SimplePrivacyPendingOpen = YES;
    SimplePrivacyPendingSince = now;
    [self applyPrivacyState];
    UICollectionView *grid = SimpleFindAppCollection(host);
    [grid.collectionViewLayout invalidateLayout];
    [grid layoutIfNeeded];
    BOOL nothingHidden = !grid || grid.numberOfSections < 2 ||
        [grid numberOfItemsInSection:1] <= 0;
    if (nothingHidden ||
        SimpleHiddenSectionState(host) == 2) {
        [self openPrivacyNow:host];
        return;
    }
    SimpleUnlockFired = NO;
    SimpleTriggerHostUnlock();
}
- (void)checkPendingPrivacyOpen {
    if (!SimplePrivacyPendingOpen) return;
    UIWindow *host = SimpleHostWindow() ?: SimpleKeyWindow();
    if (!host) return;
    if (SimpleHiddenSectionState(host) == 2) {
        [self openPrivacyNow:host];
        return;
    }
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    NSTimeInterval elapsed = now - SimplePrivacyPendingSince;
    UIViewController *appList =
        SimpleFindAppListVC(host.rootViewController);
    // Re-fire only when the first attempt never reached
    // the host (footer not yet materialized) or long after
    // it (auth dismissed without a section). Never while a
    // sheet/alert or the auth prompt is up, and never a
    // few seconds after a fire that may still be waiting
    // on Face ID -- that stacked a second prompt.
    BOOL refire = !appList.presentedViewController &&
        UIApplication.sharedApplication.applicationState ==
            UIApplicationStateActive &&
        ((!SimpleUnlockFired && elapsed > 1.0) ||
         (elapsed > 10.0 &&
          now - SimpleUnlockLastFiredAt > 10.0));
    if (refire) {
        SimpleUnlockFired = NO;
        SimpleTriggerHostUnlock();
    }
    // Hard timeout even with a presented controller: the
    // old !presented condition could pin pending forever.
    // Batch505: the section never showed, so timing out
    // (authentication cancelled/failed) just parks the
    // probe strip again; the next shield tap retries.
    if (elapsed > 20.0) {
        SimplePrivacyPendingOpen = NO;
        SimpleUnlockFired = NO;
        [self applyPrivacyState];
        UICollectionView *grid = SimpleFindAppCollection(host);
        [grid.collectionViewLayout invalidateLayout];
        [grid layoutIfNeeded];
    }
}
- (void)restoreEditingSoon {
    NSUInteger generation = SimpleEditExitGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (SimpleIsGuestNow()) return;
        UIWindow *host = SimpleHostWindow();
        UIViewController *appList =
            SimpleFindAppListVC(host.rootViewController);
        if (appList && !appList.isEditing &&
            !appList.presentedViewController &&
            generation == SimpleEditExitGeneration) {
            SimpleEditEntryAllowed = YES;
            [appList setEditing:YES animated:YES];
            SimpleEditEntryAllowed = NO;
        }
        SimpleRefreshCustomNow();
    });
}
- (void)renameCustomAppForKey:(NSString *)key
                 originalName:(NSString *)originalName {
    if (SimpleIsGuestNow() || !key.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *host = SimpleHostWindow();
        UIViewController *appList =
            SimpleFindAppListVC(host.rootViewController);
        if (!appList || appList.presentedViewController) return;
        NSString *current = SimpleCustomLoad()[key][@"label"];
        if (![current isKindOfClass:NSString.class] ||
            !current.length)
            current = originalName;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"改标签" message:nil
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:
            ^(UITextField *field) {
                field.text = current;
                field.placeholder = originalName;
                field.clearButtonMode =
                    UITextFieldViewModeWhileEditing;
                field.returnKeyType = UIReturnKeyDone;
            }];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel
            handler:^(UIAlertAction *action) {
                [self restoreEditingSoon];
            }]];
        __weak UIAlertController *weakAlert = alert;
        [alert addAction:[UIAlertAction actionWithTitle:@"保存"
            style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *action) {
                NSString *name = [weakAlert.textFields.firstObject.text
                    stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceAndNewlineCharacterSet];
                NSMutableDictionary *entry = SimpleCustomLoad()[key];
                if (!name.length ||
                    [name isEqualToString:originalName]) {
                    [entry removeObjectForKey:@"label"];
                    if (!entry.count)
                        [SimpleCustomLoad() removeObjectForKey:key];
                } else {
                    if (!entry) {
                        entry = [NSMutableDictionary dictionary];
                        SimpleCustomLoad()[key] = entry;
                    }
                    entry[@"label"] = name;
                }
                SimpleCustomSave();
                if (!name.length ||
                    [name isEqualToString:originalName]) {
                    UIWindow *w = SimpleHostWindow();
                    if (w) [SimpleFindAppCollection(w) reloadData];
                }
                SimpleRefreshCustomNow();
                [self restoreEditingSoon];
            }]];
        [appList presentViewController:alert animated:YES
                            completion:nil];
    });
}
- (void)changeCustomIconForKey:(NSString *)key {
    if (SimpleIsGuestNow() || !key.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *host = SimpleHostWindow();
        UIViewController *appList =
            SimpleFindAppListVC(host.rootViewController);
        if (!appList || appList.presentedViewController) return;
        SimplePickerMode = 1;
        SimpleIconEditKey = [key copy];
        PHPickerConfiguration *config = [PHPickerConfiguration new];
        config.selectionLimit = 1;
        config.filter = [PHPickerFilter imagesFilter];
        config.preferredAssetRepresentationMode =
            PHPickerConfigurationAssetRepresentationModeCurrent;
        PHPickerViewController *picker =
            [[PHPickerViewController alloc]
                initWithConfiguration:config];
        picker.delegate = self;
        [appList presentViewController:picker animated:YES
                            completion:nil];
    });
}
- (void)restoreCustomAppForKey:(NSString *)key {
    if (SimpleIsGuestNow() || !key.length) return;
    NSDictionary *entry = SimpleCustomLoad()[key];
    NSString *file = entry[@"icon"];
    NSString *iconPath = [file isKindOfClass:NSString.class]
        ? SimpleCustomIconPath(file) : nil;
    if (iconPath)
        [NSFileManager.defaultManager removeItemAtPath:iconPath error:nil];
    [SimpleCustomLoad() removeObjectForKey:key];
    [SimpleCustomIconCache removeObjectForKey:key];
    SimpleCustomSave();
    UIWindow *host = SimpleHostWindow();
    if (host) [SimpleFindAppCollection(host) reloadData];
    SimpleRefreshCustomNow();
}

- (void)uninstallAppForKey:(NSString *)key
             originalName:(NSString *)originalName {
    if (SimpleIsGuestNow() || !SimpleEditingNow() ||
        !key.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
    NSString *original = originalName;
    NSString *bundlePath = nil;
    id model = nil;
    SimpleRefreshModelCache(YES);
    if (!SimpleUninstallTargetForKey(key, original,
                                     &model, &bundlePath))
        return;
    NSString *name = original;
    id appInfo = nil;
    @try { appInfo = [model valueForKey:@"appInfo"]; }
    @catch (NSException *e) {}
    if (!appInfo && bundlePath.length) {
        Class infoClass = SimpleHostClass(@"LCAppInfo");
        SEL initSel = @selector(initWithBundlePath:);
        if (infoClass &&
            [infoClass instancesRespondToSelector:initSel]) {
            appInfo = ((id (*)(id, SEL, id))objc_msgSend)(
                [infoClass alloc], initSel, bundlePath);
            NSRange bar = [key rangeOfString:@"|"];
            if (bar.location != NSNotFound)
                @try {
                    [appInfo setValue:
                        [key substringFromIndex:bar.location + 1]
                        forKey:@"relativeBundlePath"];
                } @catch (NSException *e) {}
        }
    }
    if (!appInfo && !bundlePath.length) return;
    @try {
        NSString *display = [appInfo valueForKey:@"displayName"];
        if (![display isKindOfClass:NSString.class] &&
            [appInfo respondsToSelector:@selector(displayName)])
            display = ((NSString *(*)(id, SEL))objc_msgSend)(
                appInfo, @selector(displayName));
        if ([display isKindOfClass:NSString.class] &&
            display.length)
            name = display;
    } @catch (NSException *e) {}
    if (!name.length) name = @"应用";
    UIWindow *host = SimpleHostWindow();
    UIViewController *appList =
        SimpleFindAppListVC(host.rootViewController);
    if (!appList || appList.presentedViewController) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"卸载"
        message:[NSString stringWithFormat:
            @"确定要卸载“%@”吗？", name]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *action) {
            [self restoreEditingSoon];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"卸载"
        style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            [self confirmUninstallModel:model appInfo:appInfo
                key:key original:original name:name];
        }]];
    [appList presentViewController:alert animated:YES
                        completion:nil];
    });
}
- (void)confirmUninstallModel:(id)model appInfo:(id)appInfo
    key:(NSString *)key original:(NSString *)original
    name:(NSString *)name {
    NSArray<NSString *> *folderNames =
        [self containerFolderNamesForModel:model appInfo:appInfo];
    if (!folderNames.count) {
        [self performUninstallModel:model appInfo:appInfo key:key
            original:original name:name deleteData:NO
            folderNames:folderNames];
        return;
    }
    UIWindow *host = SimpleHostWindow();
    UIViewController *appList =
        SimpleFindAppListVC(host.rootViewController);
    if (!appList) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"删除数据"
        message:[NSString stringWithFormat:
            @"同时删除“%@”的数据吗？", name]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"否"
        style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *action) {
            [self performUninstallModel:model appInfo:appInfo
                key:key original:original name:name
                deleteData:NO folderNames:folderNames];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除"
        style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            [self performUninstallModel:model appInfo:appInfo
                key:key original:original name:name
                deleteData:YES folderNames:folderNames];
        }]];
    [appList presentViewController:alert animated:YES
                        completion:nil];
}
- (NSArray<NSString *> *)containerFolderNamesForModel:(id)model
    appInfo:(id)appInfo {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    @try {
        id containers = [model valueForKey:@"uiContainers"];
        if ([containers isKindOfClass:NSArray.class])
            for (id container in containers) {
                id folder = [container valueForKey:@"folderName"];
                if (SimpleSafePathComponent(folder) &&
                    ![names containsObject:folder])
                    [names addObject:folder];
            }
    } @catch (NSException *e) {}
    if (!names.count) {
        @try {
            id info = [appInfo valueForKey:@"containerInfo"];
            if ([info isKindOfClass:NSArray.class])
                for (id dict in info)
                    if ([dict isKindOfClass:NSDictionary.class]) {
                        id folder = dict[@"folderName"];
                        if (SimpleSafePathComponent(folder) &&
                            ![names containsObject:folder])
                            [names addObject:folder];
                    }
            id uuid = [appInfo valueForKey:@"dataUUID"];
            if (SimpleSafePathComponent(uuid) &&
                ![names containsObject:uuid])
                [names addObject:uuid];
        } @catch (NSException *e) {}
    }
    return names;
}
- (void)performUninstallModel:(id)model appInfo:(id)appInfo
    key:(NSString *)key original:(NSString *)original
    name:(NSString *)name deleteData:(BOOL)deleteData
    folderNames:(NSArray<NSString *> *)folderNames {
    NSString *bundlePath = nil;
    @try {
        if ([appInfo respondsToSelector:@selector(bundlePath)])
            bundlePath = ((NSString *(*)(id, SEL))objc_msgSend)(
                appInfo, @selector(bundlePath));
    } @catch (NSException *e) {}
    if (!bundlePath.length)
        bundlePath = SimplePrivateBundlePathForKey(key);
    NSString *iconPath = nil;
    if (key.length) {
        NSDictionary *entry = SimpleCustomLoad()[key];
        NSString *file = entry[@"icon"];
        iconPath = [file isKindOfClass:NSString.class]
            ? SimpleCustomIconPath(file) : nil;
    }
    // Perf: file/keychain deletion runs off the main
    // thread in two phases, preserving the original step
    // order exactly: bundle removal, then (main) host
    // removeApp + deleted marking + model refresh, then
    // data/keychain/icon deletion, then (main) custom /
    // category cleanup, notification and reload.
    dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_UTILITY, 0), ^{
        NSError *error = nil;
        BOOL removed =
            SimpleIsValidatedPrivateBundlePath(bundlePath) &&
            [NSFileManager.defaultManager
                removeItemAtPath:bundlePath.stringByStandardizingPath
                error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!removed) {
                UIWindow *host = SimpleHostWindow();
                UIViewController *appList =
                    SimpleFindAppListVC(host.rootViewController);
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:@"卸载失败"
                    message:error.localizedDescription ?:
                        @"找不到应用包，未删除任何内容。"
                    preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:@"好"
                    style:UIAlertActionStyleDefault
                    handler:^(UIAlertAction *action) {
                        [self restoreEditingSoon];
                    }]];
                [appList presentViewController:alert animated:YES
                                    completion:nil];
                return;
            }
            UIWindow *host = SimpleHostWindow();
            @try {
                static Class helper;
                if (!helper)
                    helper = NSClassFromString(@"LCUITweakHelper");
                SEL removeSel = NSSelectorFromString(@"removeApp:");
                if (model && helper &&
                    [helper respondsToSelector:removeSel])
                    ((void (*)(id, SEL, id))objc_msgSend)(
                        helper, removeSel, model);
            } @catch (NSException *e) {}
            if (!SimpleDeletedKeys)
                SimpleDeletedKeys = [NSMutableSet set];
            if (key.length) [SimpleDeletedKeys addObject:key];
            SimpleGridOrderGeneration++;
            SimpleGridOrderCacheInvalidate();
            [SimpleCategoryIconCache removeAllObjects];
            SimpleRefreshModelCache(YES);
            if (host) {
                UICollectionView *grid =
                    SimpleFindAppCollection(host);
                [grid reloadData];
                [grid layoutIfNeeded];
            }
            dispatch_async(dispatch_get_global_queue(
                    QOS_CLASS_UTILITY, 0), ^{
                if (deleteData) {
                    NSString *docs =
                        NSSearchPathForDirectoriesInDomains(
                            NSDocumentDirectory,
                            NSUserDomainMask, YES).firstObject;
                    NSString *dataRoot = [docs
                        stringByAppendingPathComponent:
                            @"Data/Application"];
                    for (NSString *folder in folderNames) {
                        if (!SimpleSafePathComponent(folder))
                            continue;
                        NSString *dataPath =
                            SimpleValidatedChildPath(dataRoot, folder);
                        if (!dataPath) continue;
                        [NSFileManager.defaultManager
                            removeItemAtPath:dataPath error:nil];
                        for (id secClass in @[
                                (__bridge id)kSecClassGenericPassword,
                                (__bridge id)kSecClassInternetPassword,
                                (__bridge id)kSecClassCertificate,
                                (__bridge id)kSecClassKey,
                                (__bridge id)kSecClassIdentity]) {
                            SecItemDelete((__bridge CFDictionaryRef)@{
                                (__bridge id)kSecClass: secClass,
                                @"alis": folder});
                        }
                    }
                }
                if (iconPath)
                    [NSFileManager.defaultManager
                        removeItemAtPath:iconPath error:nil];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (key.length) {
                        [SimpleCustomLoad() removeObjectForKey:key];
                        [SimpleCustomIconCache
                            removeObjectForKey:key];
                        SimpleCustomSave();
                        BOOL categoryChanged = NO;
                        for (NSMutableDictionary *cat in
                                SimpleCategoryLoad()) {
                            NSMutableArray *apps = cat[@"apps"];
                            if ([apps containsObject:key]) {
                                [apps removeObject:key];
                                categoryChanged = YES;
                            }
                        }
                        if (categoryChanged) SimpleCategorySave();
                    }
                    [NSNotificationCenter.defaultCenter
                        postNotificationName:
                            @"LCUIAppListDidChangeNotification"
                        object:nil];
                    SimpleRefreshCategoryUI();
                    UIWindow *hostNow = SimpleHostWindow();
                    if (hostNow) {
                        UICollectionView *grid =
                            SimpleFindAppCollection(hostNow);
                        [grid reloadData];
                        [grid layoutIfNeeded];
                    }
                    [self restoreEditingSoon];
                });
            });
        });
    });
}
- (void)resetWallpaper {
    if (SimpleIsGuestNow()) return;
    SimpleSaveWallpaper(nil, 0);
    UIWindow *host = SimpleHostWindow();
    if (host) SimpleApplyWallpaper(host);
}
- (void)chooseWallpaper {
    if (SimpleIsGuestNow()) return;
    UIWindow *host = SimpleHostWindow();
    UIViewController *appList = SimpleFindAppListVC(host.rootViewController);
    if (!appList || appList.presentedViewController) return;
    SimplePickerMode = 0;
    SimpleIconEditKey = nil;
    PHPickerConfiguration *config = [PHPickerConfiguration new];
    config.selectionLimit = 1;
    config.filter = [PHPickerFilter imagesFilter];
    config.preferredAssetRepresentationMode =
        PHPickerConfigurationAssetRepresentationModeCurrent;
    PHPickerViewController *picker =
        [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [appList presentViewController:picker animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker
    didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *provider = results.firstObject.itemProvider;
    if (!provider || ![provider canLoadObjectOfClass:UIImage.class]) {
        BOOL iconMode = SimplePickerMode == 1;
        [picker dismissViewControllerAnimated:YES completion:^{
            if (iconMode) [self restoreEditingSoon];
        }];
        return;
    }
    [provider loadObjectOfClass:UIImage.class
              completionHandler:^(__kindof id<NSItemProviderReading> object,
                                  NSError *error) {
        UIImage *image = [object isKindOfClass:UIImage.class] ? object : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIWindow *host = SimpleHostWindow();
            UIViewController *appList =
                SimpleFindAppListVC(host.rootViewController);
            [picker dismissViewControllerAnimated:YES completion:^{
                if (!image || !appList) return;
                if (SimplePickerMode == 1 && SimpleIconEditKey.length) {
                    NSString *key = [SimpleIconEditKey copy];
                    SimpleIconEditorVC *iconEditor =
                        [SimpleIconEditorVC new];
                    iconEditor.image = image;
                    iconEditor.modalPresentationStyle =
                        UIModalPresentationFullScreen;
                    iconEditor.onDone = ^(UIImage *result) {
                        if (!result) return;
                        NSString *file = SimpleCustomIconFileName(key);
                        NSString *path = SimpleCustomIconPath(file);
                        if (!path) return;
                        dispatch_async(dispatch_get_global_queue(
                                QOS_CLASS_UTILITY, 0), ^{
                            [UIImageJPEGRepresentation(result, 0.92)
                                writeToFile:path atomically:YES];
                            dispatch_async(dispatch_get_main_queue(), ^{
                                NSMutableDictionary *entry =
                                    SimpleCustomLoad()[key];
                                if (!entry) {
                                    entry = [NSMutableDictionary dictionary];
                                    SimpleCustomLoad()[key] = entry;
                                }
                                entry[@"icon"] = file;
                                if (!SimpleCustomIconCache) {
                                    SimpleCustomIconCache = [NSCache new];
                                    SimpleCustomIconCache.countLimit = 64;
                                }
                                [SimpleCustomIconCache
                                    setObject:result forKey:key];
                                SimpleCustomSave();
                                SimpleRefreshCustomNow();
                                [self restoreEditingSoon];
                            });
                        });
                    };
                    iconEditor.onCancel = ^{
                        [self restoreEditingSoon];
                    };
                    [appList presentViewController:iconEditor
                                          animated:YES completion:nil];
                    return;
                }
                SimpleWallpaperEditorVC *editor = [SimpleWallpaperEditorVC new];
                editor.image = image;
                editor.dim = SimpleWallpaperDim();
                editor.modalPresentationStyle = UIModalPresentationFullScreen;
                editor.onDone = ^(UIImage *result, CGFloat dim, BOOL clear) {
                    SimpleSaveWallpaper(clear ? nil : result, dim);
                    UIWindow *w = SimpleHostWindow();
                    if (w) SimpleApplyWallpaper(w);
                };
                [appList presentViewController:editor animated:YES completion:nil];
            }];
        });
    }];
}
- (void)memoryWarning {
    // Perf: drop every rebuildable cache; visible cells
    // retain their applied icon/label, wallpaper stays.
    [SimpleCustomIconCache removeAllObjects];
    [SimpleCategoryIconCache removeAllObjects];
    [SimpleCapturedDisplayByKey removeAllObjects];
    [SimpleClassNameVerdicts removeAllObjects];
}
- (void)fadeFrame {
    // Batch506: no scroll-driven recolouring (deleted
    // with the per-row bands); only the top fade moves.
    SimpleRefreshTopFade();
}
// Batch481 (user: 返回系统黑屏,再进宿主黑屏): leaving to
// the system and coming back showed black. While
// backgrounded the display links pause and the guest
// remote scene suspends; on return, tick's guest-cover
// early return (Batch479) kept skipping every restoring
// pass -- wallpaper, nav style, fixed header all stayed
// in their covered/hidden state over a window whose
// background was never set (black), so the host came
// back black until some later state change forced a
// full pass. On resign-active, leave a non-black window
// and a correctly framed wallpaper for the snapshot; on
// foreground, force one full restoring pass immediately
// (guest re-pinned inside it if it still covers).
- (void)appWillResignActive:(NSNotification *)note {
    SimpleForegroundHandled = NO; // batch527: re-arm
    if (SimpleIsGuestNow()) return;
    UIWindow *window = SimpleHostWindow();
    if (!window) return;
    window.backgroundColor = UIColor.systemBackgroundColor;
    if (SimpleWallpaperView) {
        SimpleWallpaperView.hidden = NO;
        SimpleWallpaperView.alpha = 1;
        UIView *host = SimpleWallpaperView.superview;
        if (host) SimpleWallpaperView.frame = host.bounds;
    }
}
- (void)appDidBecomeActive:(NSNotification *)note {
    if (SimpleIsGuestNow()) return;
    // Batch527: WillEnterForeground + DidBecomeActive
    // are one return, not two; the second notification
    // must not re-run the forced full pass inside the
    // expansion animation.
    if (SimpleForegroundHandled) return;
    SimpleForegroundHandled = YES;
    UIWindow *window = SimpleHostWindow();
    if (window) {
        window.backgroundColor = UIColor.systemBackgroundColor;
        SimpleApplyWallpaper(window);
    }
    // Batch527: hold the dock's previous state through
    // the expansion (see SimpleDockHoldUntil), then
    // re-apply visibility once, by the then-current
    // tab / covering guest -- not a full pass.
    SimpleDockHoldUntil = CFAbsoluteTimeGetCurrent() + 0.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.55 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (SimpleIsGuestNow()) return;
            UIWindow *host = SimpleHostWindow();
            if (host) SimpleApplyDockVisibility(host);
        });
    SimpleForegroundRestore = YES;
    SimpleForceNextFullPass = YES;
    if (SimpleCoverLink) SimpleCoverLink.paused = NO;
    if (SimpleFadeLink) SimpleFadeLink.paused = YES;
    [self tick];
    // The guest scene may need a beat to re-attach after
    // resume; one more forced pass shortly after covers
    // a first pass that ran before it (or the host view
    // hierarchy) was back. Batch527: only when no guest
    // covers the host -- under a covering guest this
    // repeat landed in the rebound window and was the
    // visible flash; the first pass already restored
    // the batch481 black-screen state.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.35 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (SimpleIsGuestNow()) return;
            UIWindow *host = SimpleHostWindow();
            if (host && SimpleGuestSceneVisible(host)) return;
            SimpleForegroundRestore = YES;
            SimpleForceNextFullPass = YES;
            [self tick];
        });
}
- (void)coverFrame {
    if (!SimpleGuestCoverKnown) {
        SimpleCoverLink.paused = YES;
        return;
    }
    UIViewController *guest = SimpleCoverGuest;
    UIWindow *window = SimpleHostWindow();
    BOOL gone = !guest || !guest.isViewLoaded ||
        !SimpleViewChainVisible(guest.view, window);
    if (!gone) return;
    // Another guest may still cover; verify once, then
    // restore the header this frame, not up to 0.5s later.
    if (window && SimpleGuestSceneVisible(window)) return;
    SimpleGuestCoverKnown = NO;
    SimpleCoverLink.paused = YES;
    SimpleForceNextFullPass = YES;
    [self tick];
}
- (void)observeValueForKeyPath:(NSString *)keyPath
        ofObject:(id)object change:(NSDictionary *)change
        context:(void *)context {
    if (![keyPath isEqualToString:@"contentOffset"]) return;
    if (!SimpleFadeActive) return;
    SimpleFadeLink.paused = YES;
    // Batch426: refresh now, not only on a later display-link
    // frame that the idle check might skip.
    SimpleRefreshTopFade();
}
// Batch548: the host posts LCUIAppListDidChangeNotification
// on every install/uninstall; the store side already
// listened (batch427) but the app grid never did, so after
// an install jumped to the App page the category filter
// kept the pre-install order/model caches and apps stayed
// missing until a manual refresh. Debounce one beat (the
// host writes LCAppGridOrder and its model list around the
// same moment), then drop both caches and reload the grid
// once so index->key mapping is rebuilt from fresh data.
- (void)appListDidChange:(NSNotification *)note {
    if (SimpleIsGuestNow()) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self
        selector:@selector(applyAppListChange) object:nil];
    [self performSelector:@selector(applyAppListChange)
               withObject:nil afterDelay:0.35];
}
- (void)applyAppListChange {
    if (SimpleIsGuestNow()) return;
    SimpleGridOrderGeneration++;
    SimpleGridOrderCacheInvalidate();
    SimpleInvalidateModelCache();
    UIWindow *window = SimpleHostWindow();
    if (!window || SimpleGuestSceneVisible(window) ||
        SimpleEditingNow())
        return;
    UICollectionView *grid = SimpleFindAppCollection(window);
    if (!grid) return;
    [grid.collectionViewLayout invalidateLayout];
    [grid reloadData];
}
- (void)tabSelectionChanged:(NSNotification *)note {
    if (!NSThread.isMainThread || SimpleIsGuestNow()) return;
    UIWindow *window = SimpleHostWindow();
    if (!window) return;
    NSString *tab = [note.object isKindOfClass:NSString.class]
        ? note.object : SimpleSelectedTab();
    SimpleApplyDockVisibility(window); // batch525
    if (SimpleGuestSceneVisible(window)) {
        // Batch495: still sync the source overlay to the
        // tab under a covering/background guest, or it
        // stays fronted over whichever page comes next and
        // that page's apps cannot be tapped.
        SimpleApplySourcePage(window, SimpleLastNavRect,
            [tab isEqualToString:@"sources"]);
        if (![tab isEqualToString:@"apps"])
            SimpleClearTopFade();
        return;
    }
    BOOL onApps = !tab.length || [tab isEqualToString:@"apps"];
    UITabBar *tabBar = (SimpleCachedTabBar &&
        SimpleCachedTabBar.window == window)
            ? SimpleCachedTabBar : nil;
    SimpleApplyNavStyle(tabBar, window, CGRectNull, nil, YES);
    if (onApps) {
        // Event-driven restore of the apps-page state the
        // tick now skips while other tabs are selected.
        SimpleStripAppHeader(window);
        SimpleApplyToolbar(window);
        SimpleApplyWallpaper(window);
        if (!CGRectIsEmpty(SimpleLastNavRect))
            SimpleApplyTopFade(window, SimpleLastNavRect, YES, self);
        [self applyPrivacyState];
        // Batch548: landing on the App page (install jumps
        // here) with a category selected -- if the filtered
        // order no longer lines up with the grid count, the
        // index->key map is stale; schedule the same cache
        // drop + reload the install notification uses.
        if (SimpleSelectedCategory()) {
            UICollectionView *grid =
                SimpleFindAppCollection(window);
            NSInteger s0 = grid && grid.numberOfSections > 0
                ? [grid numberOfItemsInSection:0] : 0;
            NSArray<NSString *> *filtered =
                s0 > 0 ? SimpleFilteredGridOrderKeys(NO) : nil;
            if (s0 > 0 && filtered &&
                (NSInteger)filtered.count != s0)
                [self appListDidChange:nil];
        }
    } else {
        SimpleClearTopFade(); // mask resident, link paused
    }
    SimpleApplySourcePage(window, SimpleLastNavRect,
        [tab isEqualToString:@"sources"]);
    // Batch482: align module/settings synchronously on the
    // switch (and once more after layout settles) instead
    // of waiting for the 0.5s tick, which landed after the
    // list had laid out and left it shifted down.
    if (([tab isEqualToString:@"tweaks"] ||
         [tab isEqualToString:@"settings"]) &&
        !CGRectIsEmpty(SimpleLastNavRect)) {
        NSString *alignTab = [tab copy];
        NSMutableArray<UIView *> *allViews =
            [NSMutableArray array];
        SimpleCollectChromeViews(window, allViews);
        SimpleAlignOtherTabNav(window, SimpleLastNavRect,
                               allViews, alignTab);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIWindow *host = SimpleHostWindow();
            if (!host || SimpleIsGuestNow() ||
                SimpleGuestSceneVisible(host) ||
                CGRectIsEmpty(SimpleLastNavRect))
                return;
            NSMutableArray<UIView *> *views =
                [NSMutableArray array];
            SimpleCollectChromeViews(host, views);
            SimpleAlignOtherTabNav(host, SimpleLastNavRect,
                                   views, alignTab);
        });
    }
}
- (void)tick {
    if (SimpleIsGuestNow()) {
        // Batch482: alignment correction stays resident on
        // the module/settings host; revoking it here (and
        // re-applying on return) was the down-shift.
        SimpleRemoveNavViews();
        return;
    }
    // Batch479: while a guest covers the host, the full
    // pass (whole-window view collection, toolbar, wallpaper,
    // nav restyle) landing inside the guest's 0.3s opening
    // animation hitched the top bar a beat behind the
    // content, and restyling the window mid-animation
    // flipped the bar. Only watch for the guest leaving;
    // coverFrame forces the restoring full pass that frame.
    // Batch481: except the first pass after returning from
    // the system -- that one must restore even under a
    // covering guest, or the host stays black.
    // Batch486: pending privacy open completes even if
    // cover detection is stuck on a dead guest view; it
    // used to sit behind this early return forever.
    [self checkPendingPrivacyOpen];
    if (!SimpleForegroundRestore) {
        UIViewController *guest = SimpleCoverGuest;
        UIWindow *guestWindow = guest.isViewLoaded
            ? guest.view.window : nil;
        if (guestWindow &&
            SimpleViewChainVisible(guest.view, guestWindow)) {
            CGRect frame = [guest.view
                convertRect:guest.view.bounds toView:guestWindow];
            if (frame.size.width >
                    guestWindow.bounds.size.width * 0.5 &&
                frame.size.height >
                    guestWindow.bounds.size.height * 0.5) {
                SimpleGuestCoverKnown = YES;
                if (!SimpleCoverLink) {
                    SimpleCoverLink = [CADisplayLink
                        displayLinkWithTarget:self
                        selector:@selector(coverFrame)];
                    SimpleConfigurePollingLink(SimpleCoverLink);
                    [SimpleCoverLink
                        addToRunLoop:NSRunLoop.mainRunLoop
                        forMode:NSRunLoopCommonModes];
                }
                SimpleCoverLink.paused = NO;
                // Batch495: keep page overlays matched to
                // the selected tab even while a guest
                // covers the host; a stale source overlay
                // or fixed header left over another page
                // eats its taps (其他页面进不去应用,本体能进).
                UIWindow *hostWindow = SimpleHostWindow();
                NSString *tab = SimpleSelectedTab();
                if (hostWindow)
                    SimpleApplyDockVisibility(hostWindow);
                if (hostWindow) {
                    if (tab.length) {
                        if (![tab isEqualToString:@"sources"])
                            SimpleApplySourcePage(hostWindow,
                                SimpleLastNavRect, NO);
                        if (![tab isEqualToString:@"apps"])
                            SimpleClearTopFade();
                    }
                }
                return;
            }
        }
    }
    SimpleSyncEditingState();
    static NSUInteger tickCount = 0;
    tickCount++;
    // Perf: signature compared field-wise, no string
    // built per tick; selected tab read once and reused
    // through the full pass below.
    NSString *selectedTab = SimpleSelectedTab();
    static NSString *lastTab = nil;
    static BOOL lastPrivacyOpened = NO;
    static BOOL lastPrivacyPending = NO;
    static BOOL lastEditing = NO;
    static CGSize lastNavSize = {0, 0};
    static UIImage *lastWallpaper = nil;
    static CGFloat lastDim = -1;
    static NSString *lastCountText = nil;
    BOOL editingNow = SimpleEditingNow();
    BOOL signatureChanged =
        ![(selectedTab ?: @"") isEqualToString:lastTab ?: @""] ||
        lastPrivacyOpened != SimplePrivacyOpened ||
        lastPrivacyPending != SimplePrivacyPendingOpen ||
        lastEditing != editingNow ||
        !CGSizeEqualToSize(lastNavSize, SimpleLastNavRect.size) ||
        lastWallpaper != SimpleWallpaperCached ||
        fabs(lastDim - SimpleWallpaperDim()) > 0.001 ||
        ![(SimpleAppHeaderCountText ?: @"")
            isEqualToString:lastCountText ?: @""];
    lastTab = [selectedTab copy];
    lastPrivacyOpened = SimplePrivacyOpened;
    lastPrivacyPending = SimplePrivacyPendingOpen;
    lastEditing = editingNow;
    lastNavSize = SimpleLastNavRect.size;
    lastWallpaper = SimpleWallpaperCached;
    lastDim = SimpleWallpaperDim();
    lastCountText = [SimpleAppHeaderCountText copy];
    SimpleInstallGuestStyleHook();
    SimpleInstallAppListFirstFrameHook(); // batch544 retry
    if (SimpleGuestCoverKnown &&
        !SimpleGuestSceneVisible(SimpleHostWindow()))
        SimpleForceNextFullPass = YES;
    // Perf: full-pass fallback every 3s (was 2s); tab /
    // privacy / guest / foreground changes are
    // event-driven or signature changes above.
    BOOL fullPass = tickCount % 6 == 1 ||
        SimpleForceNextFullPass || signatureChanged;
    SimpleForceNextFullPass = NO;
    SimpleForegroundRestore = NO; // Batch481: consumed
    if (!fullPass) {
        [self applyPrivacyState];
        // Batch428: resident short-content offset clamp at
        // tick cadence; fade refresh only while active.
        if (SimpleFadeActive) SimpleRefreshTopFade();
        return;
    }
    UIWindow *window = SimpleHostWindow();
    if (!window) { SimpleRemoveNavViews(); return; }
    UIWindow *key = SimpleKeyWindow();
    BOOL hostFront = !key || key == window;
    BOOL onAppsTab = !selectedTab.length ||
        [selectedTab isEqualToString:@"apps"];
    // Perf: apps-page-only work is skipped on other tabs;
    // tabSelectionChanged restores it on return.
    if (onAppsTab) SimpleStripAppHeader(window);
    SimpleApplyToolbar(window);
    if (onAppsTab) SimpleApplyWallpaper(window);
    SimpleInstallCustomAppBlock(); // retry until classes resolve
    SimpleInstallEditGateBlock();
    if (onAppsTab) {
        SimpleApplyCustomVisible(window);
        UICollectionView *grid = SimpleFindAppCollection(window);
        for (UICollectionViewCell *cell in grid.visibleCells) {
            if (!SimpleIsIconCell(cell)) continue;
            if (!editingNow) {
                if ([cell.contentView.layer
                        animationForKey:@"LCEditLayout"])
                    SimpleClearCellJiggle(cell);
            } else {
                // Batch479: still editing after a category
                // reload / guest return, jiggle gone: put it
                // back instead of only ever clearing it.
                SimpleEnsureCellJiggle(cell);
            }
        }
    }
    // Batch495: the footer LCAppGridLabel's triple-tap is
    // the host's hidden-apps unlock entry (and the shield's
    // own path to it). Disabling it here every pass killed
    // privacy entry outright; the count text is already
    // stripped at the label setter, so nothing here needs
    // touching.
    UITabBar *tabBar = (SimpleCachedTabBar && SimpleCachedTabBar.window == window &&
                        !SimpleCachedTabBar.hidden) ? SimpleCachedTabBar : SimpleFindTabBar(window);
    SimpleCachedTabBar = tabBar;
    CGRect navRect;
    if (tabBar && tabBar.superview) {
        navRect = SimpleNavVisualRect(tabBar);
    } else {
        CGFloat w = MIN(340, window.bounds.size.width - 140);
        navRect = CGRectMake((window.bounds.size.width - w) / 2,
                             window.safeAreaInsets.top + 4, w, 48);
    }
    if (CGRectIsEmpty(navRect) || navRect.origin.y < 20 || navRect.origin.y > 160) {
        if (!CGRectIsEmpty(SimpleLastNavRect)) navRect = SimpleLastNavRect;
        else {
            CGFloat w = MIN(340, window.bounds.size.width - 140);
            navRect = CGRectMake((window.bounds.size.width - w) / 2,
                                 window.safeAreaInsets.top + 4, w, 48);
        }
    }
    SimpleLastNavRect = navRect;
    BOOL guestCover = SimpleGuestSceneVisible(window);
    SimpleGuestCoverKnown = guestCover;
    SimpleApplyDockVisibility(window); // batch525
    if (guestCover) {
        // Pin any guest the init hook missed (already open
        // when the plugin loaded) and watch for its exit
        // so the header returns with the page. The tracked
        // guest pins directly; only an untracked covering
        // guest needs the VC scan.
        if (SimpleCoverGuestVisible(window, 0.5)) {
            SimplePinGuestStyle(SimpleCoverGuest);
        } else {
            NSMutableArray<UIViewController *> *vcs =
                [NSMutableArray array];
            SimpleCollectVCs(window.rootViewController, vcs);
            for (UIViewController *vc in vcs)
                if (SimpleIsGuestClass(vc.class) &&
                    vc.isViewLoaded &&
                    SimpleViewChainVisible(vc.view, window)) {
                    SimplePinGuestStyle(vc);
                    SimpleCoverGuest = vc;
                }
        }
        if (!SimpleCoverLink) {
            SimpleCoverLink = [CADisplayLink
                displayLinkWithTarget:self
                selector:@selector(coverFrame)];
            SimpleConfigurePollingLink(SimpleCoverLink);
            [SimpleCoverLink addToRunLoop:NSRunLoop.mainRunLoop
                forMode:NSRunLoopCommonModes];
        }
        SimpleCoverLink.paused = NO;
    } else if (SimpleCoverLink) {
        SimpleCoverLink.paused = YES;
    }
    BOOL onAppsPage = hostFront && !guestCover && SimpleOnAppRootPage(window);
    NSMutableArray<UIView *> *chromeViews = nil;
    if (hostFront && !guestCover) {
        chromeViews = [NSMutableArray array];
        SimpleCollectChromeViews(window, chromeViews);
        SimpleAlignOtherTabNav(window, navRect, chromeViews,
                               selectedTab);
    }
    {
        BOOL fadeActive = hostFront && !guestCover && onAppsTab;
        SimpleApplyTopFade(window, navRect, fadeActive, self);
    }
    SimpleApplySourcePage(window, navRect,
        hostFront && !guestCover &&
        [selectedTab isEqualToString:@"sources"]);
    CGRect rightRect = chromeViews
        ? SimpleRightButtonRect(chromeViews, window, navRect, tabBar)
        : CGRectNull;
    SimpleApplyNavStyle(tabBar, window, rightRect, chromeViews,
                        hostFront && !guestCover);
    [self applyPrivacyState];
    if (onAppsTab) SimpleInstallSwappedLayout(window);
    if (onAppsPage && SimplePrivacyOpened && !SimpleScrolledToHidden) {
        UICollectionView *collection = SimpleFindAppCollection(window);
        if (collection && collection.numberOfSections >= 2) {
            SimpleScrolledToHidden = YES;
            [collection setContentOffset:CGPointMake(collection.contentOffset.x,
                                                     -collection.adjustedContentInset.top)
                                animated:YES];
        }
    }
}
@end

// Batch544 (user: 冷启动黑闪/改): cold start presented
// black -> plain-gray host frame -> styled frame, one
// frame each. Search/title were source-intercepted in
// the constructor, but wallpaper, fixed header, toolbar
// and nav style were only applied by the 0.5s tick /
// DidBecomeActive pass -- both after the first frame was
// already on screen. Apply the same style synchronously
// in the app-list lifecycle (viewDidLoad before it has a
// window, viewWillAppear before it is visible), so the first
// presented frame is already the styled one. The tick
// remains the resident reconciler; nothing here replaces
// it, and every apply below is the existing idempotent
// function the tick/tab paths already call.
static IMP SimpleOrigAppListViewDidLoad = NULL;
static IMP SimpleOrigAppListWillAppear = NULL;
static BOOL SimpleApplyingFirstFrame = NO;
static void SimpleApplyFirstFrameStyle(
        UIViewController *appList) {
    if (!appList || SimpleIsGuestNow() ||
        SimpleApplyingFirstFrame ||
        !appList.isViewLoaded)
        return;
    SimpleApplyingFirstFrame = YES;
    @try {
        SimpleAppListVCRef = appList;
        UIWindow *window = appList.view.window;
        if (!window) {
            // viewDidLoad: no window yet, but the grid
            // already exists -- wallpaper in at index 0
            // and clear backgrounds now; willAppear
            // completes the rest with the window present.
            SimpleApplyWallpaperToAppList(appList, nil);
        } else {
            if (![window.backgroundColor
                    isEqual:UIColor.systemBackgroundColor])
                window.backgroundColor =
                    UIColor.systemBackgroundColor;
            SimpleStripAppHeader(window);
            SimpleApplyToolbar(window);
            SimpleApplyWallpaper(window);
            // Swapped layout before the fade/header pass
            // (the tick installs it last, so its first
            // pass positioned no header); layout now so
            // the header frame exists this frame.
            SimpleInstallSwappedLayout(window);
            // Batch545: no layoutIfNeeded here -- forcing
            // layout inside viewWillAppear re-entered the
            // host layout pass and hung cold start.
            UITabBar *tabBar = SimpleFindTabBar(window);
            SimpleCachedTabBar = tabBar;
            CGRect navRect = (tabBar && tabBar.superview)
                ? SimpleNavVisualRect(tabBar) : CGRectZero;
            if (CGRectIsEmpty(navRect) ||
                navRect.origin.y < 20 ||
                navRect.origin.y > 160) {
                if (!CGRectIsEmpty(SimpleLastNavRect))
                    navRect = SimpleLastNavRect;
                else {
                    CGFloat w = MIN(340,
                        window.bounds.size.width - 140);
                    navRect = CGRectMake(
                        (window.bounds.size.width - w) / 2,
                        window.safeAreaInsets.top + 4,
                        w, 48);
                }
            }
            SimpleLastNavRect = navRect;
            SimpleApplyTopFade(window, navRect, YES,
                               SimplePrivacyTarget.shared);
            SimpleApplyNavStyle(tabBar, window, CGRectNull,
                                nil, YES);
            objc_setAssociatedObject(appList,
                @selector(simpleFirstFrameStyled), @YES,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } @catch (__unused NSException *exception) {
    }
    SimpleApplyingFirstFrame = NO;
}
static void SimpleAppListViewDidLoad(id self, SEL _cmd) {
    ((void (*)(id, SEL))SimpleOrigAppListViewDidLoad)(
        self, _cmd);
    SimpleApplyFirstFrameStyle((UIViewController *)self);
}
static void SimpleAppListWillAppear(id self, SEL _cmd,
                                    BOOL animated) {
    ((void (*)(id, SEL, BOOL))
        SimpleOrigAppListWillAppear)(self, _cmd, animated);
    SimpleApplyFirstFrameStyle((UIViewController *)self);
}
static IMP SimpleHookAppListMethod(Class cls, SEL sel,
                                   IMP imp) {
    unsigned count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method own = NULL;
    for (unsigned i = 0; i < count; i++)
        if (method_getName(methods[i]) == sel) {
            own = methods[i];
            break;
        }
    free(methods);
    if (own)
        return method_setImplementation(own, imp);
    // Inherited (viewWillLayoutSubviews): add an override
    // on the app-list class only, never replace
    // UIViewController's implementation.
    Method superMethod = class_getInstanceMethod(
        UIViewController.class, sel);
    if (superMethod &&
        class_addMethod(cls, sel, imp,
            method_getTypeEncoding(superMethod)))
        return method_getImplementation(superMethod);
    return NULL;
}
static void SimpleInstallAppListFirstFrameHook(void) {
    static BOOL done = NO;
    if (done) return;
    Class cls = SimpleAppListClass ?:
        SimpleHostClass(@"LCAppListViewController");
    if (!cls) return; // retry on next tick
    SimpleAppListClass = cls;
    if (!SimpleOrigAppListViewDidLoad)
        SimpleOrigAppListViewDidLoad =
            SimpleHookAppListMethod(cls,
                @selector(viewDidLoad),
                (IMP)SimpleAppListViewDidLoad);
    if (!SimpleOrigAppListWillAppear)
        SimpleOrigAppListWillAppear =
            SimpleHookAppListMethod(cls,
                @selector(viewWillAppear:),
                (IMP)SimpleAppListWillAppear);
    done = SimpleOrigAppListViewDidLoad != NULL &&
           SimpleOrigAppListWillAppear != NULL;
}

static void SimpleInstallPrivacyNav(void) {
    NSUserDefaults *suite = SimpleSharedSuite();
    // Batch496 (user: 已隐藏还是无效): forcing strict
    // hiding on removed the hidden section entirely while
    // locked, leaving only the footer triple-tap as the
    // unlock entry -- a boundary supplementary view that
    // is off-screen under a full grid, so the shield tap
    // never reached authentication. With strict hiding
    // off the host keeps a skeleton section (our layout
    // hides it while privacy is closed, so nothing shows)
    // and selecting a skeleton is the host's own unlock
    // path, reachable the same frame the shield opens.
    [suite setBool:NO forKey:@"LCStrictHiding"];
    [suite synchronize];
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"LCStrictHiding"];
    [NSUserDefaults.standardUserDefaults synchronize];

    // Batch545 (user: 卡主黑屏/进不去/修): 544 ran this
    // install (and a full tick) synchronously inside the
    // constructor/dlopen, before the host finished
    // launching -- cold start hung on black. Back to the
    // proven 543 async hop; first-frame style comes from
    // the app-list lifecycle hooks, not this install.
    dispatch_async(dispatch_get_main_queue(), ^{
        static BOOL installed = NO;
        if (installed) return;
        installed = YES;
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.5
                                                 target:SimplePrivacyTarget.shared
                                               selector:@selector(tick)
                                               userInfo:nil repeats:YES];
        // Perf: tolerance lets the system coalesce this
        // resident wakeup with others (heat/battery).
        timer.tolerance = 0.15;
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSDefaultRunLoopMode];
        [NSNotificationCenter.defaultCenter addObserver:
            SimplePrivacyTarget.shared
            selector:@selector(memoryWarning)
            name:UIApplicationDidReceiveMemoryWarningNotification
            object:nil];
        [NSNotificationCenter.defaultCenter addObserver:
            SimplePrivacyTarget.shared
            selector:@selector(tabSelectionChanged:)
            name:@"LCUITabSelectionDidChangeNotification"
            object:nil];
        // Batch548: install/uninstall -> category grid
        // caches + reload (see appListDidChange:).
        [NSNotificationCenter.defaultCenter addObserver:
            SimplePrivacyTarget.shared
            selector:@selector(appListDidChange:)
            name:@"LCUIAppListDidChangeNotification"
            object:nil];
        // Batch481: return-from-system black screen.
        [NSNotificationCenter.defaultCenter addObserver:
            SimplePrivacyTarget.shared
            selector:@selector(appWillResignActive:)
            name:UIApplicationWillResignActiveNotification
            object:nil];
        [NSNotificationCenter.defaultCenter addObserver:
            SimplePrivacyTarget.shared
            selector:@selector(appDidBecomeActive:)
            name:UIApplicationDidBecomeActiveNotification
            object:nil];
        [NSNotificationCenter.defaultCenter addObserver:
            SimplePrivacyTarget.shared
            selector:@selector(appDidBecomeActive:)
            name:UIApplicationWillEnterForegroundNotification
            object:nil];
        [SimplePrivacyTarget.shared tick];
    });
}

__attribute__((constructor, used))
static void SimpleFrameworkEntry(void) {
    @autoreleasepool {
        Class defaults = NSUserDefaults.class;
        if (![defaults respondsToSelector:@selector(isLiveProcess)] ||
            ![defaults respondsToSelector:@selector(lcGuestAppId)] ||
            ![defaults respondsToSelector:@selector(lcMainBundle)] ||
            [defaults isLiveProcess] || [defaults lcGuestAppId]) return;
        NSBundle *host = [defaults lcMainBundle];
        if (![host.bundlePath isEqualToString:NSBundle.mainBundle.bundlePath])
            return;
        NSString *version =
            host.infoDictionary[@"CFBundleShortVersionString"];
        BOOL versionOK = [version isKindOfClass:NSString.class] &&
            [version compare:@"3.8" options:NSNumericSearch] !=
                NSOrderedAscending;
        BOOL featuresOK = NSClassFromString(@"LCUtils") &&
            SimpleHostClass(@"LCAppListViewController") &&
            NSClassFromString(@"LCUITweakHelper");
        if (!versionOK && !featuresOK) {
            NSLog(@"[Simple] host version %@ unsupported, features missing",
                  version ?: @"unknown");
            return;
        }
        if (!NSClassFromString(@"LCUtils")) return;
        SimpleInstallPadIdiom();
        // Batch518: custom labels/icons and the model
        // identity cache load up front, so the first
        // APP-page cells resolve and rename in their
        // first layout pass instead of after a tick.
        SimpleCustomLoad();
        SimpleRefreshModelCache(YES);
        // Batch544/545: arm the app-list first-frame
        // hooks in the constructor (hook install only,
        // no decode/tick here -- 545 hang fix), so the
        // first presented frame is already styled.
        [LCSVStore commitAtHostStartup];
        [LCSVAppUpdater activateAtHostStartup];
        SimpleInstallSearchLargeTitleBlock();
        SimpleInstallToolbarBlock();
        SimpleInstallCustomAppBlock();
        SimpleInstallEditGateBlock();
        SimpleInstallAppListFirstFrameHook();
        SimpleInstallPrivacyNav();
    }
}
