#import "Browser.h"
#import <objc/runtime.h>
#import "AppCell.h"
#import "SourceCell.h"
#import "GroupCell.h"
#import "AppUpdater.h"


#import <objc/message.h>

static NSString *const LCSVDisabledSourcesKey = @"LCSourceView.DisabledSources";

// Batch273: glass recipe ported whole from Ying (影玻璃代码.txt:
// LCDStore.h glass helpers + LCDDesktop.m LCDGlassView/LCDMakeGlass).
// Class/helper names carry the LCSV prefix only so Simple and Ying can
// be loaded in the same host without duplicate-class registration;
// every value is Ying's: single-layer UIGlassEffect Clear (style 1)
// alpha 1, tintColor nil, veil black 0.01, no self-drawn border/rim
// (system glass edge is the one contour), shadow dark 0.35 / light
// 0.10 radius 6 offset y2, continuous corners, host not clipped,
// effect cornerConfiguration radius, UltraThin fallback clipped to
// radius, Reduce Transparency solid body. Popup variant: SystemMaterial
// alpha 0.80 + popup veil colour above the frost. No isInteractive KVC
// anywhere (Ying batch28 device crash); tintColor KVC stays @try.
static inline BOOL LCSVGlassReduceTransparency(void) {
    return UIAccessibilityIsReduceTransparencyEnabled();
}
static inline UIColor *LCSVGlassSolidColor(BOOL dark) {
    return dark
        ? [UIColor colorWithWhite:0.14 alpha:0.96]
        : [UIColor colorWithWhite:0.96 alpha:0.96];
}
static inline UIColor *LCSVPopupVeilColor(BOOL dark) {
    return dark
        ? [UIColor colorWithRed:28.0/255 green:38.0/255 blue:66.0/255 alpha:0.85]
        : [UIColor colorWithRed:235.0/255 green:242.0/255 blue:1.0 alpha:0.75];
}
@interface LCSVGlassView : UIView
@property (nonatomic, strong) UIView *veilView;
@property (nonatomic, strong) UIVisualEffectView *effectView;
@property (nonatomic, assign) BOOL systemGlass;
@property (nonatomic, assign) BOOL lcdPopupFrost;
@property (nonatomic, assign) CGFloat glassRadius;
// Simple detail-drawer top strip: gradient fade mask over the glass.
@property (nonatomic, assign) BOOL lcdGradientFade;
@property (nonatomic, assign) CGRect lcdLayoutBounds;
@property (nonatomic, assign) CGFloat lcdLayoutRadius;
@property (nonatomic, assign) BOOL lcdLayoutValid;
@end
@implementation LCSVGlassView {
    UIVisualEffect *_baseEffect;
    CAGradientLayer *_fadeMask;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.layer.contentsScale = UIScreen.mainScreen.scale;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _veilView = [UIView new];
        _veilView.userInteractionEnabled = NO;
        [self addSubview:_veilView];
        UIVisualEffect *effect = nil;
        {
            Class glassCls = NSClassFromString(@"UIGlassEffect");
            if (glassCls) {
                effect = [glassCls effectWithStyle:1]; // clear, Ying
                @try { [effect setValue:nil forKey:@"tintColor"]; } @catch (NSException *e) {}
                _systemGlass = YES;
            }
        }
        if (!effect)
            effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        _baseEffect = effect;
        _effectView = [[UIVisualEffectView alloc] initWithEffect:effect];
        _effectView.userInteractionEnabled = NO;
        [self addSubview:_effectView];
        [NSNotificationCenter.defaultCenter addObserver:self
            selector:@selector(lcdAccessibilityChanged)
            name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.10;
        self.layer.shadowRadius = 6;
        self.layer.shadowOffset = CGSizeMake(0, 2);
        [self lcdApplyGlassBody];
    }
    return self;
}
- (void)lcdApplyGlassBody {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    BOOL reduce = LCSVGlassReduceTransparency();
    if (self.lcdPopupFrost && !reduce) {
        self.effectView.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
        self.effectView.hidden = NO;
        self.effectView.alpha = 0.80;
        self.veilView.backgroundColor = LCSVPopupVeilColor(dark);
        UIView *firstContent = nil;
        for (UIView *sub in self.subviews)
            if (sub != self.veilView && sub != self.effectView) { firstContent = sub; break; }
        if (firstContent) [self insertSubview:self.veilView belowSubview:firstContent];
        else [self insertSubview:self.veilView aboveSubview:self.effectView];
    } else {
        self.effectView.effect = _baseEffect;
        self.veilView.backgroundColor = reduce
            ? LCSVGlassSolidColor(dark)
            : [UIColor.blackColor colorWithAlphaComponent:0.01];
        self.effectView.hidden = reduce;
        self.effectView.alpha = 1;
        [self insertSubview:self.veilView belowSubview:self.effectView];
    }
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = dark ? 0.35 : 0.10;
    self.layer.shadowRadius = 6;
    self.layer.shadowOffset = CGSizeMake(0, 2);
    self.backgroundColor = UIColor.clearColor;
    self.layer.borderWidth = 0;
    self.layer.borderColor = nil;
    [self setNeedsLayout];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self lcdApplyGlassBody];
}
- (void)lcdAccessibilityChanged { [self lcdApplyGlassBody]; }
- (void)setLcdPopupFrost:(BOOL)v {
    if (_lcdPopupFrost == v) return;
    _lcdPopupFrost = v; self.lcdLayoutValid = NO;
    [self lcdApplyGlassBody]; [self setNeedsLayout];
}
- (void)setLcdGradientFade:(BOOL)v {
    if (_lcdGradientFade == v) return;
    _lcdGradientFade = v; self.lcdLayoutValid = NO; [self setNeedsLayout];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)setGlassRadius:(CGFloat)glassRadius {
    if (fabs(_glassRadius - glassRadius) < 0.01 &&
        fabs(self.layer.cornerRadius - glassRadius) < 0.01) return;
    _glassRadius = glassRadius;
    self.layer.cornerRadius = glassRadius;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat radius = self.glassRadius > 0 ? self.glassRadius : self.layer.cornerRadius;
    if (self.lcdGradientFade) {
        if (!_fadeMask) {
            _fadeMask = [CAGradientLayer layer];
            _fadeMask.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
            _fadeMask.locations = @[@0, @0.55, @1];
        }
        _fadeMask.frame = self.bounds;
        self.layer.mask = _fadeMask;
    } else if (self.layer.mask == _fadeMask) {
        self.layer.mask = nil;
    }
    if (self.lcdLayoutValid &&
        CGRectEqualToRect(self.lcdLayoutBounds, self.bounds) &&
        fabs(self.lcdLayoutRadius - radius) < 0.01)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:radius].CGPath;
    CGRect sealed = self.bounds;
    self.veilView.frame = sealed;
    self.veilView.layer.cornerRadius = radius;
    self.veilView.layer.cornerCurve = kCACornerCurveContinuous;
    self.veilView.clipsToBounds = YES;
    self.effectView.frame = sealed;
    if (self.systemGlass && !(self.lcdPopupFrost && !LCSVGlassReduceTransparency())) {
        {
            Class cfgCls = NSClassFromString(@"UICornerConfiguration");
            Class radCls = NSClassFromString(@"UICornerRadius");
            if (cfgCls && radCls && [cfgCls respondsToSelector:@selector(configurationWithUniformRadius:)]) {
                id rad = [radCls performSelector:@selector(fixedRadius:) withObject:@(radius)];
                id cfg = [cfgCls performSelector:@selector(configurationWithUniformRadius:) withObject:rad];
                @try { [self.effectView setValue:cfg forKey:@"cornerConfiguration"]; } @catch (NSException *e) {}
            }
        }
        self.effectView.clipsToBounds = NO;
        self.effectView.layer.cornerRadius = 0;
    } else {
        self.effectView.clipsToBounds = YES;
        self.effectView.layer.cornerRadius = radius;
        self.effectView.layer.cornerCurve = kCACornerCurveContinuous;
    }
    [CATransaction commit];
    self.lcdLayoutBounds = self.bounds;
    self.lcdLayoutRadius = radius;
    self.lcdLayoutValid = YES;
}
@end
static LCSVGlassView *LCSVMakeGlass(CGFloat radius) {
    LCSVGlassView *glass = [LCSVGlassView new];
    glass.userInteractionEnabled = NO;
    glass.clipsToBounds = NO;
    glass.glassRadius = radius;
    return glass;
}



@interface LCSVPairCell : UITableViewCell
@property(nonatomic,copy) void (^onTap)(LCSVApp *);
@property(nonatomic,copy) void (^onInstall)(LCSVApp *);
- (void)showLeft:(LCSVApp *)left right:(LCSVApp *)right leftAction:(NSString *)la rightAction:(NSString *)ra
    leftEnabled:(BOOL)le rightEnabled:(BOOL)re leftMeta:(NSString *)lm rightMeta:(NSString *)rm
    leftProgress:(NSDictionary *)lp rightProgress:(NSDictionary *)rp;
@end
@implementation LCSVPairCell {
    NSArray *_cards; NSArray *_apps; NSArray *_enabledFlags;
    // Subviews cached at build time: fill: used to walk the
    // view tree with viewWithTag: five times per card.
    NSArray *_icons, *_names, *_metas, *_buttons, *_bars;
    NSArray *_fillState;   // per-card last rendered state
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
    if (!(self = [super initWithStyle:style reuseIdentifier:rid])) return nil;
    self.backgroundColor = UIColor.clearColor; self.selectionStyle = UITableViewCellSelectionStyleNone;
    NSMutableArray *cards = [NSMutableArray new];
    NSMutableArray *icons = [NSMutableArray new], *names = [NSMutableArray new];
    NSMutableArray *metas = [NSMutableArray new], *buttons = [NSMutableArray new];
    NSMutableArray *bars = [NSMutableArray new];
    // Batch397 (user: 应用组60,内容自适应,应用图标根据组
    // 自适应大小,更新下载图标跟版本号对齐): card 60 tall;
    // icon size derives from the card height (height-16,
    // square), text block centred as a whole, install/update
    // icon button centred on the version (meta) line.
    UIStackView *row = [[UIStackView alloc] init]; row.axis = UILayoutConstraintAxisHorizontal; row.spacing = 8; row.distribution = UIStackViewDistributionFillEqually; row.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[[row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],[row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],[row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],[row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-4]]];
    for (NSInteger i = 0; i < 2; i++) {
        UIView *card = [UIView new]; card.backgroundColor = UIColor.systemGroupedBackgroundColor; card.layer.cornerRadius = 18; card.layer.cornerCurve = kCACornerCurveContinuous; card.clipsToBounds = YES; card.tag = i;
        [card addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapCard:)]];
        LCSVIconView *icon = [LCSVIconView new]; icon.tag = 10; icon.contentMode = UIViewContentModeScaleAspectFit; icon.layer.cornerRadius = 11; icon.layer.cornerCurve = kCACornerCurveContinuous; icon.clipsToBounds = YES; icon.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *name = [UILabel new]; name.tag = 11; name.font = [UIFont boldSystemFontOfSize:15]; name.lineBreakMode = NSLineBreakByTruncatingTail; name.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *meta = [UILabel new]; meta.tag = 12; meta.font = [UIFont systemFontOfSize:12]; meta.textColor = UIColor.secondaryLabelColor; meta.lineBreakMode = NSLineBreakByTruncatingTail; meta.translatesAutoresizingMaskIntoConstraints = NO;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem]; button.tag = 14;
        // Batch526: text on a state-coloured pill.
        UIButtonConfiguration *c = UIButtonConfiguration.plainButtonConfiguration; c.buttonSize = UIButtonConfigurationSizeMini; c.contentInsets = NSDirectionalEdgeInsetsMake(3, 10, 3, 10); c.background.cornerRadius = 11; c.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) { NSMutableDictionary *m = [attrs mutableCopy]; m[NSFontAttributeName] = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]; return m; }; button.configuration = c; button.translatesAutoresizingMaskIntoConstraints = NO;
        [button.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [button addTarget:self action:@selector(tapInstall:) forControlEvents:UIControlEventTouchUpInside];
        // Batch421 (user: 应用页一行两个的呢/修改): same thin
        // bottom-edge bar as update rows; pill shows percent.
        UIProgressView *bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        bar.tag = 17; bar.hidden = YES; bar.translatesAutoresizingMaskIntoConstraints = NO;
        bar.trackTintColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.25];
        for (UIView *v in @[icon,name,meta,button,bar]) [card addSubview:v];
        [NSLayoutConstraint activateConstraints:@[
            [bar.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:8],
            [bar.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-8],
            [bar.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
            [bar.heightAnchor constraintEqualToConstant:3]
        ]];
        // Text block (name+version) centred in the card as a
        // whole, so content adapts to the 60pt group height.
        UILayoutGuide *textGuide = [UILayoutGuide new];
        [card addLayoutGuide:textGuide];
        [NSLayoutConstraint activateConstraints:@[
            [card.heightAnchor constraintEqualToConstant:60],
            // Icon adapts to the group: card height minus
            // 8pt top/bottom insets, kept square.
            [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:8],[icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [icon.heightAnchor constraintEqualToAnchor:card.heightAnchor constant:-16],
            [icon.widthAnchor constraintEqualToAnchor:icon.heightAnchor],
            [textGuide.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:8],
            [textGuide.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            // Batch413 (user: 跟版本号同行,不挡上面长标签):
            // the name row runs the full card width above the
            // button; only the version line stops before it.
            [name.leadingAnchor constraintEqualToAnchor:textGuide.leadingAnchor],[name.trailingAnchor constraintLessThanOrEqualToAnchor:card.trailingAnchor constant:-8],[name.topAnchor constraintEqualToAnchor:textGuide.topAnchor],
            [meta.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],[meta.trailingAnchor constraintLessThanOrEqualToAnchor:button.leadingAnchor constant:-6],[meta.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:2],[meta.bottomAnchor constraintEqualToAnchor:textGuide.bottomAnchor],
            // Batch386: 卡片只留图标/标签/版本/安装,安装不在下面,放到后边。
            // Batch413: text button centred exactly on the
            // version line (same row), width from its title.
            [button.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-6],[button.centerYAnchor constraintEqualToAnchor:meta.centerYAnchor],[button.heightAnchor constraintEqualToConstant:22],
        ]];
        [row addArrangedSubview:card]; [cards addObject:card];
        [icons addObject:icon]; [names addObject:name];
        [metas addObject:meta]; [buttons addObject:button];
        [bars addObject:bar];
    }
    _cards = cards; _icons = icons; _names = names;
    _metas = metas; _buttons = buttons; _bars = bars;
    return self;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    // Offscreen/reused cards cancel icon loads at once
    // instead of finishing downloads nobody will see.
    for (LCSVIconView *icon in _icons) [icon cancelLoad];
    _fillState = nil;
    _apps = nil;
}
- (void)fill:(NSInteger)index app:(LCSVApp *)app action:(NSString *)action enabled:(BOOL)enabled meta:(NSString *)metaText progress:(NSDictionary *)progress {
    UIView *card = _cards[index];
    card.hidden = !app; if (!app) return;
    // Identical re-render (progress ticks, rebuilds) is a
    // no-op: no icon reload, no configuration rebuild.
    NSArray *fillState = @[[NSValue valueWithPointer:(__bridge void *)app],
                       action ?: @"", metaText ?: @"",
                       progress ?: NSNull.null];
    if (_fillState.count > (NSUInteger)index &&
        [_fillState[index] isEqualToArray:fillState]) return;
    NSMutableArray *states = _fillState ? _fillState.mutableCopy
                                        : [NSMutableArray new];
    while (states.count <= (NSUInteger)index) [states addObject:@[]];
    states[index] = fillState;
    _fillState = states;
    [(LCSVIconView *)_icons[index] load:app.icon placeholder:@"app"];
    // Batch385: 应用页取消按图标取色渲染,卡片固定普通底色,不随图标变色。
    card.backgroundColor = UIColor.systemGroupedBackgroundColor;   // Batch393: white page, grey card
    UILabel *nameLabel = _names[index];
    if (![nameLabel.text isEqualToString:app.name]) nameLabel.text = app.name;
    UILabel *metaLabel = _metas[index];
    NSString *meta = metaText.length ? metaText : ([app displayVersion] ?: @"");
    if (![metaLabel.text isEqualToString:meta]) metaLabel.text = meta;
    UIButton *b = _buttons[index]; UIButtonConfiguration *c = b.configuration;
    // Batch526: state text (percent in progress) on a
    // state-coloured pill: 安装蓝/更新橙/已安装绿/待重启灰.
    double fraction = progress ? [progress[@"fraction"] doubleValue] : -2;
    c.title = progress
        ? (fraction >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)lround(MIN(1, fraction) * 100)]
                         : (progress[@"stage"] ?: @"处理中"))
        : action;
    c.image = nil;
    UIColor *state = [action isEqualToString:@"更新"] ? UIColor.systemOrangeColor
        : ([action isEqualToString:@"已安装"] ? UIColor.systemGreenColor
        : ([action isEqualToString:@"待重启"] ? UIColor.systemGrayColor : UIColor.systemBlueColor));
    c.background.backgroundColor = state;
    c.baseForegroundColor = UIColor.whiteColor;
    b.configuration = c; b.accessibilityLabel = action; b.hidden = NO;
    // Batch421 (user: 颜色都变了): enabled=NO greys the
    // icon; keep colour, gate the tap instead.
    b.enabled = YES; b.alpha = 1;
    UIProgressView *bar = _bars[index];
    bar.hidden = !progress;
    bar.progressTintColor = state;
    [bar setProgress:(float)MAX(0, MIN(1, fraction)) animated:NO];
}
- (void)showLeft:(LCSVApp *)left right:(LCSVApp *)right leftAction:(NSString *)la rightAction:(NSString *)ra
    leftEnabled:(BOOL)le rightEnabled:(BOOL)re leftMeta:(NSString *)lm rightMeta:(NSString *)rm
    leftProgress:(NSDictionary *)lp rightProgress:(NSDictionary *)rp {
    _apps = @[left ?: NSNull.null, right ?: NSNull.null];
    _enabledFlags = @[@(le && !lp), @(re && !rp)];
    if (_cards.count > 0) [self fill:0 app:left action:la enabled:le meta:lm progress:lp];
    if (_cards.count > 1) [self fill:1 app:right action:ra enabled:re meta:rm progress:rp];
}
- (LCSVApp *)appForView:(UIView *)view {
    NSInteger i = view.tag;
    if (i < 0 || i >= (NSInteger)_apps.count) return nil;
    id a = _apps[i];
    return a == NSNull.null ? nil : a;
}
- (void)tapCard:(UITapGestureRecognizer *)g { LCSVApp *a = [self appForView:g.view]; if (a && self.onTap) self.onTap(a); }
- (void)tapInstall:(UIButton *)b {
    LCSVApp *a = [self appForView:b.superview];
    NSInteger i = b.superview.tag;
    if (a && i >= 0 && i < (NSInteger)_enabledFlags.count &&
        [_enabledFlags[i] boolValue] && self.onInstall) self.onInstall(a);
}
@end

static NSString *LCSVStripMarkdown(NSString *text) {
    if (!text.length) return text ?: @"";
    // Plain text (the common case) skips the regex + line
    // splitting entirely; the pattern is compiled once.
    if (![text containsString:@"**"] && ![text containsString:@"__"] &&
        ![text containsString:@"`"] && ![text containsString:@"["] &&
        ![text containsString:@"\n#"] && ![text containsString:@"\n>"] &&
        ![text containsString:@"\n "] &&
        ![text hasPrefix:@"#"] && ![text hasPrefix:@">"] &&
        ![text hasPrefix:@" "])
        return text;
    NSMutableString *t = [text mutableCopy];
    static NSRegularExpression *link;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        link = [NSRegularExpression regularExpressionWithPattern:@"\\[([^\\]]+)\\]\\([^)]+\\)" options:0 error:nil];
    });
    [link replaceMatchesInString:t options:0 range:NSMakeRange(0,t.length) withTemplate:@"$1"];
    for (NSString *m in @[@"**",@"__",@"`"]) [t replaceOccurrencesOfString:m withString:@"" options:0 range:NSMakeRange(0,t.length)];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *line in [t componentsSeparatedByString:@"\n"]) {
        NSString *l = line;
        while ([l hasPrefix:@"#"] || [l hasPrefix:@">"] || [l hasPrefix:@" "]) l = [l substringFromIndex:1];
        [lines addObject:l];
    }
    return [lines componentsJoinedByString:@"\n"];
}
@interface LCSVBrowser () <UITextFieldDelegate, UIGestureRecognizerDelegate, UIScrollViewDelegate>
@property(nonatomic,strong) UILongPressGestureRecognizer *sourceLongPressRecognizer;
@property(nonatomic,copy) NSString *searchText;
@property(nonatomic,copy) NSArray<NSString *> *sections;
@property(nonatomic,copy) NSArray<NSArray<LCSVApp *> *> *rows;
@property(nonatomic,copy) NSArray<NSString *> *refreshingAddresses;
@property(nonatomic,copy) NSDictionary<NSString *, NSDictionary *> *sourceRows;
@property(nonatomic,copy) NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed;
@property(nonatomic,copy) NSString *footer;
@property(nonatomic) BOOL managing, showsSources, storeUpdateScheduled, dragLanding;
@property(nonatomic) BOOL actionsBusy, scanning;
// Batch424: dirtyWhileHidden -- store/progress changes that
// arrive off-window are applied on return, not dropped.
@property(nonatomic) BOOL dirtyWhileHidden, forceStoreUpdate;
@property(nonatomic,copy) NSString *lastStoreSignature;
@property(nonatomic) NSUInteger refreshGeneration, searchGeneration;
@property(nonatomic,strong) NSSet<NSString *> *disabledCache;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSString *> *nameCache;
@property(nonatomic,copy) NSArray<LCSVApp *> *updateApps;   // badge + update rows, one list
@property(nonatomic,copy) NSString *updateAppsSignature, *renderSignature;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSDictionary *> *trackedProgress;
@property(nonatomic,strong) NSMutableDictionary<NSString *, LCSVApp *> *trackedApps;
@property(nonatomic,strong) UITableViewCell *draggingCell;
@property(nonatomic) NSInteger dragFromIndex, dragTargetIndex;
@property(nonatomic) CGFloat dragStep;
@property(nonatomic,copy) NSArray<LCSVApp *> *allUpdates;   // startable subset of updateApps
@property(nonatomic) BOOL appPage;
@property(nonatomic) BOOL updatesPage;   // 更新页：根页下方直接显示，不跳转
@property(nonatomic,strong) UIView *pageHeader;
@property(nonatomic,strong) UIView *pageSeg, *searchGroup;
@property(nonatomic,strong) CAGradientLayer *searchGradient;
@property(nonatomic,strong) UIButton *headerActionButton;
// Batch399: edit row below the category row (user: 编辑放在
// 分类下面,分类下面左显示提示源数量,后面编辑功能).
@property(nonatomic,strong) UIView *editRow;
@property(nonatomic,strong) UIView *sourceFooterView;
@property(nonatomic,copy) NSString *sourceFooterText;
@property(nonatomic,strong) UILabel *sourceCountLabel;
@property(nonatomic,strong) NSArray<UIButton *> *pageButtons;
@property(nonatomic,strong) NSArray<UILabel *> *pageBadges;
@property(nonatomic,copy) NSString *sourceFilter;   // Batch390: nil=全部应用
@property(nonatomic,strong) UIScrollView *chipScroll;
@property(nonatomic,strong) UIStackView *chipStack;
@property(nonatomic,copy) NSString *chipSignature;
// Batch395: FD-style app category row below the sliding source
// group (user: 应用组下面加应用分类,跟FD一样).
// Batch404 (user: 分类取消滑动功能,取消分类固定,只有应用页
// 显示;分类在应用页显示,前面对齐,最后显示应用数量): the
// category row is NOT in the fixed header and does NOT slide
// sideways -- it is a plain table-header row that only shows
// on the app page and scrolls away with the app list, front
// aligned at the 16pt margin, app count at the end.
@property(nonatomic,copy) NSString *categoryFilter;   // nil=全部
@property(nonatomic,strong) UIView *catRow;
@property(nonatomic,strong) UILabel *catCountLabel;
@property(nonatomic,strong) UIStackView *catStack;
@property(nonatomic,copy) NSString *catSignature;
@property(nonatomic,copy) NSDictionary<NSString *, NSNumber *> *catCounts;
@property(nonatomic,copy) NSString *catCountsSignature;
@property(nonatomic,strong) UITextField *searchField;
@property(nonatomic,copy) NSArray<LCSVApp *> *pairApps;
// Batch424: detail drawer state is weak (views live in the
// drawer hierarchy); detailApp is cleared on dismiss. No
// associated-object strong holds on self / the drawer.
@property(nonatomic,weak) UIViewController *detailVC;
@property(nonatomic,strong) LCSVApp *detailApp;
@property(nonatomic,weak) UIButton *detailInstallButton;
@property(nonatomic,weak) UIScrollView *detailHistoryScroll;
@property(nonatomic,weak) UIStackView *detailHistoryStack;
@property(nonatomic,weak) UILabel *detailHistoryTitle;
// Perf caches: derived snapshots keyed by catalog identity,
// header/footer views reused instead of rebuilt per reload.
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSDictionary *> *preferredCache;
@property(nonatomic,copy) NSDictionary<NSString *, LCSVCatalog *> *catalogSnapshot;
@property(nonatomic,copy) NSArray<LCSVCatalog *> *updateCatalogSnapshot;
@property(nonatomic,copy) NSArray<LCSVCatalog *> *catCatalogSnapshot;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSDictionary *> *metaCache;
@property(nonatomic,copy) NSString *pageButtonsSignature;
@property(nonatomic,strong) UIView *updateHeaderBox;
@property(nonatomic,weak) UILabel *updateHeaderLabel;
@property(nonatomic,weak) UIButton *updateHeaderButton;
@property(nonatomic,strong) UIView *footerBox;
@property(nonatomic,weak) UILabel *footerLabel;
@property(nonatomic,copy) NSString *footerBoxText;
@property(nonatomic) NSUInteger storeUpdateGeneration;
// Detail drawer lazy content: history buttons and
// screenshots are built/loaded on demand, not up front.
@property(nonatomic,copy) NSArray<NSDictionary *> *detailHistoryEntries;
@property(nonatomic) BOOL detailHistoryBuilt;
@property(nonatomic,copy) NSArray<LCSVIconView *> *detailShotViews;
@property(nonatomic,copy) NSArray<NSURL *> *detailShotURLs;
@property(nonatomic,strong) NSMutableIndexSet *detailShotsLoaded;
- (void)lcsv_selectSourceFilter:(NSString *)url;
- (void)lcsv_endDrag;
- (void)lcsv_exitManaging;
- (LCSVCatalog *)lcsv_catalogFor:(NSString *)url;
- (NSArray<LCSVApp *> *)lcsv_preferredAppsForScope:(NSArray<NSString *> *)scope;
- (void)lcsv_loadVisibleShots:(UIScrollView *)shots;
- (NSString *)actionForApp:(LCSVApp *)app update:(BOOL)upd versions:(NSArray *)v;
- (BOOL)enabledForApp:(LCSVApp *)app update:(BOOL)upd versions:(NSArray *)v;
@end

@implementation LCSVBrowser
// Batch424: the independent source-detail / updates page is
// deleted whole; this is always the root page. The address
// argument stays only for the host's existing call site.
- (instancetype)initWithAddress:(NSString *)address {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
}
// Batch389: search capsule gradient (user: 搜索渐变).
// Horizontal gradient fill, stronger at the left (icon
// side) fading to lighter at the right; colours flip with
// light/dark so the field reads on either background.
- (void)lcsv_updateSearchGradient {
    if (!self.searchGroup || !self.searchGradient) return;
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIColor *strong = dark ? [UIColor colorWithWhite:1 alpha:0.17]
                           : [UIColor colorWithWhite:0 alpha:0.10];
    UIColor *light = dark ? [UIColor colorWithWhite:1 alpha:0.07]
                          : [UIColor colorWithWhite:0 alpha:0.04];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.searchGradient.frame = self.searchGroup.bounds;
    self.searchGradient.colors = @[(id)strong.CGColor, (id)light.CGColor];
    self.searchGradient.startPoint = CGPointMake(0, 0.5);
    self.searchGradient.endPoint = CGPointMake(1, 0.5);
    [CATransaction commit];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self lcsv_updateSearchGradient];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self lcsv_updateSearchGradient];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // Batch394: 无用的全部删除干净 -- no UISearchController
    // anywhere (it leaked as a second 搜索 group under the
    // header); the page's own search field is the only search.
    self.navigationItem.searchController = nil;
    self.definesPresentationContext = YES;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;

    // 组标题与组间距全部交给 heightFor 系列按内容算，不再用固定 8pt
    self.tableView.sectionHeaderHeight = 0.01;
    self.tableView.sectionFooterHeight = 0.01;
    self.tableView.estimatedSectionHeaderHeight = 0;   // 已实现 heightFor，禁止系统插值估算
    self.tableView.estimatedSectionFooterHeight = 0;

    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    self.extendedLayoutIncludesOpaqueBars = NO;
    self.tableView.layoutMargins = UIEdgeInsetsMake(0, 16, 0, 16);
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.definesPresentationContext = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    // Batch425: app rows are constant-height now; estimate
    // close to real so scrolling does not jump/shift.
    self.tableView.estimatedRowHeight = 76;
    [self.tableView registerClass:LCSVSourceCell.class forCellReuseIdentifier:@"source"];
    [self.tableView registerClass:LCSVAppCell.class forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:LCSVPairCell.class forCellReuseIdentifier:@"pair"];
    UILongPressGestureRecognizer *sourcePress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(sourceLongPress:)];
    sourcePress.minimumPressDuration = 0.45;
    // Batch480: a finger that starts moving (dragging the
    // reorder handle) must fail the long-press quickly
    // instead of popping the share/rename menu mid-drag.
    sourcePress.allowableMovement = 8;
    sourcePress.delegate = self;
    self.sourceLongPressRecognizer = sourcePress;
    [self.tableView addGestureRecognizer:sourcePress];
    // Batch392: 下面滑动不能换源,只能通过滑动组滑动选着后更换.
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storeChanged:) name:LCSVStoreChanged object:LCSVStore.shared];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(lcsv_exitManaging) name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storeChanged:) name:LCSVAppUpdateChanged object:LCSVAppUpdater.shared];
    // Batch393: 底色统一白底,跟 APP 页一样 (dark adapts).
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.layer.mask = nil;   // Batch394: no fade mask, nothing leaks through
    // Batch424: hide-app UI + filtering deleted; drop any
    // legacy hidden list so nothing stays hidden with no
    // recovery entry.
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"SimpleHiddenApps"];
    self.navigationItem.leftBarButtonItems = nil;
    self.navigationItem.rightBarButtonItems = nil;
}

#pragma mark - 分组外观

/// 组标题 / 组说明按当前字号实算高度。系统的 automaticDimension 对 titleForHeader 不生效，
/// 字号一放大就会被截断，所以这里自己量。
- (CGFloat)lcsv_heightForText:(NSString *)text top:(CGFloat)top bottom:(CGFloat)bottom {
    if (text.length == 0) return 0.01;
    CGFloat inset = self.tableView.layoutMargins.left * 2;   // 与 label 的左右 inset 保持一致
    CGFloat width = MAX(self.tableView.bounds.size.width - inset, 1);
    // Measured heights cached by text/width/insets/content
    // size; the table asks on every layout pass.
    static NSMutableDictionary<NSString *, NSNumber *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    NSString *key = [NSString stringWithFormat:@"%@|%.1f|%.1f|%.1f|%@",
        text, width, top, bottom,
        self.traitCollection.preferredContentSizeCategory ?: @""];
    NSNumber *hit;
    @synchronized (cache) { hit = cache[key]; }
    if (hit) return hit.doubleValue;
    UIFont *font = [UIFont boldSystemFontOfSize:17];
    CGRect box = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                    options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                 attributes:@{NSFontAttributeName: font}
                                    context:nil];
    // boundingRect 给的是字形盒高度，比 UILabel 实际占位略小，直接拿它当行高会把首行字裁掉半边。
    // 这里按 font.lineHeight 取整数行，保证字完整。
    NSInteger lines = MAX(1, (NSInteger)ceil(box.size.height / MAX(font.lineHeight, 1)));
    CGFloat height = ceil(lines * font.lineHeight) + top + bottom;
    @synchronized (cache) {
        if (cache.count > 128) [cache removeAllObjects];
        cache[key] = @(height);
    }
    return height;
}

/// 组标题一律用普通 UIView 自绘：UITableViewHeaderFooterView 在 iOS 26 上自带材质底
/// 和 contentView 默认布局，会在标题左侧压出灰块、把首行字裁掉半边，绕开它最省事。
- (UIView *)lcsv_headerFooterWithText:(NSString *)text top:(CGFloat)top bottom:(CGFloat)bottom strong:(BOOL)strong {
    UIView *box = [UIView new];
    box.backgroundColor = UIColor.systemBackgroundColor;   // Batch393: white page
    box.opaque = NO;

    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentLeft;
    label.font = strong ? [UIFont boldSystemFontOfSize:17] : [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.adjustsFontForContentSizeCategory = YES;
    // 组标题用主文字色（加深），组说明仍用次要色
    label.textColor = strong ? UIColor.labelColor : UIColor.secondaryLabelColor;
    label.text = text;
    label.clipsToBounds = NO;
    [box addSubview:label];

    CGFloat side = self.tableView.layoutMargins.left;   // 与卡片外沿严格对齐
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:side],
        [label.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-side],
        [label.centerYAnchor constraintEqualToAnchor:box.centerYAnchor]
    ]];
    return box;
}

- (UIView *)tableView:(UITableView *)view viewForHeaderInSection:(NSInteger)section {
    // Batch390: 更新全部 inside the update group header
    // (user: 更新全部放到更新组里面), not beside search.
    if (self.updatesPage && section == 0) {
        // Reused across reloads; only text/enabled update.
        if (self.updateHeaderBox) {
            self.updateHeaderLabel.text = self.updateApps.count
                ? [NSString stringWithFormat:@"可更新 · %lu", (unsigned long)self.updateApps.count]
                : @"可更新";
            self.updateHeaderButton.enabled = self.allUpdates.count && !LCSVAppUpdater.shared.busy && !LCSVAppUpdater.shared.signerUnavailable;
            return self.updateHeaderBox;
        }
        UIView *box = [UIView new];
        UILabel *label = [UILabel new];
        // Batch424: header count, badge and rows all read the
        // same updateApps list (incl. 待重启 rows).
        label.text = self.updateApps.count
            ? [NSString stringWithFormat:@"可更新 · %lu", (unsigned long)self.updateApps.count]
            : @"可更新";
        label.font = [UIFont boldSystemFontOfSize:17];
        label.textColor = UIColor.labelColor;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [box addSubview:label];
        UIButton *all = [UIButton buttonWithType:UIButtonTypeSystem];
        [all setTitle:@"更新全部" forState:UIControlStateNormal];
        all.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        [all setTitleColor:UIColor.labelColor forState:UIControlStateNormal];
        all.backgroundColor = UIColor.tertiarySystemFillColor;
        all.layer.cornerRadius = 16;
        all.layer.cornerCurve = kCACornerCurveContinuous;
        all.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
        all.enabled = self.allUpdates.count && !LCSVAppUpdater.shared.busy && !LCSVAppUpdater.shared.signerUnavailable;
        all.alpha = 1;   // Batch421: busy must not grey it out
        all.translatesAutoresizingMaskIntoConstraints = NO;
        [all addTarget:self action:@selector(updateAll) forControlEvents:UIControlEventTouchUpInside];
        [box addSubview:all];
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
            [label.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
            [all.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
            [all.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
            [all.heightAnchor constraintEqualToConstant:32]
        ]];
        self.updateHeaderBox = box;
        self.updateHeaderLabel = label;
        self.updateHeaderButton = all;
        return box;
    }
    return nil;
}

- (UIView *)tableView:(UITableView *)view viewForFooterInSection:(NSInteger)section {
    // Batch493 (user: 调节还是有问题): every source section
    // has identical header/footer geometry and the hint
    // lives in tableFooterView. Position-dependent first/
    // last heights travelled with the section on
    // moveSection -- the last section's footer text ended
    // up between cards, later drags measured stale slots,
    // and cards overlapped/jumped.
    if (self.showsSources) return [UIView new];
    BOOL last = section == [self numberOfSectionsInTableView:view] - 1;
    NSString *text = last ? [self tableView:view titleForFooterInSection:section] : nil;
    if (!text.length) return [UIView new];
    if (self.footerBox && [self.footerBoxText isEqualToString:text])
        return self.footerBox;
    UIView *box = [self lcsv_headerFooterWithText:text top:6 bottom:8 strong:NO];
    self.footerBox = box;
    self.footerBoxText = [text copy];
    for (UIView *sub in box.subviews)
        if ([sub isKindOfClass:UILabel.class]) self.footerLabel = (UILabel *)sub;
    return box;
}

- (CGFloat)tableView:(UITableView *)view heightForHeaderInSection:(NSInteger)section {
    if (self.showsSources) return 0.01;
    if (self.updatesPage && section == 0) return 44;
    return section == 0 ? ((self.appPage || self.updatesPage) ? 4 : 10) : 0.01;
}

- (CGFloat)tableView:(UITableView *)view heightForFooterInSection:(NSInteger)section {
    if (self.showsSources) return 8;
    BOOL last = section == [self numberOfSectionsInTableView:view] - 1;
    NSString *text = last ? [self tableView:view titleForFooterInSection:section] : nil;
    if (text.length) return [self lcsv_heightForText:text top:6 bottom:8];
    return 8;   // 组与组之间的呼吸感（每块胶囊自己还带 4+4）
}


#pragma mark - 源的启用状态

// Batch424: disabled set cached in memory; UserDefaults is
// read once, not on every cell/chip/count lookup.
- (NSSet<NSString *> *)disabledSources {
    if (!self.disabledCache) {
        NSArray *stored = [NSUserDefaults.standardUserDefaults arrayForKey:LCSVDisabledSourcesKey];
        NSMutableSet *set = [NSMutableSet new];
        for (id item in stored) if ([item isKindOfClass:NSString.class]) [set addObject:item];
        self.disabledCache = set;
    }
    return self.disabledCache;
}
- (BOOL)isSourceEnabled:(NSString *)url {
    if (!url.length) return YES;
    return ![self.disabledSources containsObject:url];
}
// Batch424: source names cached too -- Store nameFor writes
// defaults on every call, so rendering must not call it per
// keystroke / per chip rebuild. Invalidated on store change
// and on alias edit.
- (NSString *)nameForSource:(NSString *)url {
    if (!url.length) return @"";
    if (!self.nameCache) self.nameCache = [NSMutableDictionary new];
    NSString *name = self.nameCache[url];
    if (!name) {
        name = [LCSVStore.shared nameFor:url] ?: @"";
        self.nameCache[url] = name;
    }
    return name;
}

- (void)setSourceEnabled:(BOOL)enabled forURL:(NSString *)url {
    if (!url.length) return;
    NSMutableSet *disabled = [self.disabledSources mutableCopy];
    if (enabled) [disabled removeObject:url];
    else [disabled addObject:url];
    self.disabledCache = disabled;
    [NSUserDefaults.standardUserDefaults setObject:disabled.allObjects forKey:LCSVDisabledSourcesKey];
    // Batch424: disabling the selected source falls back to
    // 全部应用 instead of an empty app page with no selection.
    if (!enabled && [self.sourceFilter isEqualToString:url]) self.sourceFilter = nil;
    self.catCountsSignature = nil;
    self.updateAppsSignature = nil;
    self.pageButtonsSignature = nil;
    if (enabled) [LCSVStore.shared load:url refresh:YES];
    else [LCSVStore.shared cancelLoad:url];
    [self rebuild];
}

#pragma mark - 编辑态拖动

- (void)lcsv_setManagingMode:(BOOL)on {
    // Batch398: 长按抖动功能删除 -- edit mode is entered
    // only from the 编辑 button above the source list; no
    // jiggle animation anywhere in source editing.
    if (self.managing == on) return;
    // Batch424: edit mode and search are mutually exclusive.
    if (on && (self.query.length || self.searchText.length)) {
        self.searchGeneration++;
        [NSObject cancelPreviousPerformRequestsWithTarget:self
            selector:@selector(lcsv_searchDebounced:) object:nil];
        self.searchText = nil;
        self.searchField.text = nil;
        [self.searchField resignFirstResponder];
    }
    self.managing = on;
    [self rebuild];
    [self.tableView layoutIfNeeded];
}
/// 退出宿主/离开页面后回来恢复正常页，不停留在编辑态
- (void)lcsv_exitManaging {
    if (!self.managing) return;
    if (self.draggingCell) [self lcsv_endDrag];
    [self lcsv_setManagingMode:NO];
}
- (void)lcsv_beginDragIndex:(NSInteger)from {
    // Batch493: a second grab during the landing animation
    // used to start a new drag whose transforms the first
    // completion then reset/moved under it.
    if (self.draggingCell || self.dragLanding) return;
    NSInteger count = (NSInteger)self.sections.count;
    if (from < 0 || from >= count) return;
    self.tableView.scrollEnabled = NO;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:
                             [NSIndexPath indexPathForRow:0 inSection:from]];
    if (!cell) { self.tableView.scrollEnabled = YES; return; }
    self.draggingCell = cell;
    self.dragFromIndex = from;
    self.dragTargetIndex = from;
    self.dragStep = MAX([self.tableView rectForSection:from].size.height, 1);
    cell.layer.zPosition = 1000;                 // 浮在其它胶囊之上
    cell.layer.shadowColor = UIColor.blackColor.CGColor;
    cell.layer.shadowOpacity = 0.18;
    cell.layer.shadowRadius = 12;
    cell.layer.shadowOffset = CGSizeMake(0, 6);
    // Batch481: no pickup scale -- 1.02 already ate most of
    // the 16pt inter-card gap before the finger even moved.
    cell.transform = CGAffineTransformIdentity;
}
- (void)lcsv_updateDragDy:(CGFloat)dy {
    if (!self.draggingCell) return;
    NSInteger from = self.dragFromIndex;
    NSInteger count = (NSInteger)self.sections.count;
    if (count <= 0) return;
    CGFloat step = MAX(self.dragStep, 1);
    // Clamp to the first/last slot: dragging past the ends
    // only stretched the card over empty space.
    dy = MAX(-from * step, MIN((count - 1 - from) * step, dy));
    // Batch496 (user: 调节还是来回闪): lifted, opaque,
    // shadowed -- the card reads as picked up instead of
    // flashing through the neighbour it crosses.
    self.draggingCell.transform = CGAffineTransformScale(
        CGAffineTransformMakeTranslation(0, dy), 1.02, 1.02);
    // Hysteresis on the target slot: flipping at the
    // half-step line made a finger resting near it slide
    // the neighbour up, back down, up again -- the
    // back-and-forth flash. The target now only moves
    // past 0.65 of a step and only returns below 0.35.
    CGFloat ratio = dy / step;
    NSInteger to = self.dragTargetIndex;
    while (to < count - 1 && ratio > (to - from) + 0.65) to++;
    while (to > 0 && ratio < (to - from) - 0.65) to--;
    to = MAX(0, MIN(count - 1, to));
    if (to == self.dragTargetIndex) return;
    self.dragTargetIndex = to;
    // Batch495 (user: 调节还是来回闪): proportional
    // counter-movement (481) closed the 16pt gap at twice
    // finger speed -- overlap from dy~8, full coincidence
    // at half a step -- so cards visibly stacked and
    // flashed past each other on every drag. Native
    // reorder behaviour instead: neighbours stay put until
    // the dragged card's centre crosses theirs (target
    // index flips), then slide once into the vacated slot
    // with a short animation from their current position.
    // The dragged card rides on top the whole way; no two
    // cards ever share a slot.
    NSArray<NSNumber *> *shifts =
        [self lcsv_dragFinalShiftsFrom:from to:to];
    [UIView animateWithDuration:0.28
        delay:0
        usingSpringWithDamping:0.85
        initialSpringVelocity:0.5
        options:UIViewAnimationOptionBeginFromCurrentState |
                UIViewAnimationOptionAllowUserInteraction
        animations:^{
            for (NSInteger i = 0; i < count; i++) {
                if (i == from) continue;
                UITableViewCell *cell = [self.tableView
                    cellForRowAtIndexPath:
                        [NSIndexPath indexPathForRow:0 inSection:i]];
                if (!cell || cell == self.draggingCell) continue;
                cell.transform = CGAffineTransformMakeTranslation(
                    0, shifts[i].doubleValue);
            }
        } completion:nil];
}
// Exact per-section landing offsets for moving section
// `from` to `to`, from the real section rects (uniform
// source geometry since Batch493). Shared by the live
// neighbour yield and the landing animation so both agree
// to the point.
- (NSArray<NSNumber *> *)lcsv_dragFinalShiftsFrom:(NSInteger)from
                                               to:(NSInteger)to {
    NSInteger count = (NSInteger)self.sections.count;
    NSMutableArray<NSNumber *> *orderIdx = [NSMutableArray new];
    for (NSInteger i = 0; i < count; i++) [orderIdx addObject:@(i)];
    if (to != from && from >= 0 && from < count &&
        to >= 0 && to < count) {
        NSNumber *moving = orderIdx[from];
        [orderIdx removeObjectAtIndex:from];
        [orderIdx insertObject:moving atIndex:to];
    }
    NSMutableArray<NSNumber *> *finalShift =
        [NSMutableArray arrayWithCapacity:count];
    for (NSInteger i = 0; i < count; i++) [finalShift addObject:@0];
    if (!count) return finalShift;
    CGFloat cursor = [self.tableView rectForSection:0].origin.y;
    for (NSInteger pos = 0; pos < count; pos++) {
        NSInteger idx = orderIdx[pos].integerValue;
        CGFloat header = [self tableView:self.tableView
                 heightForHeaderInSection:pos];
        CGFloat footer = [self tableView:self.tableView
                 heightForFooterInSection:pos];
        CGFloat oldHeader = [self tableView:self.tableView
                    heightForHeaderInSection:idx];
        CGFloat oldFooter = [self tableView:self.tableView
                    heightForFooterInSection:idx];
        CGFloat rowH = [self.tableView rectForSection:idx].size.height
            - oldHeader - oldFooter;
        CGFloat oldY = [self.tableView rectForRowAtIndexPath:
            [NSIndexPath indexPathForRow:0 inSection:idx]].origin.y;
        finalShift[idx] = @(cursor + header - oldY);
        cursor += header + rowH + footer;
    }
    return finalShift;
}
- (void)lcsv_endDrag {
    if (!self.draggingCell) { self.tableView.scrollEnabled = YES; return; }
    NSInteger from = self.dragFromIndex;
    NSInteger count = (NSInteger)self.sections.count;
    NSInteger to = MAX(0, MIN(count - 1, self.dragTargetIndex));
    // Scroll stays locked through the landing animation;
    // re-enabling here let a scroll start mid-landing and
    // the whole list flashed against the settling cards.
    UITableViewCell *dragged = self.draggingCell;
    NSArray<NSString *> *dragOrder = self.sections;
    self.draggingCell = nil;
    self.dragLanding = YES;
    // Batch481: land in the target slot first. Neighbours
    // settle to their final shifts in the same animation.
    // Batch491: then move the SECTION natively instead of
    // reloadData. Reload sent every visible cell through
    // prepareForReuse (icon cleared, edit state reset) and
    // reconfigured it at its original slot -- the flash of
    // the original content while reordering. moveSection
    // repositions the existing cells without reconfiguring
    // any of them, so the landed visuals swap identically.
    // Exact landing offsets from the real section rects
    // (uniform source geometry since Batch493).
    NSArray<NSNumber *> *finalShift =
        [self lcsv_dragFinalShiftsFrom:from to:to];
    [UIView animateWithDuration:0.18
        delay:0
        options:UIViewAnimationOptionBeginFromCurrentState |
                UIViewAnimationOptionCurveEaseOut
        animations:^{
            dragged.transform = CGAffineTransformMakeTranslation(
                0, finalShift[from].doubleValue);
            for (NSInteger i = 0; i < count; i++) {
                if (i == from) continue;
                UITableViewCell *cell = [self.tableView
                    cellForRowAtIndexPath:
                        [NSIndexPath indexPathForRow:0 inSection:i]];
                if (!cell || cell == dragged) continue;
                cell.transform = CGAffineTransformMakeTranslation(
                    0, finalShift[i].doubleValue);
            }
        } completion:^(BOOL finished) {
            dragged.layer.zPosition = 0;
            dragged.layer.shadowOpacity = 0;
            self.tableView.scrollEnabled = YES;
            BOOL orderUnchanged =
                [self.sections isEqualToArray:dragOrder];
            BOOL moved = orderUnchanged && to != from &&
                to >= 0 && to < count &&
                from >= 0 && from < (NSInteger)self.sections.count;
            if (!orderUnchanged) self.dirtyWhileHidden = YES;
            if (moved) {
                NSMutableArray *order = self.sections.mutableCopy;
                NSString *url = order[from];
                [order removeObjectAtIndex:from];
                [order insertObject:url atIndex:to];
                self.sections = order;
                [LCSVStore.shared setOrder:order];
            }
            [UIView performWithoutAnimation:^{
                for (NSInteger i = 0; i < count; i++) {
                    UITableViewCell *cell = [self.tableView
                        cellForRowAtIndexPath:
                            [NSIndexPath indexPathForRow:0 inSection:i]];
                    if (cell) cell.transform = CGAffineTransformIdentity;
                }
                dragged.transform = CGAffineTransformIdentity;
                for (UITableViewCell *cell in
                     self.tableView.visibleCells) {
                    cell.transform = CGAffineTransformIdentity;
                    cell.layer.zPosition = 0;
                }
                if (moved) {
                    [self.tableView beginUpdates];
                    [self.tableView moveSection:from toSection:to];
                    [self.tableView endUpdates];
                    // Handle tags carry the section index.
                    for (NSInteger i = 0; i < count; i++) {
                        UITableViewCell *cell = [self.tableView
                            cellForRowAtIndexPath:
                                [NSIndexPath indexPathForRow:0 inSection:i]];
                        if ([cell isKindOfClass:LCSVSourceCell.class])
                            ((LCSVSourceCell *)cell).handleView.tag = i;
                    }
                    // Batch494: sliding-group order only.
                    // buildPageHeader here also rewrote
                    // contentInset.top, re-fronted the header
                    // and (with layoutIfNeeded) re-ran layout
                    // in the landing frame -- with automatic
                    // row heights that frame could jump/flash.
                    // Chips are reused and only moved now, so
                    // the group follows the new order in the
                    // same frame without a placeholder flash.
                    [self lcsv_rebuildChips];
                }
            }];
            self.dragLanding = NO;
            // Batch495: a pure reorder is already fully
            // applied above (moveSection + chips). The store
            // signature embeds address order, so the dirty
            // flag it raised would still walk applyStoreChanges
            // into rebuild -> buildPageHeader in the landing
            // frame -- the post-landing flash. Absorb the
            // order-only signature here; a dirty flag from
            // anything else still applies normally.
            if (moved && self.dirtyWhileHidden) {
                self.lastStoreSignature =
                    [self lcsv_storeSignature];
                self.dirtyWhileHidden = NO;
            }
            if (self.dirtyWhileHidden)
                [self applyStoreChanges];
        }];
}
- (void)dragHandle:(UIPanGestureRecognizer *)gesture {
    if (!self.managing || !self.showsSources ||
        self.dragLanding) return;
    NSInteger from = gesture.view.tag;               // tag 存的是「源在 sections 里的下标」
    if (gesture.state == UIGestureRecognizerStateBegan)
        [self lcsv_beginDragIndex:from];
    else if (gesture.state == UIGestureRecognizerStateChanged)
        [self lcsv_updateDragDy:[gesture translationInView:self.tableView].y];
    else if (gesture.state == UIGestureRecognizerStateEnded ||
             gesture.state == UIGestureRecognizerStateCancelled ||
             gesture.state == UIGestureRecognizerStateFailed)
        [self lcsv_endDrag];
}
/// Batch480: in edit mode the reorder handle owns its
/// touches. The table-wide long-press must not even receive
/// touches while managing (it kept winning over the handle
/// pan and popping the menu), nor touches that land on a
/// handle outside edit mode.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
       shouldReceiveTouch:(UITouch *)touch {
    if (gesture == self.sourceLongPressRecognizer) {
        if (self.managing) return NO;
        for (UIView *view = touch.view; view; view = view.superview) {
            if ([view isKindOfClass:LCSVSourceCell.class]) {
                LCSVSourceCell *cell = (LCSVSourceCell *)view;
                if (touch.view == cell.handleView ||
                    [touch.view isDescendantOfView:cell.handleView])
                    return NO;
                break;
            }
        }
    }
    return YES;
}
/// Batch398 (user: 长按源链接跳出菜单,分享源链接,自定义
/// 名称;之前的长按抖动功能删除): long-press a source only
/// pops this menu -- it never enters edit/jiggle/drag.
- (void)sourceLongPress:(UILongPressGestureRecognizer *)gesture {
    if (self.managing) return;   // Batch480: edit mode = drag only
    if (!self.showsSources || gesture.state != UIGestureRecognizerStateBegan) return;
    CGPoint location = [gesture locationInView:self.tableView];
    NSIndexPath *path = [self.tableView indexPathForRowAtPoint:location];
    if (!path || path.section < 0 || path.section >= (NSInteger)self.sections.count) return;
    NSString *url = self.sections[path.section];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
    // Batch418: built-in source shows only its label here --
    // no URL; 分享/自定义名称 stay.
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:[self nameForSource:url]
                                                                  message:[LCSVStore isBuiltinAddress:url] ? nil : url
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    __weak LCSVBrowser *weakSelf = self;
    [menu addAction:[UIAlertAction actionWithTitle:@"分享源链接" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        LCSVBrowser *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSURL *link = [NSURL URLWithString:url];
        NSArray *items = link ? @[link] : @[url];
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
        share.popoverPresentationController.sourceView = cell ?: strongSelf.view;
        share.popoverPresentationController.sourceRect = cell ? cell.bounds : strongSelf.view.bounds;
        [strongSelf presentViewController:share animated:YES completion:nil];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"自定义名称" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf editAlias:url];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView = cell ?: self.view;
    menu.popoverPresentationController.sourceRect = cell ? cell.bounds : self.view.bounds;
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // A scheduled store update off-window only marks dirty;
    // it is applied once on return, not run hidden.
    if (self.storeUpdateScheduled) {
        self.storeUpdateGeneration++;
        self.storeUpdateScheduled = NO;
        self.dirtyWhileHidden = YES;
    }
    [self lcsv_exitManaging];   // 先退编辑态（rebuild 会重挂页眉），再移除页眉（搜索组在页眉内）
    [self.pageHeader removeFromSuperview];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Batch383: root has NO navigation group of its own.
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    self.disabledCache = nil;   // re-read once per appearance
    // Batch427 (user: 每次进入源都要刷新,每次进入都卡): entry
    // no longer rescans installed apps or rebuilds the whole
    // page. The cached page shows as-is; a scan runs only when
    // an install/uninstall marked it dirty (or first entry),
    // and its result rebuilds only if something actually moved.
    [LCSVStore.shared refreshInstalledAppsIfNeeded];
    // Batch424: viewWillDisappear removed the fixed header;
    // rebuild/reattach it on return instead of losing it, and
    // apply anything that changed while hidden. Batch427: one
    // header build, not two (apply->rebuild already builds it).
    // Batch548 (user: 进度条也没了): progress ticks while the
    // install had jumped to the App page only marked dirty;
    // on return applyStoreChanges could signature-skip the
    // rebuild (installed/catalogs unchanged mid-install), so
    // the row never reconfigured and the progress bar stayed
    // gone. Busy updater = always rebuild on return.
    if (LCSVAppUpdater.shared.busy) self.forceStoreUpdate = YES;
    if (self.dirtyWhileHidden || !self.sections.count ||
        self.forceStoreUpdate)
        [self applyStoreChanges];
    else [self buildPageHeader];
}
- (void)becameActive:(NSNotification *)note {
    if (!self.viewIfLoaded.window || self.navigationController.topViewController != self) {
        self.dirtyWhileHidden = YES;
        return;
    }
    [LCSVStore.shared refreshInstalledApps];
    [self applyStoreChanges];
}
- (LCSVCatalog *)lcsv_catalogFor:(NSString *)url {
    if (self.catalogSnapshot) return self.catalogSnapshot[url];
    return [LCSVStore.shared catalogFor:url];
}
- (NSArray *)allCandidateApps {
    NSMutableArray *allApps = [NSMutableArray new];
    for (NSString *url in LCSVStore.shared.addresses) {
        if (![self isSourceEnabled:url]) continue;   // 停用的源不参与更新检查
        LCSVCatalog *c = [self lcsv_catalogFor:url];
        for (LCSVApp *app in c.apps) if (app.bundleID.length) [allApps addObject:app];
    }
    return allApps;
}
// Preferred (deduped) apps for a source scope, cached by the
// exact catalog objects + enabled flags. Rebuild used to
// flatten every source and re-dedupe on every keystroke /
// notification; now that pipeline runs once per real change
// and search/category filtering reuses the snapshot. The
// catalogs are retained in the entry, so identity comparison
// can never be fooled by a reused pointer.
- (NSArray<LCSVApp *> *)lcsv_preferredAppsForScope:(NSArray<NSString *> *)scope {
    if (!self.preferredCache) self.preferredCache = [NSMutableDictionary new];
    NSString *key = [scope componentsJoinedByString:@"\n"];
    NSMutableArray *catalogs = [NSMutableArray arrayWithCapacity:scope.count];
    NSMutableArray *enabled = [NSMutableArray arrayWithCapacity:scope.count];
    for (NSString *url in scope) {
        [catalogs addObject:[self lcsv_catalogFor:url] ?: NSNull.null];
        [enabled addObject:@([self isSourceEnabled:url])];
    }
    NSDictionary *hit = self.preferredCache[key];
    if (hit && [hit[@"enabled"] isEqualToArray:enabled]) {
        NSArray *known = hit[@"catalogs"];
        BOOL same = known.count == catalogs.count;
        for (NSUInteger i = 0; same && i < catalogs.count; i++)
            if (known[i] != catalogs[i]) same = NO;
        if (same) return hit[@"apps"];
    }
    NSMutableArray *scopeApps = [NSMutableArray new];
    for (NSUInteger i = 0; i < scope.count; i++) {
        if (![enabled[i] boolValue]) continue;
        LCSVCatalog *catalog = catalogs[i] == NSNull.null ? nil : catalogs[i];
        [scopeApps addObjectsFromArray:catalog.apps ?: @[]];
    }
    NSArray *apps = LCSVPreferredApps(scopeApps);
    if (self.preferredCache.count > 8) [self.preferredCache removeAllObjects];
    self.preferredCache[key] = @{@"catalogs": catalogs,
                                 @"enabled": enabled, @"apps": apps};
    return apps;
}
- (void)updateHeaderButtons {
    if (!self.headerActionButton) return;
    // Batch399 (user: 编辑放在分类下面,不是再滑动后后面啊;
    // 分类下面左显示提示源数量,后面编辑功能): the edit row
    // sits BELOW the category row -- source count on the
    // left, 编辑/完成 on the right. Only on the source-list
    // page, not app/update; the sliding group above always
    // runs full width now.
    BOOL sourceList = !self.appPage && !self.updatesPage && !self.query.length;
    BOOL showAction = sourceList || self.managing;
    // Batch404 (user: 分类只有应用页显示): the category row
    // only exists on the app page; source list keeps the
    // count/edit row, updates page keeps neither.
    BOOL appList = self.appPage && !self.updatesPage;
    // Batch401 (user: 数量跟编辑不在上面固定组): the count/
    // edit row is NOT in the fixed header any more; it rides
    // as the table header so it scrolls away with the source
    // list instead of overlapping the first card.
    // Batch404 (user: 取消分类固定): same for the category
    // row -- table header on the app page, scrolls away
    // with the apps, never fixed under the sliding group.
    if (showAction) {
        // Batch406 (user: 源数量显示改为源 · x 个).
        NSString *countText = [NSString stringWithFormat:@"源 · %lu 个",
            (unsigned long)LCSVStore.shared.addresses.count];
        if (![self.sourceCountLabel.text isEqualToString:countText])
            self.sourceCountLabel.text = countText;
        // Batch403 (user: 编辑用图标显示): icon only, no text.
        // Batch404 (user: 源链接上面编辑图标换): square.and.
        // pencil swapped for slider.horizontal.3 (same edit
        // glyph as the APP page's 编辑分类); check while
        // managing stays.
        [self.headerActionButton setTitle:nil forState:UIControlStateNormal];
        [self.headerActionButton setImage:[UIImage systemImageNamed:self.managing ? @"checkmark" : @"slider.horizontal.3"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]]
            forState:UIControlStateNormal];
        self.headerActionButton.tintColor = UIColor.labelColor;
        self.headerActionButton.accessibilityLabel = self.managing ? @"完成编辑源" : @"编辑源";
        self.headerActionButton.enabled = YES;
        self.headerActionButton.alpha = 1;
        if (self.tableView.tableHeaderView != self.editRow) {
            CGFloat w = self.tableView.bounds.size.width;
            self.editRow.frame = CGRectMake(0, 0, w, 44);   // Batch493: +10 former first-section header
            self.tableView.tableHeaderView = self.editRow;
        }
    } else if (appList && self.catRow) {
        // Batch404 (user: 最后显示应用数量): count of the
        // apps currently listed (category/search applied),
        // at the end of the category row.
        // Batch413 (user: 数量提示改成 xxxx · app, x是数量).
        NSString *catText = [NSString stringWithFormat:@"%lu · app",
            (unsigned long)self.pairApps.count];
        if (![self.catCountLabel.text isEqualToString:catText])
            self.catCountLabel.text = catText;
        if (self.tableView.tableHeaderView != self.catRow) {
            CGFloat w = self.tableView.bounds.size.width;
            self.catRow.frame = CGRectMake(0, 0, w, 34);
            self.tableView.tableHeaderView = self.catRow;
        }
    } else if (self.tableView.tableHeaderView == self.editRow ||
               self.tableView.tableHeaderView == self.catRow) {
        self.tableView.tableHeaderView = nil;
    }
}
- (void)headerActionTap { [self manage]; }
// Batch424: nil-safe per-app lookups in one place. bundleID
// may be nil (detail used to crash on it); progress is keyed
// bundleID ?: name by the updater.
- (NSArray *)installedForApp:(LCSVApp *)app {
    if (!app.bundleID.length) return nil;
    return self.installed[app.bundleID];
}
- (NSString *)progressKeyForApp:(LCSVApp *)app {
    return app.bundleID.length ? app.bundleID : (app.name.length ? app.name : nil);
}
- (NSDictionary *)progressForApp:(LCSVApp *)app {
    NSString *key = [self progressKeyForApp:app];
    return key ? [LCSVAppUpdater.shared progressForBundleID:key] : nil;
}
- (NSString *)failureForApp:(LCSVApp *)app {
    NSString *key = [self progressKeyForApp:app];
    return key ? [LCSVAppUpdater.shared failureForBundleID:key] : nil;
}
// HasUpdate is computed once per row by the caller and
// shared by action/enabled/meta (was: 3-4x per cell).
- (NSString *)actionForApp:(LCSVApp *)app update:(BOOL)upd versions:(NSArray *)v {
    if (!app) return @"";
    if (upd && ![LCSVAppUpdater.shared canPrepareUpdate:app]) return @"待重启";
    return upd ? @"更新" : (v.count ? @"已安装" : @"安装");
}
- (BOOL)enabledForApp:(LCSVApp *)app update:(BOOL)upd versions:(NSArray *)v {
    if (!app) return NO;
    // Batch421: background work no longer disables the whole
    // page; tapping another 更新 queues it.
    return app.download && !self.scanning &&
        !(upd && LCSVAppUpdater.shared.signerUnavailable) &&
        !(upd && ![LCSVAppUpdater.shared canPrepareUpdate:app]) && (upd || !v.count);
}
- (NSString *)actionForApp:(LCSVApp *)app {
    NSArray *v = [self installedForApp:app];
    return [self actionForApp:app update:LCSVHasUpdate(app, v) versions:v];
}
- (BOOL)enabledForApp:(LCSVApp *)app {
    NSArray *v = [self installedForApp:app];
    return [self enabledForApp:app update:LCSVHasUpdate(app, v) versions:v];
}
- (NSString *)metaForApp:(LCSVApp *)app {
    if (!app) return nil;
    NSDictionary *prog = [self progressForApp:app];
    if (prog) {
        double f = [prog[@"fraction"] doubleValue];
        return f >= 0 ? [NSString stringWithFormat:@"%@中 %ld%%", prog[@"stage"] ?: @"",
                             (long)lround(MIN(1, f) * 100)]
                      : [NSString stringWithFormat:@"%@中…", prog[@"stage"] ?: @""];
    }
    NSString *failure = [self failureForApp:app];
    if (failure.length) return failure;
    NSArray *v = [self installedForApp:app];
    if (!v.count) return nil;
    // Joined installed-version label cached per bundle,
    // validated by the versions array identity (retained in
    // the entry so the pointer cannot be reused).
    if (!self.metaCache) self.metaCache = [NSMutableDictionary new];
    NSDictionary *hit = app.bundleID.length ? self.metaCache[app.bundleID] : nil;
    if (hit[@"versions"] == v) return hit[@"text"] == NSNull.null ? nil : hit[@"text"];
    NSMutableOrderedSet *labels = [NSMutableOrderedSet new];
    for (LCSVInstalledVersion *ver in v) { NSString *l = [ver displayVersion]; if (l.length) [labels addObject:l]; }
    NSString *text = labels.count ? [labels.array componentsJoinedByString:@"、"] : nil;
    if (app.bundleID.length) {
        if (self.metaCache.count > 4096) [self.metaCache removeAllObjects];
        self.metaCache[app.bundleID] = @{@"versions": v, @"text": text ?: NSNull.null};
    }
    return text;
}
- (void)trackApps:(NSArray<LCSVApp *> *)apps {
    if (!self.trackedApps) self.trackedApps = [NSMutableDictionary new];
    if (!self.trackedProgress) self.trackedProgress = [NSMutableDictionary new];
    for (LCSVApp *app in apps) {
        NSString *key = [self progressKeyForApp:app];
        if (key) self.trackedApps[key] = app;
    }
}
- (void)updateAll {
    // Batch424 (user rule: 点更新全部后后台自动装): no
    // confirmation alert -- tap starts the background queue.
    if (!self.allUpdates.count) return;
    [self trackApps:self.allUpdates];
    [LCSVAppUpdater.shared start:self.allUpdates];
}
- (void)editAlias:(NSString *)url {
    if (!url.length || self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"自定义名称" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = [LCSVStore.shared aliasFor:url];
        field.placeholder = [self nameForSource:url];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak LCSVBrowser *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [LCSVStore.shared setAlias:alert.textFields.firstObject.text for:url];
        [weakSelf.nameCache removeObjectForKey:url];
        weakSelf.chipSignature = nil;
        weakSelf.pageButtonsSignature = nil;
        [weakSelf rebuild];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)manage {
    CGPoint offset = self.tableView.contentOffset;
    [self lcsv_setManagingMode:!self.managing];
    self.tableView.contentOffset = offset;
}
- (void)refresh {
    if (self.refreshingAddresses) return;
    LCSVStore *store = LCSVStore.shared;
    NSMutableArray *urls = [NSMutableArray new];
    for (NSString *url in store.addresses)
        if ([self isSourceEnabled:url]) [urls addObject:url];   // 停用的源不请求
    // Batch424: every path ends the spinner -- no sources /
    // all disabled used to leave it spinning forever because
    // refreshingAddresses waited on loads never started.
    if (!urls.count) {
        [self.refreshControl endRefreshing];
        [self rebuild];
        return;
    }
    self.refreshingAddresses = urls;
    NSUInteger generation = ++self.refreshGeneration;
    [store refreshInstalledApps];
    for (NSString *url in urls) [store load:url refresh:YES];
    // Failsafe: if a load never reports back, stop waiting.
    __weak LCSVBrowser *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        LCSVBrowser *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf.refreshGeneration ||
            !strongSelf.refreshingAddresses) return;
        strongSelf.refreshingAddresses = nil;
        [strongSelf.refreshControl endRefreshing];
        [strongSelf rebuild];
    });
}
// Batch424: debounced search -- typing no longer rebuilds
// (and rescans every source) per keystroke; the last edit
// within ~200ms wins, stale generations are dropped.
- (void)simpleSearchChanged:(UITextField *)field {
    self.searchText = field.text;
    if (self.managing) self.managing = NO;   // edit/search mutex
    NSUInteger generation = ++self.searchGeneration;
    [NSObject cancelPreviousPerformRequestsWithTarget:self
        selector:@selector(lcsv_searchDebounced:) object:nil];
    [self performSelector:@selector(lcsv_searchDebounced:)
               withObject:@(generation) afterDelay:0.2];
}
- (void)lcsv_searchDebounced:(NSNumber *)generation {
    if (generation.unsignedIntegerValue != self.searchGeneration) return;
    [self rebuild];
}
- (void)lcsv_cancelPendingSearch {
    self.searchGeneration++;
    [NSObject cancelPreviousPerformRequestsWithTarget:self
        selector:@selector(lcsv_searchDebounced:) object:nil];
}
- (NSString *)query {
    return [self.searchText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}
- (void)storeChanged:(NSNotification *)note {
    // Batch491: never rebuild under a reorder drag/landing;
    // reloadData there flashes the original slots. Applied
    // once the drag has landed (lcsv_endDrag).
    if (self.draggingCell || self.dragLanding) {
        self.dirtyWhileHidden = YES;
        return;
    }
    // Batch424 (download flash): updater notifications are
    // mostly progress ticks. A tick only reconfigures the
    // visible row/card(s) for the progressing app(s) and the
    // detail button -- no reloadData, no header rebuild, no
    // full-source scan. Structural changes (job finished,
    // busy flipped, failure) go through the normal rebuild.
    if ([note.name isEqualToString:LCSVAppUpdateChanged] &&
        [self lcsv_applyProgressTick]) return;
    // Updater structural change (finished/failed/status): the
    // store signature may be unchanged, so force the rebuild.
    if ([note.name isEqualToString:LCSVAppUpdateChanged]) {
        self.forceStoreUpdate = YES;
        // A finished/failed update may have suppressed a
        // claim; the cached update list must be recomputed
        // against the fresh installed snapshot in rebuild.
        self.updateAppsSignature = nil;
        self.updateCatalogSnapshot = nil;
    }
    [self scheduleStoreUpdate];
}
// Returns YES when the notification was a pure progress tick
// and has been fully applied in place.
- (BOOL)lcsv_applyProgressTick {
    if (!self.viewIfLoaded.window || self.navigationController.topViewController != self) {
        self.dirtyWhileHidden = YES;
        return YES;   // applied on return via applyStoreChanges
    }
    LCSVAppUpdater *updater = LCSVAppUpdater.shared;
    BOOL busy = updater.busy;
    // Candidate apps: tracked jobs + visible rows + detail.
    NSMutableDictionary<NSString *, LCSVApp *> *candidates =
        [NSMutableDictionary dictionaryWithDictionary:self.trackedApps ?: @{}];
    NSMutableDictionary<NSString *, NSIndexPath *> *rowForKey = [NSMutableDictionary new];
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        NSArray<LCSVApp *> *apps = [self lcsv_appsAtIndexPath:path];
        for (LCSVApp *app in apps) {
            NSString *key = [self progressKeyForApp:app];
            if (!key) continue;
            candidates[key] = app;
            rowForKey[key] = path;
        }
    }
    if (self.detailApp) {
        NSString *key = [self progressKeyForApp:self.detailApp];
        if (key) candidates[key] = self.detailApp;
    }
    if (!self.trackedProgress) self.trackedProgress = [NSMutableDictionary new];
    NSMutableSet<NSIndexPath *> *changedRows = [NSMutableSet new];
    BOOL structural = (busy != self.actionsBusy);
    for (NSString *key in candidates) {
        NSDictionary *now = [updater progressForBundleID:key];
        NSDictionary *was = self.trackedProgress[key];
        if (!now && was) structural = YES;          // job ended
        if (now && !was && self.actionsBusy) {
            // Another job joined mid-flight: its row only.
            if (rowForKey[key]) [changedRows addObject:rowForKey[key]];
        } else if (now && was && ![now isEqualToDictionary:was]) {
            if (rowForKey[key]) [changedRows addObject:rowForKey[key]];
        }
        if (now) self.trackedProgress[key] = now;
        else [self.trackedProgress removeObjectForKey:key];
    }
    if (structural) return NO;
    if (changedRows.count) {
        [UIView performWithoutAnimation:^{
            [self.tableView reconfigureRowsAtIndexPaths:changedRows.allObjects];
        }];
    }
    [self refreshDetailButton];
    return YES;
}
- (NSArray<LCSVApp *> *)lcsv_appsAtIndexPath:(NSIndexPath *)path {
    if (self.showsSources || path.section != 0 || path.row < 0) return @[];
    if (self.appPage) {
        NSMutableArray *apps = [NSMutableArray new];
        NSUInteger i = (NSUInteger)path.row * 2;
        if (i < self.pairApps.count) [apps addObject:self.pairApps[i]];
        if (i + 1 < self.pairApps.count) [apps addObject:self.pairApps[i + 1]];
        return apps;
    }
    NSArray<LCSVApp *> *apps = self.rows.firstObject;
    return path.row < (NSInteger)apps.count ? @[apps[path.row]] : @[];
}
- (void)scheduleStoreUpdate {
    if (self.storeUpdateScheduled) return;
    self.storeUpdateScheduled = YES;
    // Interleaved store + updater notifications (each source
    // finishing during a refresh) coalesce into one rebuild
    // per ~80ms window instead of one per notification.
    NSUInteger generation = ++self.storeUpdateGeneration;
    dispatch_time_t when = dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)((self.tableView.hasUncommittedUpdates ? 0.1 : 0.08) * NSEC_PER_SEC));
    __weak LCSVBrowser *weakSelf = self;
    dispatch_after(when, dispatch_get_main_queue(), ^{
        LCSVBrowser *self = weakSelf;
        if (!self || generation != self.storeUpdateGeneration) return;
        self.storeUpdateScheduled = NO;
        if (!self.viewIfLoaded.window || self.navigationController.topViewController != self) {
            self.dirtyWhileHidden = YES;   // Batch424: not dropped
            return;
        }
        if (self.tableView.hasUncommittedUpdates) [self scheduleStoreUpdate];
        else [self applyStoreChanges];
    });
}
- (NSString *)lcsv_storeSignature {
    LCSVStore *store = LCSVStore.shared;
    NSDictionary *snapshot = store.stateSnapshot;
    NSDictionary *catalogs = snapshot[@"catalogs"];
    NSDictionary *errors = snapshot[@"errors"];
    NSDictionary *aliases = snapshot[@"aliases"];
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%p|", store.installed];
    for (NSString *url in store.addresses) {
        LCSVCatalog *catalog = catalogs[url];
        [sig appendFormat:@"%@:%p:%lu:%d:%@:%@;", url, catalog,
            (unsigned long)catalog.apps.count, [self isSourceEnabled:url],
            errors[url] ?: @"", aliases[url] ?: catalog.name ?: @""];
    }
    return sig;
}
- (void)applyStoreChanges {
    self.dirtyWhileHidden = NO;
    // Batch427: nothing actually moved (unchanged installed
    // scan, same catalogs re-announced, scan start/finish) --
    // skip the full rebuild and the all-source update
    // recompute that made every entry lag. Only the scanning
    // flag is synced so buttons do not stay disabled.
    NSString *storeSig = [self lcsv_storeSignature];
    if (!self.forceStoreUpdate && !self.refreshingAddresses &&
        !LCSVAppUpdater.shared.busy &&
        self.sections.count &&
        [storeSig isEqualToString:self.lastStoreSignature]) {
        self.scanning = LCSVStore.shared.scanningInstalled;
        return;
    }
    self.forceStoreUpdate = NO;
    self.lastStoreSignature = storeSig;
    // Batch424: catalogs may have changed under the same
    // pointer/count -- cached names, category counts and the
    // update list are invalidated here, once per real store
    // change, instead of going stale.
    [self.nameCache removeAllObjects];
    self.pageButtonsSignature = nil;
    self.catCountsSignature = nil;
    self.catCatalogSnapshot = nil;
    self.updateAppsSignature = nil;
    self.updateCatalogSnapshot = nil;
    if (self.refreshingAddresses) {
        LCSVStore *store = LCSVStore.shared;
        if (store.isScanningInstalled) { self.dirtyWhileHidden = YES; return; }
        NSArray *subscribed = store.addresses;
        for (NSString *url in self.refreshingAddresses) {
            if ([subscribed containsObject:url] && [store isLoading:url]) {
                self.dirtyWhileHidden = YES;
                return;
            }
        }
        self.refreshingAddresses = nil;
        self.refreshGeneration++;   // cancel the failsafe
    }
    [self rebuild];
    if (!self.refreshingAddresses && self.refreshControl.isRefreshing)
        [self.refreshControl endRefreshing];
}

- (void)pageTap:(UIButton *)sender {
    // Batch400 (user: 把滑动组的全部删除,在搜索组的源组,
    // 点一下源组,点一下全部): the house 全部 in front of
    // the sliding group is deleted; the source button in
    // the search row toggles -- on the source list a tap
    // goes to 全部应用, on 全部应用 (or a single source /
    // updates) a tap goes back to the source list.
    [self lcsv_cancelPendingSearch];
    if (sender.tag == 0 && !self.appPage && !self.updatesPage) {
        [self lcsv_selectSourceFilter:nil];
        return;
    }
    self.appPage = NO;
    self.updatesPage = sender.tag == 2;
    self.managing = NO;
    [self rebuild];
    [self.tableView setContentOffset:CGPointMake(0,-self.tableView.adjustedContentInset.top) animated:NO];
}
- (NSArray<NSString *> *)lcsv_chipSources {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *url in LCSVStore.shared.addresses)
        if ([self isSourceEnabled:url]) [out addObject:url];
    return out;
}
- (void)lcsv_selectSourceFilter:(NSString *)url {
    [self lcsv_cancelPendingSearch];
    self.sourceFilter = url;
    self.appPage = YES;
    self.updatesPage = NO;
    self.managing = NO;
    [self rebuild];
    [self.tableView setContentOffset:CGPointMake(0,-self.tableView.adjustedContentInset.top) animated:NO];
}
- (void)lcsv_chipTap:(UIButton *)sender {
    NSArray *sources = [self lcsv_chipSources];
    if (sender.tag >= 0 && sender.tag < (NSInteger)sources.count)
        [self lcsv_selectSourceFilter:sources[sender.tag]];
}
// Batch395: category counts for the current source scope
// (selected source, or all enabled). Cached on catalog identity
// so rebuild-per-keystroke does not rescan a 10k-app source;
// each app's category itself is cached in LCSVApp.
- (NSDictionary<NSString *, NSNumber *> *)lcsv_categoryCounts {
    LCSVStore *store = LCSVStore.shared;
    NSArray *scope = (self.sourceFilter && [self isSourceEnabled:self.sourceFilter])
        ? @[self.sourceFilter] : (self.sourceFilter ? @[] : store.addresses);
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%@|", self.sourceFilter ?: @""];
    NSMutableArray *catalogs = [NSMutableArray arrayWithCapacity:scope.count];
    for (NSString *url in scope) {
        LCSVCatalog *catalog = [self lcsv_catalogFor:url];
        [catalogs addObject:catalog ?: NSNull.null];
        [sig appendFormat:@"%@:%lu:%d;", url,
            (unsigned long)catalog.apps.count, [self isSourceEnabled:url]];
    }
    BOOL sameCatalogs = self.catCatalogSnapshot.count == catalogs.count;
    for (NSUInteger i = 0; sameCatalogs && i < catalogs.count; i++)
        if (self.catCatalogSnapshot[i] != catalogs[i]) sameCatalogs = NO;
    if (sameCatalogs && [sig isEqualToString:self.catCountsSignature] && self.catCounts)
        return self.catCounts;
    self.catCatalogSnapshot = catalogs;
    NSMutableDictionary *counts = [NSMutableDictionary new];
    // Batch419: counts match the deduped app page (one latest
    // record per app, author source only when present).
    for (LCSVApp *app in [self lcsv_preferredAppsForScope:scope]) {
        NSString *cat = app.resolvedCategory ?: @"工具";
        counts[cat] = @([counts[cat] unsignedIntegerValue] + 1);
    }
    self.catCountsSignature = sig;
    self.catCounts = counts;
    return counts;
}
- (void)lcsv_categoryTap:(UIButton *)sender {
    [self lcsv_cancelPendingSearch];
    NSString *cat = sender.accessibilityIdentifier;
    self.categoryFilter = cat.length ? cat : nil;
    self.appPage = YES;
    self.updatesPage = NO;
    self.managing = NO;
    [self rebuild];
    [self.tableView setContentOffset:CGPointMake(0,-self.tableView.adjustedContentInset.top) animated:NO];
}
- (void)lcsv_rebuildCategories {
    // Batch395: FD category pills -- 全部 first, then only the
    // categories that actually have apps in this source scope,
    // FD order first and any source-provided extras after.
    // Selected = FD blue pill; unselected = light fill.
    if (!self.catStack) return;
    NSDictionary *counts = [self lcsv_categoryCounts];
    // Batch403/424: only 全部/游戏/社交/影音/工具, and all
    // five always show -- an empty category no longer shifts
    // the positions of the others.
    NSArray *cats = @[@"", @"游戏", @"社交", @"影音", @"工具"];
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%@|%d", self.categoryFilter ?: @"", self.appPage];
    for (NSString *cat in cats)
        [sig appendFormat:@"|%@:%lu", cat, (unsigned long)[counts[cat] unsignedIntegerValue]];
    if ([sig isEqualToString:self.catSignature]) return;
    self.catSignature = sig;
    for (UIView *v in self.catStack.arrangedSubviews.copy) {
        [self.catStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (NSString *cat in cats) {
        NSString *title = cat.length ? cat : @"全部";
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.accessibilityIdentifier = cat;
        b.accessibilityLabel = cat.length
            ? [NSString stringWithFormat:@"%@ · %lu 个应用", cat, (unsigned long)[counts[cat] unsignedIntegerValue]]
            : @"全部应用";
        BOOL sel = self.appPage && ((cat.length && [cat isEqualToString:self.categoryFilter]) ||
                                    (!cat.length && !self.categoryFilter));
        // Batch403 (user: 标签组不显示组,直接文字显示):
        // no group, no pill -- plain text; selected is blue
        // semibold text only.
        // Batch404 (user: 分类取消滑动功能,前面对齐): no
        // sideways sliding at all -- five plain words in a
        // fixed row; title left-aligned in its button so the
        // first word's front edge sits exactly on the 16pt
        // margin, aligned with the cards below.
        b.backgroundColor = UIColor.clearColor;
        b.layer.cornerRadius = 0;
        b.clipsToBounds = NO;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        b.translatesAutoresizingMaskIntoConstraints = NO;
        [b setTitle:title forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:15 weight:sel ? UIFontWeightSemibold : UIFontWeightRegular];
        [b setTitleColor:sel ? UIColor.systemBlueColor : UIColor.labelColor forState:UIControlStateNormal];
        [b addTarget:self action:@selector(lcsv_categoryTap:) forControlEvents:UIControlEventTouchUpInside];
        CGFloat textW = ceil([title sizeWithAttributes:@{NSFontAttributeName: b.titleLabel.font}].width);
        [NSLayoutConstraint activateConstraints:@[
            [b.widthAnchor constraintEqualToConstant:textW + 2],
            [b.heightAnchor constraintEqualToConstant:28]
        ]];
        [self.catStack addArrangedSubview:b];
    }
}
- (void)lcsv_rebuildChips {
    // Batch393 (user list): 滑动组38高,标签显示,前面全部
    // 不在组内,组也是两边胶囊. 全部应用 is the fixed house
    // circle OUTSIDE the group (like APP page); only source
    // pills slide inside the capsule group. Each pill gets an
    // explicit measured width/height: batch392 let the stack
    // size them and the labels collapsed to zero width, so
    // only icons showed.
    // Batch494 (user: 调节还是来回闪/滑动组跟调节同步变换):
    // a reorder used to change this signature, so every chip
    // was destroyed and rebuilt -- icons back to placeholder,
    // scroll offset lost -- one flash frame on landing, even
    // though only the order changed. Chips are now keyed by
    // source URL and reused: a reorder only moves the existing
    // chips in the stack (icons and scroll offset survive),
    // selection/name/icon changes update the same chip in
    // place, and only a genuinely new source creates a chip.
    if (!self.chipStack) return;
    NSArray *sources = [self lcsv_chipSources];
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%@|%d", self.sourceFilter ?: @"", self.appPage];
    for (NSString *url in sources)
        [sig appendFormat:@"|%@=%@=%@", url, [self nameForSource:url],
            [self lcsv_catalogFor:url].icon.absoluteString ?: @""];
    if ([sig isEqualToString:self.chipSignature]) return;
    self.chipSignature = sig;
    NSMutableDictionary<NSString *, UIButton *> *existing =
        [NSMutableDictionary new];
    for (UIView *v in self.chipStack.arrangedSubviews) {
        NSString *key = objc_getAssociatedObject(v, @selector(lcsvChipSourceURL));
        if (key.length && [v isKindOfClass:UIButton.class])
            existing[key] = (UIButton *)v;
    }
    UIButton *selected = nil;
    NSMutableArray<UIButton *> *ordered = [NSMutableArray new];
    for (NSInteger i = 0; i < (NSInteger)sources.count; i++) {
        NSString *url = sources[i];
        NSString *title = [self nameForSource:url];
        BOOL sel = self.appPage && [url isEqualToString:self.sourceFilter];
        UIButton *b = existing[url];
        LCSVIconView *icon = nil;
        UILabel *label = nil;
        if (b) {
            for (UIView *sub in b.subviews) {
                if ([sub isKindOfClass:LCSVIconView.class]) icon = (LCSVIconView *)sub;
                else if ([sub isKindOfClass:UILabel.class]) label = (UILabel *)sub;
            }
        }
        if (!b || !icon || !label) {
            if (b) { [self.chipStack removeArrangedSubview:b]; [b removeFromSuperview]; }
            b = [UIButton buttonWithType:UIButtonTypeCustom];
            objc_setAssociatedObject(b, @selector(lcsvChipSourceURL),
                                     url, OBJC_ASSOCIATION_COPY_NONATOMIC);
            b.clipsToBounds = YES;
            b.translatesAutoresizingMaskIntoConstraints = NO;
            [b addTarget:self action:@selector(lcsv_chipTap:) forControlEvents:UIControlEventTouchUpInside];
            icon = [LCSVIconView new];
            icon.userInteractionEnabled = NO;
            icon.contentMode = UIViewContentModeScaleAspectFit;
            icon.tintColor = UIColor.labelColor;
            icon.backgroundColor = UIColor.clearColor;
            icon.layer.cornerRadius = 6;
            icon.layer.cornerCurve = kCACornerCurveContinuous;
            icon.clipsToBounds = YES;
            icon.translatesAutoresizingMaskIntoConstraints = NO;
            label = [UILabel new];
            label.textColor = UIColor.labelColor;
            label.numberOfLines = 1;
            label.userInteractionEnabled = NO;
            label.translatesAutoresizingMaskIntoConstraints = NO;
            [b addSubview:icon];
            [b addSubview:label];
            [NSLayoutConstraint activateConstraints:@[
                [b.widthAnchor constraintEqualToConstant:50],
                [b.heightAnchor constraintEqualToConstant:34],
                [icon.leadingAnchor constraintEqualToAnchor:b.leadingAnchor constant:8],
                [icon.centerYAnchor constraintEqualToAnchor:b.centerYAnchor],
                [icon.widthAnchor constraintEqualToConstant:24],
                [icon.heightAnchor constraintEqualToConstant:24],
                [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:6],
                [label.centerYAnchor constraintEqualToAnchor:b.centerYAnchor]
            ]];
        }
        b.tag = i;
        b.accessibilityLabel = title;
        // Batch413 (user: 源页滑动组,选中背景改为微透): no
        // solid black pill -- a faint label-colour wash the
        // group fill shows through, like the APP page's
        // selected category (batch410).
        b.backgroundColor = sel ? [UIColor.labelColor colorWithAlphaComponent:0.16] : UIColor.clearColor;
        // Batch406 (user: 滑动组选中改为高38): selected pill
        // 38 tall inside the 42 sliding group; unselected 34.
        b.layer.cornerRadius = sel ? 19 : 17;
        b.layer.cornerCurve = kCACornerCurveContinuous;
        label.text = title;
        label.font = [UIFont systemFontOfSize:15 weight:sel ? UIFontWeightSemibold : UIFontWeightRegular];
        NSURL *iconURL = [self lcsv_catalogFor:url].icon;
        NSString *iconKey = iconURL.absoluteString ?: @"";
        if (![objc_getAssociatedObject(b, @selector(lcsvChipIconURL))
                isEqualToString:iconKey]) {
            objc_setAssociatedObject(b, @selector(lcsvChipIconURL),
                                     iconKey, OBJC_ASSOCIATION_COPY_NONATOMIC);
            [icon load:iconURL placeholder:@"books.vertical"];
        }
        CGFloat textW = ceil([title sizeWithAttributes:@{NSFontAttributeName: label.font}].width);
        for (NSLayoutConstraint *c in b.constraints) {
            if (c.firstItem != b || c.secondItem) continue;
            if (c.firstAttribute == NSLayoutAttributeWidth)
                c.constant = 8 + 24 + 6 + textW + 12;
            else if (c.firstAttribute == NSLayoutAttributeHeight)
                c.constant = sel ? 38 : 34;
        }
        [ordered addObject:b];
        if (sel) selected = b;
    }
    // Move existing chips to the new order; drop removed
    // sources. No chip is recreated for a reorder, so no
    // placeholder flash and the scroll offset is untouched.
    // Batch496: a pure reorder slides the chips to their
    // new slots instead of snapping in the landing frame
    // (the sliding group jumping was half the flash).
    NSMutableArray *kept = [NSMutableArray new];
    for (UIView *v in self.chipStack.arrangedSubviews)
        if ([ordered containsObject:(UIButton *)v])
            [kept addObject:v];
    BOOL orderChanged = ![kept isEqualToArray:ordered];
    void (^moveChips)(void) = ^{
        for (UIView *v in self.chipStack.arrangedSubviews.copy)
            if (![ordered containsObject:(UIButton *)v]) {
                [self.chipStack removeArrangedSubview:v];
                [v removeFromSuperview];
            }
        for (NSInteger i = 0; i < (NSInteger)ordered.count; i++) {
            UIButton *b = ordered[i];
            NSArray *arranged = self.chipStack.arrangedSubviews;
            if (i < (NSInteger)arranged.count && arranged[i] == b)
                continue;
            [self.chipStack removeArrangedSubview:b];
            [self.chipStack insertArrangedSubview:b atIndex:i];
        }
        [self.chipStack layoutIfNeeded];
    };
    if (orderChanged)
        [UIView animateWithDuration:0.28
            delay:0
            usingSpringWithDamping:0.85
            initialSpringVelocity:0.5
            options:UIViewAnimationOptionBeginFromCurrentState
            animations:moveChips completion:nil];
    else
        [UIView performWithoutAnimation:moveChips];
    if (selected) {
        __weak LCSVBrowser *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.chipScroll scrollRectToVisible:CGRectInset(selected.frame, -16, 0) animated:YES];
        });
    }
}
- (void)updatePageButtons {
    // Batch391: 源/更新 icon-only (user: 全部用图标显示), the
    // counts ride as small badges on the icons, no text pills.
    NSUInteger counts[2] = {LCSVStore.shared.addresses.count, self.updateApps.count};
    // Nothing the header shows has changed: skip re-setting
    // images/text and rebuilding chips/categories. (Chip and
    // category rebuilds have their own signatures; this gate
    // also covers the page buttons + count/edit row.)
    // Invalidated on every real store change / alias edit /
    // source toggle, so name/icon/count changes cannot be
    // masked by this gate.
    NSString *signature = [NSString stringWithFormat:@"%lu|%lu|%d|%d|%d|%@|%@|%lu|%d",
        (unsigned long)counts[0], (unsigned long)counts[1],
        self.appPage, self.updatesPage, self.managing,
        self.sourceFilter ?: @"", self.categoryFilter ?: @"",
        (unsigned long)self.pairApps.count, self.query.length > 0];
    if ([signature isEqualToString:self.pageButtonsSignature] &&
        self.pageHeader.superview) {
        // Table-header row may still need (re)installing after
        // a reload; that check is cheap and idempotent.
        [self updateHeaderButtons];
        return;
    }
    self.pageButtonsSignature = signature;
    BOOL sourceList = !self.appPage && !self.updatesPage;
    NSArray *labels = @[sourceList ? @"全部应用"
                                   : [NSString stringWithFormat:@"源 · %lu", (unsigned long)counts[0]],
                        counts[1] ? [NSString stringWithFormat:@"更新 %lu", (unsigned long)counts[1]] : @"更新"];
    [self updateHeaderButtons];
    for (NSInteger i = 0; i < (NSInteger)self.pageButtons.count && i < 2; i++) {
        UIButton *b = self.pageButtons[i];
        // Batch401 (user: 源点击更换源,全部应用,图标没变;
        // 点击变化不要外面一圈圆,用图标变化选择): no black
        // circle behind the selected button -- the ICON itself
        // changes. Source button: filled books on the source
        // list, filled grid on 全部应用, outline books on a
        // single source / updates (tap goes back to sources).
        // Update button: filled down-circle on the update
        // page, outline elsewhere.
        NSString *symbol;
        if (i == 0) symbol = sourceList ? @"books.vertical.fill"
                           : ((self.appPage && !self.sourceFilter) ? @"square.grid.2x2.fill"
                                                                    : @"books.vertical");
        else symbol = self.updatesPage ? @"arrow.down.circle.fill" : @"arrow.down.circle";
        // Batch402 (user: 更新组图标加大一点,看着对齐滑动组
        // 大小): update glyph 20->29; source glyph unchanged.
        // Selected state is icon-only change, no circle.
        [b setImage:[UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:(i == 0 ? 20 : 29) weight:UIImageSymbolWeightMedium]]
              forState:UIControlStateNormal];
        b.backgroundColor = UIColor.clearColor;
        b.tintColor = UIColor.labelColor;
        b.accessibilityLabel = labels[i];
        // Batch397: 源不显示角标 -- only the update button
        // carries a count badge; source slot is NSNull.
        if (i < (NSInteger)self.pageBadges.count && self.pageBadges[i] != (id)NSNull.null) {
            UILabel *badge = self.pageBadges[i];
            badge.text = counts[i] ? [NSString stringWithFormat:@"%lu", (unsigned long)counts[i]] : nil;
            badge.hidden = !counts[i];
        }
    }
    [self lcsv_rebuildChips];
    [self lcsv_rebuildCategories];
}
- (void)searchIconTap {
    [self.searchField becomeFirstResponder];
}
- (BOOL)textFieldShouldReturn:(UITextField *)field { [field resignFirstResponder]; return YES; }
// Batch394: 应用跟搜索组取消上滑跟随移动 -- the header is
// FIXED below the host nav group; the list scrolls under an
// opaque header. The slide-up/snap machinery, the top fade
// mask and the gradient tail are deleted whole: their
// transparent zone is what let the host's own 搜索 group show
// through under the sliding group.
- (CGFloat)lcsv_headerHeight {
    // Batch404 (user: 取消分类固定,只有应用页显示): the
    // category row left the fixed header. Categories ride
    // as the app page's table header instead.
    // Batch410 (user: 两页固定高度都固定到100): 5 top +42
    // search +11 +42 sliding group = 100, same as the APP
    // page fixed group; contents re-spaced adaptively.
    return 100;
}
- (void)lcsv_syncTableFooterView {
    // Batch493: source hint/status is the table footer,
    // never a section footer (see viewForFooter above).
    if (!self.showsSources || !self.footer.length) {
        if (self.tableView.tableFooterView == self.sourceFooterView)
            self.tableView.tableFooterView = nil;
        self.sourceFooterView = nil;
        self.sourceFooterText = nil;
        return;
    }
    CGFloat width = self.tableView.bounds.size.width;
    CGFloat height = [self lcsv_heightForText:self.footer
                                           top:6 bottom:8];
    if (self.sourceFooterView &&
        [self.sourceFooterText isEqualToString:self.footer] &&
        fabs(self.sourceFooterView.frame.size.width - width) < 0.5 &&
        fabs(self.sourceFooterView.frame.size.height - height) < 0.5) {
        if (self.tableView.tableFooterView != self.sourceFooterView)
            self.tableView.tableFooterView = self.sourceFooterView;
        return;
    }
    UIView *footerView = [self lcsv_headerFooterWithText:self.footer
                                                     top:6 bottom:8
                                                  strong:NO];
    footerView.frame = CGRectMake(0, 0, width, height);
    self.sourceFooterView = footerView;
    self.sourceFooterText = [self.footer copy];
    self.tableView.tableFooterView = footerView;
}
- (void)buildPageHeader {
    // Root page only (independent pages deleted).
    // Batch405: search row 42, sliding group 42, selected
    // pill 38; header fixed and opaque.
    CGFloat h = [self lcsv_headerHeight];
    UIView *host = self.navigationController.view;
    if (!host) return;
    host.clipsToBounds = YES;
    host.backgroundColor = UIColor.systemBackgroundColor;
    if (self.pageHeader && self.pageSeg) {
        // Reuse: rebuild() runs on every keystroke; recreating
        // the header would drop the search field's first
        // responder. Internal constraints survive removal;
        // only the box<->host ones are rebuilt.
        [self updatePageButtons];
        if (!self.pageHeader.superview) {
            [host addSubview:self.pageHeader];
            [NSLayoutConstraint activateConstraints:@[
                [self.pageHeader.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
                [self.pageHeader.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
                [self.pageHeader.topAnchor constraintEqualToAnchor:host.topAnchor]
            ]];
        }
        if (host.subviews.lastObject != self.pageHeader)
            [host bringSubviewToFront:self.pageHeader];
        [self lcsv_updateSearchGradient];
            if (self.query.length && ![self.searchField.text isEqualToString:self.searchText])
            self.searchField.text = self.searchText;
    } else {
        UIView *box = [UIView new];
        box.backgroundColor = UIColor.systemBackgroundColor;   // opaque: nothing shows through
        box.userInteractionEnabled = YES;
        box.translatesAutoresizingMaskIntoConstraints = NO;
        [host addSubview:box];

        // Batch405: row 1 = [源图标][搜索,无x][更新图标],
        // 42pt; row 2 = [胶囊组42,两边胶囊,里面滑动选源,
        // 标签显示,选中38], no trailing entry.
        UIView *(^makeRow)(void) = ^UIView *{
            UIView *v = [UIView new];
            v.backgroundColor = UIColor.clearColor;
            v.layer.cornerRadius = 21;
            v.layer.cornerCurve = kCACornerCurveContinuous;
            v.clipsToBounds = YES;
            v.userInteractionEnabled = YES;
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [box addSubview:v];
            return v;
        };
        // Search capsule (42), gradient, no x.
        UIView *group = makeRow();
        self.searchGroup = group;
        self.searchGradient = [CAGradientLayer layer];
        [group.layer insertSublayer:self.searchGradient atIndex:0];
        [self lcsv_updateSearchGradient];
        UIButton *icon = [UIButton buttonWithType:UIButtonTypeSystem];
        [icon setImage:[UIImage systemImageNamed:@"magnifyingglass"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]]
              forState:UIControlStateNormal];
        icon.tintColor = UIColor.secondaryLabelColor; icon.accessibilityLabel = @"搜索";
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        [icon addTarget:self action:@selector(searchIconTap) forControlEvents:UIControlEventTouchUpInside];
        [group addSubview:icon];
        UITextField *field = [UITextField new];
        field.placeholder = @"搜索全部应用";
        field.font = [UIFont systemFontOfSize:16];
        field.returnKeyType = UIReturnKeySearch;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeNever;
        field.delegate = self;
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [field addTarget:self action:@selector(simpleSearchChanged:) forControlEvents:UIControlEventEditingChanged];
        [group addSubview:field];

        // Icon-only round buttons, count as a small badge.
        NSMutableArray *badges = [NSMutableArray new];
        UIButton *(^makeIconButton)(NSInteger, NSString *) = ^UIButton *(NSInteger tag, NSString *symbol) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            b.tag = tag;
            [b setImage:[UIImage systemImageNamed:symbol
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium]]
                  forState:UIControlStateNormal];
            b.layer.cornerRadius = 21;
            b.layer.cornerCurve = kCACornerCurveContinuous;
            [b setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [b addTarget:self action:@selector(pageTap:) forControlEvents:UIControlEventTouchUpInside];
            b.translatesAutoresizingMaskIntoConstraints = NO;
            [box addSubview:b];
            // Batch397: 源不显示角标 -- no badge view is even
            // created for the source button (tag 0).
            if (tag == 0) { [badges addObject:NSNull.null]; return b; }
            UILabel *badge = [UILabel new];
            badge.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
            badge.textColor = UIColor.whiteColor;
            badge.backgroundColor = UIColor.systemRedColor;
            badge.textAlignment = NSTextAlignmentCenter;
            badge.layer.cornerRadius = 9;
            badge.layer.cornerCurve = kCACornerCurveContinuous;
            badge.clipsToBounds = YES;
            badge.hidden = YES;
            badge.translatesAutoresizingMaskIntoConstraints = NO;
            [b addSubview:badge];
            [NSLayoutConstraint activateConstraints:@[
                [badge.topAnchor constraintEqualToAnchor:b.topAnchor constant:-2],
                [badge.trailingAnchor constraintEqualToAnchor:b.trailingAnchor constant:2],
                [badge.heightAnchor constraintEqualToConstant:18],
                [badge.widthAnchor constraintGreaterThanOrEqualToConstant:18]
            ]];
            [badges addObject:badge];
            return b;
        };
        UIButton *sourceBtn = makeIconButton(0, @"books.vertical.fill");
        UIButton *updateBtn = makeIconButton(2, @"arrow.down.circle.fill");
        NSArray *buttons = @[sourceBtn, updateBtn];

        // Batch401 (user: 数量跟编辑不在上面固定组): the
        // count/edit row is a standalone table-header view
        // that scrolls with the source list; it is not added
        // to the fixed header box. updateHeaderButtons
        // installs/removes it as tableHeaderView.
        UIView *editRow = [UIView new];
        editRow.backgroundColor = UIColor.clearColor;
        editRow.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        // Batch402 (user: 源数量显示大一档,编辑不加框,两个
        // 底对齐,跟下面源链接间距缩小一点;源数量跟编辑,
        // 显示同样大小): both 17pt, edit is plain text with
        // no capsule frame, bottoms aligned (below), and the
        // row is shorter so it sits closer to the source cards.
        editRow.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 44);
        self.editRow = editRow;
        UILabel *countLabel = [UILabel new];
        // Batch400: 提示数量颜色跟编辑一样深.
        countLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        countLabel.textColor = UIColor.labelColor;
        countLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [editRow addSubview:countLabel];
        self.sourceCountLabel = countLabel;
        UIButton *action = [UIButton buttonWithType:UIButtonTypeSystem];
        action.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        [action setTitleColor:UIColor.labelColor forState:UIControlStateNormal];
        action.backgroundColor = UIColor.clearColor;
        action.contentEdgeInsets = UIEdgeInsetsZero;
        action.translatesAutoresizingMaskIntoConstraints = NO;
        [action addTarget:self action:@selector(headerActionTap) forControlEvents:UIControlEventTouchUpInside];
        [editRow addSubview:action];
        self.headerActionButton = action;

        // Batch400: sliding group's 全部 house deleted; the
        // capsule group runs the full row width and 全部应用
        // is reached from the search row's source button.
        // The one capsule group, 42 tall, capsule at both ends:
        // subtle fill so the capsule shape reads on the white
        // page, source pills slide inside and clip at its curve.
        UIView *seg = makeRow();
        seg.layer.cornerRadius = 21;   // Batch405: 滑动组改42
        seg.backgroundColor = UIColor.tertiarySystemFillColor;
        UIScrollView *chipScroll = [UIScrollView new];
        chipScroll.showsHorizontalScrollIndicator = NO;
        chipScroll.alwaysBounceHorizontal = YES;
        chipScroll.translatesAutoresizingMaskIntoConstraints = NO;
        [seg addSubview:chipScroll];
        UIStackView *chipStack = [UIStackView new];
        chipStack.axis = UILayoutConstraintAxisHorizontal;
        chipStack.spacing = 6;
        chipStack.alignment = UIStackViewAlignmentCenter;
        chipStack.translatesAutoresizingMaskIntoConstraints = NO;
        [chipScroll addSubview:chipStack];
        self.chipScroll = chipScroll;
        self.chipStack = chipStack;

        // Batch404 (user: 分类取消滑动功能,取消分类固定,只有
        // 应用页显示;前面对齐,最后显示应用数量): the category
        // row is a standalone table-header view like the
        // count/edit row -- NOT added to the fixed header box,
        // no scroll view, no sideways sliding. updateHeader-
        // Buttons installs it only on the app page, where it
        // scrolls away with the apps. Categories front-aligned
        // at 16, app count at the end (trailing 16), bottoms
        // aligned with each other.
        UIView *catRow = [UIView new];
        catRow.backgroundColor = UIColor.clearColor;
        catRow.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        catRow.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 34);
        self.catRow = catRow;
        UIStackView *catStack = [UIStackView new];
        catStack.axis = UILayoutConstraintAxisHorizontal;
        catStack.spacing = 18;
        catStack.alignment = UIStackViewAlignmentCenter;
        catStack.translatesAutoresizingMaskIntoConstraints = NO;
        [catRow addSubview:catStack];
        self.catStack = catStack;
        UILabel *catCount = [UILabel new];
        catCount.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        catCount.textColor = UIColor.labelColor;
        catCount.textAlignment = NSTextAlignmentRight;
        [catCount setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
        catCount.translatesAutoresizingMaskIntoConstraints = NO;
        [catRow addSubview:catCount];
        self.catCountLabel = catCount;

        NSLayoutConstraint *boxBottom = [box.bottomAnchor constraintEqualToAnchor:seg.bottomAnchor];
        boxBottom.active = YES;
        [NSLayoutConstraint activateConstraints:@[
            [sourceBtn.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
            [sourceBtn.topAnchor constraintEqualToAnchor:box.topAnchor constant:5],
            [sourceBtn.widthAnchor constraintEqualToConstant:42],
            [sourceBtn.heightAnchor constraintEqualToConstant:42],
            [group.leadingAnchor constraintEqualToAnchor:sourceBtn.trailingAnchor constant:10],
            [group.trailingAnchor constraintEqualToAnchor:updateBtn.leadingAnchor constant:-10],
            [group.topAnchor constraintEqualToAnchor:box.topAnchor constant:5],
            [group.heightAnchor constraintEqualToConstant:42],
            [updateBtn.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
            [updateBtn.topAnchor constraintEqualToAnchor:box.topAnchor constant:5],
            [updateBtn.widthAnchor constraintEqualToConstant:42],
            [updateBtn.heightAnchor constraintEqualToConstant:42],
            [seg.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
            [seg.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
            [seg.topAnchor constraintEqualToAnchor:group.bottomAnchor constant:11],
            [seg.heightAnchor constraintEqualToConstant:42],
            [chipScroll.leadingAnchor constraintEqualToAnchor:seg.leadingAnchor],
            [chipScroll.trailingAnchor constraintEqualToAnchor:seg.trailingAnchor],
            [chipScroll.topAnchor constraintEqualToAnchor:seg.topAnchor],
            [chipScroll.bottomAnchor constraintEqualToAnchor:seg.bottomAnchor],
            [chipStack.leadingAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.leadingAnchor constant:4],
            [chipStack.trailingAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.trailingAnchor constant:-4],
            [chipStack.topAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.topAnchor],
            [chipStack.bottomAnchor constraintEqualToAnchor:chipScroll.contentLayoutGuide.bottomAnchor],
            [chipStack.heightAnchor constraintEqualToAnchor:chipScroll.frameLayoutGuide.heightAnchor],
            [catStack.leadingAnchor constraintEqualToAnchor:catRow.leadingAnchor constant:16],
            [catStack.bottomAnchor constraintEqualToAnchor:catRow.bottomAnchor constant:-2],
            [catStack.heightAnchor constraintEqualToConstant:28],
            [catCount.trailingAnchor constraintEqualToAnchor:catRow.trailingAnchor constant:-16],
            [catCount.centerYAnchor constraintEqualToAnchor:catStack.centerYAnchor],
            [countLabel.leadingAnchor constraintEqualToAnchor:editRow.leadingAnchor constant:16],
            [countLabel.bottomAnchor constraintEqualToAnchor:editRow.bottomAnchor constant:-12],
            [action.trailingAnchor constraintEqualToAnchor:editRow.trailingAnchor constant:-16],
            [action.bottomAnchor constraintEqualToAnchor:editRow.bottomAnchor constant:-12],
            [icon.leadingAnchor constraintEqualToAnchor:group.leadingAnchor constant:8],
            [icon.widthAnchor constraintEqualToConstant:40],
            [icon.topAnchor constraintEqualToAnchor:group.topAnchor],
            [icon.bottomAnchor constraintEqualToAnchor:group.bottomAnchor],
            [field.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor],
            [field.trailingAnchor constraintEqualToAnchor:group.trailingAnchor constant:-14],
            [field.widthAnchor constraintGreaterThanOrEqualToConstant:0],
            [field.centerYAnchor constraintEqualToAnchor:group.centerYAnchor]
        ]];
        self.pageSeg = seg; self.pageButtons = buttons; self.pageBadges = badges;
        self.searchField = field;
        self.pageHeader = box;
        [NSLayoutConstraint activateConstraints:@[
            [box.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
            [box.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
            [box.topAnchor constraintEqualToAnchor:host.topAnchor]
        ]];
        [self updatePageButtons];
        if (self.query.length) field.text = self.searchText;
    }
    // Batch494: writing the same inset still invalidates
    // layout; only write on a real change.
    if (fabs(self.tableView.contentInset.top - (h + 2)) > 0.5) {
        UIEdgeInsets inset = self.tableView.contentInset;
        inset.top = h + 2;
        self.tableView.contentInset = inset;
    }
    [self lcsv_syncTableFooterView];
    // Keep the scrolling count/edit (or category) row as
    // wide as the table.
    UIView *scrollRow = self.tableView.tableHeaderView;
    if ((scrollRow == self.editRow || scrollRow == self.catRow) &&
        fabs(scrollRow.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        CGRect f = scrollRow.frame;
        f.size.width = self.tableView.bounds.size.width;
        scrollRow.frame = f;
        self.tableView.tableHeaderView = scrollRow;
    }
}
// Batch424: one update list for badge, header count and
// update rows (updateApps, incl. 待重启); allUpdates is its
// startable subset for 更新全部. Cached on catalog/installed
// identity + enabled set, invalidated on store change, so a
// search keystroke no longer rescans every source twice.
- (void)lcsv_refreshUpdateApps:(NSDictionary *)installed {
    LCSVStore *store = LCSVStore.shared;
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%p|", installed];
    NSMutableArray *catalogs = [NSMutableArray new];
    for (NSString *url in store.addresses) {
        LCSVCatalog *catalog = [self lcsv_catalogFor:url];
        [catalogs addObject:catalog ?: NSNull.null];
        [sig appendFormat:@"%@:%lu:%d;", url,
            (unsigned long)catalog.apps.count, [self isSourceEnabled:url]];
    }
    BOOL sameCatalogs = self.updateCatalogSnapshot.count == catalogs.count;
    for (NSUInteger i = 0; sameCatalogs && i < catalogs.count; i++)
        if (self.updateCatalogSnapshot[i] != catalogs[i]) sameCatalogs = NO;
    if (sameCatalogs && [sig isEqualToString:self.updateAppsSignature] && self.updateApps) return;
    self.updateCatalogSnapshot = catalogs;
    self.updateAppsSignature = sig;
    self.updateApps = installed.count
        ? LCSVPreferredUpdates([self allCandidateApps], installed) : @[];
    self.allUpdates = [LCSVAppUpdater.shared availableUpdates:self.updateApps];
}
- (void)rebuild {
    // Batch491: no rebuild under a reorder drag/landing from
    // any caller (store change, refresh failsafe, exit-edit);
    // lcsv_endDrag applies it after landing.
    if (self.draggingCell || self.dragLanding) {
        self.dirtyWhileHidden = YES;
        return;
    }
    LCSVStore *store = LCSVStore.shared;
    NSArray<NSString *> *all = store.addresses ?: @[];
    if (self.title) self.title = nil;
    // Batch424: selected source removed/disabled -> 全部应用.
    if (self.sourceFilter &&
        (![all containsObject:self.sourceFilter] ||
         ![self isSourceEnabled:self.sourceFilter]))
        self.sourceFilter = nil;
    NSString *query = self.query;
    BOOL showsSources = !query.length && !self.appPage && !self.updatesPage;
    NSDictionary<NSString *, NSArray<LCSVInstalledVersion *> *> *installed = store.installed ?: @{};
    LCSVAppUpdater *appUpdater = LCSVAppUpdater.shared;
    BOOL loading = NO, updateCheckFailed = NO;
    // One store snapshot for the whole rebuild (catalogs,
    // errors, loading set) instead of a locked lookup +
    // defaults read per source per field.
    NSDictionary *snapshot = store.stateSnapshot;
    NSDictionary *snapshotCatalogs = snapshot[@"catalogs"];
    NSDictionary *snapshotErrors = snapshot[@"errors"];
    NSSet *snapshotLoading = snapshot[@"loading"];
    self.catalogSnapshot = snapshotCatalogs;
    NSMutableDictionary<NSString *, NSDictionary *> *sourceRows = [NSMutableDictionary new];
    for (NSString *url in all) {
        BOOL enabled = [self isSourceEnabled:url];
        if (enabled) [store load:url refresh:NO];      // 停用的源不发请求
        if (enabled && [snapshotLoading containsObject:url]) loading = YES;
        if (enabled && self.updatesPage && snapshotErrors[url]) updateCheckFailed = YES;
        if (showsSources) {
            LCSVCatalog *catalog = snapshotCatalogs[url];
            NSString *count = catalog
                ? [NSString stringWithFormat:@"%lu 个应用", (unsigned long)catalog.apps.count]
                : @"正在读取…";
            NSString *error = snapshotErrors[url];
            NSString *status;
            if (!enabled) status = @"已停用";
            else if (error) status = catalog ? [count stringByAppendingString:@" · 刷新失败"] : error;
            else status = count;
            // Batch424: name nil used to crash this literal.
            NSMutableDictionary *source = [@{@"name": [self nameForSource:url],
                                             @"status": status ?: @""} mutableCopy];
            if (catalog.icon) source[@"icon"] = catalog.icon;
            sourceRows[url] = source;
        }
    }
    [self lcsv_refreshUpdateApps:installed];

    NSArray<NSString *> *sections;
    NSArray<NSArray<LCSVApp *> *> *rows;
    NSArray<LCSVApp *> *pairApps = @[];
    if (self.appPage) {
        // Batch419: one latest record per app, author source
        // only when present. Batch424: search (below) uses
        // the same dedupe, and disabled sources never enter.
        // The deduped list is a cached derived snapshot; the
        // filter + hasUpdate flags are one pass over it, and
        // the sort comparator only reads precomputed flags
        // (was: version parsing inside every comparison).
        NSMutableArray *allApps = [NSMutableArray new];
        NSMutableSet<NSValue *> *updateFlags = [NSMutableSet new];
        NSArray *scope = self.sourceFilter ? @[self.sourceFilter] : all;
        for (LCSVApp *app in [self lcsv_preferredAppsForScope:scope]) {
            if (![app matches:query] ||
                (self.categoryFilter &&
                 ![(app.resolvedCategory ?: @"") isEqualToString:self.categoryFilter]))
                continue;
            [allApps addObject:app];
            if (app.bundleID.length && LCSVHasUpdate(app, installed[app.bundleID]))
                [updateFlags addObject:[NSValue valueWithPointer:(__bridge void *)app]];
        }
        if (allApps.count > 1)
        [allApps sortUsingComparator:^NSComparisonResult(LCSVApp *a, LCSVApp *b){
            BOOL ua = [updateFlags containsObject:[NSValue valueWithPointer:(__bridge void *)a]];
            BOOL ub = [updateFlags containsObject:[NSValue valueWithPointer:(__bridge void *)b]];
            if (ua != ub) return ua ? NSOrderedAscending : NSOrderedDescending;
            return [(a.name ?: @"") localizedStandardCompare:(b.name ?: @"")];
        }];
        pairApps = allApps;
        sections = @[@"__apps__"];
        rows = @[allApps];
    } else if (self.updatesPage) {
        NSMutableArray *apps = [NSMutableArray new];
        for (LCSVApp *app in self.updateApps)
            if ([app matches:query]) [apps addObject:app];
        sections = @[@"__updates__"];
        rows = @[apps];
    } else if (query.length) {
        // Search: enabled sources only, same preferred-app
        // dedupe as the app page (no cross-source repeats),
        // from the cached snapshot. Filtering after dedupe
        // is deliberate: filtering first would let a
        // non-author record surface when the author record
        // does not match, changing results.
        NSMutableArray *apps = [NSMutableArray new];
        for (LCSVApp *app in [self lcsv_preferredAppsForScope:all])
            if ([app matches:query]) [apps addObject:app];
        if (apps.count > 1)
        [apps sortUsingComparator:^NSComparisonResult(LCSVApp *a, LCSVApp *b){
            return [(a.name ?: @"") localizedStandardCompare:(b.name ?: @"")];
        }];
        sections = @[@"__search__"];
        rows = @[apps];
    } else {
        sections = all;
        rows = @[];
    }

    NSString *footer = nil;
    if (showsSources) {
        if (!all.count) footer = @"轻点右上角的 ＋ 添加源。";
        else if (self.managing) footer = @"左滑删除，拖动三道杠调节位置。";
    } else if (self.updatesPage) {
        if (!rows.firstObject.count && loading) footer = @"正在检查更新…";
        else if (updateCheckFailed) footer = @"部分订阅未能刷新。下拉可重试。";
        else if (!rows.firstObject.count && !query.length) footer = @"没有可更新的应用";
        else if (!rows.firstObject.count) footer = @"没有匹配的应用";
    } else if (!rows.firstObject.count) {
        footer = @"没有匹配的应用";
    }
    if (appUpdater.status.length)
        footer = footer.length ? [@[appUpdater.status, footer] componentsJoinedByString:@"\n"]
                               : appUpdater.status;

    // Batch424: diff instead of unconditional reload. Busy /
    // scanning flips and page/query/filter changes are
    // structural; progress ticks never reach here.
    NSString *signature = [NSString stringWithFormat:@"%d|%d|%d|%@|%@|%@|%d",
        showsSources, self.appPage, self.updatesPage, query,
        self.sourceFilter ?: @"", self.categoryFilter ?: @"", self.managing];
    // Batch494 (user: 调节还是来回闪): a pure source reorder
    // is not a reload. reloadData sent every visible cell
    // through prepareForReuse (icon/text cleared) and
    // reconfigured it -- the original-content flash after
    // landing, whenever a dirty flag from the drag reached
    // here. A permutation of the same sections is applied
    // with native moveSection below; changed rows (status
    // text etc.) still reconfigure in place.
    NSArray<NSString *> *oldSections = self.sections ?: @[];
    BOOL orderOnly = showsSources && self.showsSources &&
        sections.count > 0 &&
        oldSections.count == sections.count &&
        [self.tableView numberOfSections] == (NSInteger)sections.count &&
        [[NSCountedSet setWithArray:oldSections]
            isEqualToSet:[NSCountedSet setWithArray:sections]] &&
        [signature isEqualToString:self.renderSignature];
    // On the source page, busy/scanning/footer flips change
    // nothing in the source cells (footer is the table
    // footer, synced by buildPageHeader); reloading for them
    // was another landing-flash path when a scan finished
    // during the drag. App/update pages still reload.
    BOOL sourcePage = showsSources && self.showsSources;
    BOOL footerChanged = self.footer != footer &&
        ![self.footer isEqualToString:footer];
    BOOL stateChanged = self.actionsBusy != appUpdater.busy ||
        self.scanning != store.scanningInstalled;
    // Busy/scanning/footer flips no longer reload the whole
    // table: visible rows reconfigure in place and the footer
    // label updates directly (below). Only structural
    // changes reload.
    BOOL reload = ![signature isEqualToString:self.renderSignature] ||
        self.showsSources != showsSources ||
        (!orderOnly &&
         ![self.sections isEqualToArray:sections]);
    NSMutableSet<NSIndexPath *> *changed = [NSMutableSet new];
    if (!reload && showsSources) {
        // Each source is its own section, row 0 (the old code
        // wrote the source index as the row -> bogus paths).
        for (NSUInteger i = 0; i < sections.count; i++) {
            NSDictionary *oldRow = self.sourceRows[sections[i]];
            NSDictionary *newRow = sourceRows[sections[i]];
            if (oldRow != newRow && ![oldRow isEqualToDictionary:newRow])
                [changed addObject:[NSIndexPath indexPathForRow:0 inSection:(NSInteger)i]];
        }
    } else if (!reload && self.appPage) {
        if (pairApps.count != self.pairApps.count) reload = YES;
        else {
            for (NSUInteger i = 0; i < pairApps.count; i++) {
                LCSVApp *app = pairApps[i];
                if (app != self.pairApps[i]) { reload = YES; break; }
                if (!app.bundleID.length) continue;
                NSArray *oldV = self.installed[app.bundleID];
                NSArray *newV = installed[app.bundleID];
                if (oldV != newV && ![oldV isEqualToArray:newV])
                    [changed addObject:[NSIndexPath indexPathForRow:(NSInteger)(i / 2) inSection:0]];
            }
        }
    } else if (!reload) {
        NSArray<LCSVApp *> *apps = rows.firstObject ?: @[];
        NSArray<LCSVApp *> *previous = self.rows.firstObject ?: @[];
        if (apps.count != previous.count) reload = YES;
        else {
            for (NSUInteger i = 0; i < apps.count; i++) {
                LCSVApp *app = apps[i];
                if (app != previous[i]) { reload = YES; break; }
                if (!app.bundleID.length) continue;
                NSArray *oldV = self.installed[app.bundleID];
                NSArray *newV = installed[app.bundleID];
                if (oldV != newV && ![oldV isEqualToArray:newV])
                    [changed addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
            }
        }
    }

    BOOL footerInPlace = NO;
    if (!reload && footerChanged && !showsSources) {
        if (self.footer.length && footer.length && self.footerBox && self.footerLabel) {
            footerInPlace = YES;
        } else if (self.footer.length || footer.length) {
            reload = YES;   // footer appears/disappears
        }
    }
    if (!reload && (stateChanged || appUpdater.busy) &&
        !sourcePage) {
        // Button enabled state depends on busy/scanning;
        // only visible rows need it now, offscreen rows are
        // configured with current state when displayed.
        // Batch548: busy alone also reconfigures -- a rebuild
        // landing after progress ticks were applied off-page
        // diffed nothing (installed unchanged, busy already
        // synced) and the progress bar never came back.
        for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows)
            [changed addObject:path];
        if (self.updateHeaderButton)
            self.updateHeaderButton.enabled = self.allUpdates.count &&
                !appUpdater.busy && !appUpdater.signerUnavailable;
    }
    self.showsSources = showsSources;
    self.sections = sections;
    self.rows = rows;
    self.pairApps = pairApps;
    self.sourceRows = sourceRows;
    self.actionsBusy = appUpdater.busy;
    self.scanning = store.scanningInstalled;
    self.installed = installed;
    self.footer = footer;
    self.renderSignature = signature;
    // Sync tracked progress so the next tick diffs correctly.
    for (NSString *key in self.trackedApps.allKeys) {
        NSDictionary *now = [appUpdater progressForBundleID:key];
        if (now) self.trackedProgress[key] = now;
        else [self.trackedProgress removeObjectForKey:key];
    }
    if (!appUpdater.busy) {
        [self.trackedApps removeAllObjects];
        [self.trackedProgress removeAllObjects];
    }
    if (footerInPlace && !reload) {
        self.footerLabel.text = footer;
        self.footerBoxText = [footer copy];
        [UIView performWithoutAnimation:^{
            [self.tableView beginUpdates];
            [self.tableView endUpdates];
        }];
    }
    if (reload || changed.count ||
        (orderOnly && ![oldSections isEqualToArray:sections]))
        [UIView performWithoutAnimation:^{
        if (reload) {
            [self.tableView reloadData];
        } else {
            if (orderOnly &&
                ![oldSections isEqualToArray:sections]) {
                // Selection-sort the table's sections into
                // the new order with native moves only.
                NSMutableArray *current =
                    [oldSections mutableCopy];
                [self.tableView beginUpdates];
                for (NSInteger i = 0;
                     i < (NSInteger)sections.count; i++) {
                    if ([current[i] isEqualToString:sections[i]])
                        continue;
                    NSInteger j = (NSInteger)
                        [current indexOfObject:sections[i]];
                    if (j == NSNotFound) continue;
                    [self.tableView moveSection:j toSection:i];
                    id moving = current[j];
                    [current removeObjectAtIndex:j];
                    [current insertObject:moving atIndex:i];
                }
                [self.tableView endUpdates];
                // Handle tags carry the section index.
                for (NSInteger i = 0;
                     i < (NSInteger)sections.count; i++) {
                    UITableViewCell *cell = [self.tableView
                        cellForRowAtIndexPath:
                            [NSIndexPath indexPathForRow:0
                                               inSection:i]];
                    if ([cell isKindOfClass:LCSVSourceCell.class])
                        ((LCSVSourceCell *)cell).handleView.tag = i;
                }
            }
            if (changed.count)
                [self.tableView
                    reconfigureRowsAtIndexPaths:changed.allObjects];
        }
    }];
    [self buildPageHeader];
    [self refreshDetailButton];
}
// Batch494 (user: 调节还是来回闪): source rows are
// constant-height cards, but automatic dimension +
// estimatedRowHeight 76 made the table re-measure/re-estimate
// heights in the landing frame, so cards could jump/flash
// after moveSection. Source rows now report their exact
// height (card >=78 + 4+4 insets, text block 12+12 around
// headline+3+footnote, whichever is taller -- the same
// geometry SourceCell's constraints produce, Dynamic Type
// included); app rows keep automatic dimension.
- (CGFloat)tableView:(UITableView *)view
    heightForRowAtIndexPath:(NSIndexPath *)path {
    // Pair cards are exactly 60 tall with 4+4 insets; exact
    // height avoids automatic-dimension measurement per row.
    if (self.appPage) return 68;
    if (!self.showsSources)
        return UITableViewAutomaticDimension;
    UIFont *name = [UIFont preferredFontForTextStyle:
        UIFontTextStyleHeadline];
    UIFont *count = [UIFont preferredFontForTextStyle:
        UIFontTextStyleFootnote];
    CGFloat text = 12 + name.lineHeight + 3 + count.lineHeight + 12;
    return MAX(78, ceil(text)) + 8;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)view {
    return self.showsSources ? (NSInteger)self.sections.count : 1;
}
- (NSInteger)tableView:(UITableView *)view numberOfRowsInSection:(NSInteger)section {
    if (section != 0 && !self.showsSources) return 0;
    if (self.appPage) return (NSInteger)((self.pairApps.count + 1) / 2);
    if (self.showsSources)
        return (section >= 0 && section < (NSInteger)self.sections.count) ? 1 : 0;
    return (NSInteger)self.rows.firstObject.count;
}
- (NSString *)tableView:(UITableView *)view titleForFooterInSection:(NSInteger)section {
    if (self.showsSources) return nil;
    NSInteger last = [self numberOfSectionsInTableView:view] - 1;
    return (section >= 0 && section == last) ? self.footer : nil;
}
- (UITableViewCell *)tableView:(UITableView *)view cellForRowAtIndexPath:(NSIndexPath *)path {
    if (self.appPage) {
        LCSVPairCell *cell = [view dequeueReusableCellWithIdentifier:@"pair" forIndexPath:path];
        NSUInteger i = path.row > 0 ? (NSUInteger)path.row * 2 : 0;
        LCSVApp *left = i < self.pairApps.count ? self.pairApps[i] : nil;
        LCSVApp *right = i + 1 < self.pairApps.count ? self.pairApps[i + 1] : nil;
        __weak LCSVBrowser *weakSelf = self;
        cell.onTap = ^(LCSVApp *app){ [weakSelf presentDetail:app]; };
        cell.onInstall = ^(LCSVApp *app){ [weakSelf install:app]; };
        NSArray *leftVersions = [self installedForApp:left];
        NSArray *rightVersions = [self installedForApp:right];
        BOOL leftUpdate = LCSVHasUpdate(left, leftVersions);
        BOOL rightUpdate = LCSVHasUpdate(right, rightVersions);
        [cell showLeft:left right:right
            leftAction:[self actionForApp:left update:leftUpdate versions:leftVersions]
            rightAction:[self actionForApp:right update:rightUpdate versions:rightVersions]
            leftEnabled:[self enabledForApp:left update:leftUpdate versions:leftVersions]
            rightEnabled:[self enabledForApp:right update:rightUpdate versions:rightVersions]
            leftMeta:[self metaForApp:left] rightMeta:[self metaForApp:right]
            leftProgress:[self progressForApp:left]
            rightProgress:[self progressForApp:right]];
        return cell;
    }
    // ---------- 源列表：每源一块胶囊组 ----------
    if (self.showsSources) {
        LCSVSourceCell *cell = [view dequeueReusableCellWithIdentifier:@"source" forIndexPath:path];
        NSInteger index = path.section;
        NSString *url = (index >= 0 && index < (NSInteger)self.sections.count)
            ? self.sections[index] : nil;
        NSDictionary *source = url ? self.sourceRows[url] : nil;
        BOOL enabled = [self isSourceEnabled:url];
        NSString *status = source[@"status"];
        if (!enabled) status = @"已停用";
        else if (!status.length) status = @"正在读取…";
        [cell showName:source[@"name"] status:status iconURL:source[@"icon"]];
        cell.toggle.on = enabled;
        cell.groupIcon = (NSURL *)source[@"icon"];
        cell.groupSourceKey = url;
        cell.handleView.tag = index;
        if (cell.handleView.gestureRecognizers.count == 0) {
            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragHandle:)];
            // Batch480: the handle pan wins over table
            // scrolling and receives its touches at once, so
            // grabbing the handle drags the row instead of
            // scrolling the list or firing the long-press.
            pan.maximumNumberOfTouches = 1;
            pan.cancelsTouchesInView = YES;
            pan.delaysTouchesBegan = NO;
            pan.delaysTouchesEnded = NO;
            pan.delegate = self;
            [cell.handleView addGestureRecognizer:pan];
            [view.panGestureRecognizer requireGestureRecognizerToFail:pan];
            if (self.sourceLongPressRecognizer)
                [self.sourceLongPressRecognizer requireGestureRecognizerToFail:pan];
        }
        // Batch491: no front delete badge; edit-mode delete
        // is the trailing swipe action below (built-in source
        // gets no swipe action there).
        [cell setManaging:self.managing];
        __weak LCSVBrowser *weakSelf = self;
        cell.onToggle = ^(BOOL on) { [weakSelf setSourceEnabled:on forURL:url]; };
        return cell;
    }

    // ---------- 应用行（搜索 / 更新） ----------
    NSArray<LCSVApp *> *apps = self.rows.firstObject ?: @[];
    LCSVApp *app = (path.section == 0 && path.row >= 0 &&
                    path.row < (NSInteger)apps.count) ? apps[path.row] : nil;
    LCSVAppCell *cell = [view dequeueReusableCellWithIdentifier:@"app" forIndexPath:path];
    if (!app) return cell;
    NSArray *versions = [self installedForApp:app];
    BOOL update = LCSVHasUpdate(app, versions);
    // Batch416: update rows plain background, no icon tint.
    cell.plainGroupBackground = self.updatesPage;
    if (cell.plainGroupBackground) {
        cell.groupIcon = nil; cell.groupSourceKey = nil;
    } else {
        cell.groupIcon = app.icon; cell.groupSourceKey = app.bundleID;
    }
    cell.displayNameOverride = nil;
    cell.iconOverride = nil;
    __weak LCSVBrowser *weakSelf = self;
    [cell showApp:app installed:versions update:update
            title:[self actionForApp:app update:update versions:versions]
          enabled:[self enabledForApp:app update:update versions:versions]
         progress:[self progressForApp:app]
          failure:[self failureForApp:app]
          install:^(LCSVApp *selected) { [weakSelf install:selected]; }];
    return cell;
}
- (void)tableView:(UITableView *)view didEndDisplayingCell:(UITableViewCell *)cell
    forRowAtIndexPath:(NSIndexPath *)path {
    // Pair-card icons cancel as soon as the row leaves the
    // screen; app cells already cancel in prepareForReuse.
    if ([cell isKindOfClass:LCSVPairCell.class])
        [(LCSVPairCell *)cell prepareForReuse];
}
- (void)tableView:(UITableView *)view didSelectRowAtIndexPath:(NSIndexPath *)path {
    [view deselectRowAtIndexPath:path animated:YES];
    if (self.showsSources) {
        // Batch398 (user: 源链接点击进入应用功能全删,这里只有
        // 显示源的功能): tapping a source does nothing -- no
        // push into its apps, no disabled alert, no rename.
        // Apps are reached only via the sliding source group;
        // share/rename via long-press, delete/reorder via 编辑.
        return;
    }
    if (self.appPage) return;   // 两列卡片自带点击
    NSArray<LCSVApp *> *apps = self.rows.firstObject ?: @[];
    if (path.section != 0 || path.row < 0 || path.row >= (NSInteger)apps.count) return;
    LCSVApp *app = apps[path.row];

    // Batch416 (user: 点击显示这个删除,也是弹出详情页): the old
    // info alert is deleted whole; every app row (source detail,
    // updates, search) pops the same detail drawer as the app page.
    [self presentDetail:app];
}

#pragma mark - 应用详情页

// Batch414: the dim mask is its own full-screen view that fades in place;
// only the drawer slides. The page itself is presented without a system
// transition, so no mask edge ever sweeps across the list behind it.
- (void)dismissDetailDrawer:(UIViewController *)detail completion:(void (^)(void))completion {
    if (!detail) { if (completion) completion(); return; }
    if (detail == self.detailVC) {
        for (LCSVIconView *shot in self.detailShotViews) [shot cancelLoad];
        self.detailShotViews = nil;
        self.detailShotURLs = nil;
        self.detailShotsLoaded = nil;
        self.detailHistoryEntries = nil;
        self.detailHistoryBuilt = NO;
        self.detailVC = nil;
        self.detailApp = nil;
        self.detailInstallButton = nil;
        self.detailHistoryScroll = nil;
        self.detailHistoryStack = nil;
        self.detailHistoryTitle = nil;
    }
    UIView *dim = [detail.view viewWithTag:71401];
    UIView *drawer = [detail.view viewWithTag:71402];
    if (!drawer) { [detail dismissViewControllerAnimated:NO completion:completion]; return; }
    [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        dim.alpha = 0;
        drawer.transform = CGAffineTransformMakeTranslation(0, drawer.bounds.size.height);
    } completion:^(BOOL done) {
        [detail dismissViewControllerAnimated:NO completion:completion];
    }];
}
// Batch424: detail install button follows progress live
// (was a static snapshot from presentation time).
- (void)refreshDetailButton {
    UIButton *install = self.detailInstallButton;
    LCSVApp *app = self.detailApp;
    if (!install || !app) return;
    NSArray *versions = [self installedForApp:app];
    BOOL update = LCSVHasUpdate(app, versions);
    BOOL pending = update && ![LCSVAppUpdater.shared canPrepareUpdate:app];
    NSDictionary *progress = [self progressForApp:app];
    // Batch526: state text on a state-coloured pill;
    // progress keeps percent text on the same pill.
    NSString *action = pending ? @"待重启"
        : (versions.count ? (update ? @"更新" : @"已安装") : @"安装");
    [install setImage:nil forState:UIControlStateNormal];
    if (progress) {
        double f = [progress[@"fraction"] doubleValue];
        [install setTitle:(f >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)lround(MIN(1, f) * 100)]
                                  : (progress[@"stage"] ?: @"处理中"))
                 forState:UIControlStateNormal];
    } else {
        [install setTitle:action forState:UIControlStateNormal];
    }
    install.accessibilityLabel = action;
    install.enabled = !progress && !pending && (update || !versions.count) &&
        app.download != nil;
    UIColor *state = pending ? UIColor.systemGrayColor
        : (versions.count ? (update ? UIColor.systemOrangeColor : UIColor.systemGreenColor)
                          : UIColor.systemBlueColor);
    install.backgroundColor = state;
    install.layer.cornerRadius = 19;
    install.clipsToBounds = YES;
    install.tintColor = UIColor.whiteColor;
    [install setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [install setTitleColor:UIColor.whiteColor forState:UIControlStateDisabled];
}

- (void)presentDetail:(LCSVApp *)app {
    // Batch424: no duplicate drawers, nil app cannot crash.
    if (!app || self.detailVC || self.presentedViewController) return;

    UIViewController *detail = [UIViewController new];
    detail.view.backgroundColor = UIColor.clearColor;
    UIView *dim = [UIView new];
    dim.tag = 71401;
    dim.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.35];
    dim.alpha = 0;
    dim.translatesAutoresizingMaskIntoConstraints = NO;
    [detail.view addSubview:dim];
    [NSLayoutConstraint activateConstraints:@[
        [dim.leadingAnchor constraintEqualToAnchor:detail.view.leadingAnchor],
        [dim.trailingAnchor constraintEqualToAnchor:detail.view.trailingAnchor],
        [dim.topAnchor constraintEqualToAnchor:detail.view.topAnchor],
        [dim.bottomAnchor constraintEqualToAnchor:detail.view.bottomAnchor]
    ]];
    UIView *drawer = [UIView new];
    drawer.tag = 71402;
    drawer.backgroundColor = UIColor.systemGroupedBackgroundColor;
    drawer.layer.cornerRadius = 28; drawer.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner; drawer.clipsToBounds = YES;
    drawer.translatesAutoresizingMaskIntoConstraints = NO;
    drawer.layer.borderWidth = 1; drawer.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.7].CGColor;
    [detail.view addSubview:drawer];
    [NSLayoutConstraint activateConstraints:@[
        [drawer.leadingAnchor constraintEqualToAnchor:detail.view.leadingAnchor],
        [drawer.trailingAnchor constraintEqualToAnchor:detail.view.trailingAnchor],
        // Batch426: detail drawer restored to the pre-424
        // layout the user had (fixed 200 from top).
        [drawer.topAnchor constraintEqualToAnchor:detail.view.topAnchor constant:200],
        [drawer.bottomAnchor constraintEqualToAnchor:detail.view.bottomAnchor]
    ]];
    UIView *grabber = [UIView new];
    grabber.backgroundColor = [UIColor colorWithWhite:0.75 alpha:1]; grabber.layer.cornerRadius = 2.5;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    [drawer addSubview:grabber];
    [NSLayoutConstraint activateConstraints:@[
        [grabber.centerXAnchor constraintEqualToAnchor:drawer.centerXAnchor],
        [grabber.topAnchor constraintEqualToAnchor:drawer.topAnchor constant:8],
        [grabber.widthAnchor constraintEqualToConstant:56],
        [grabber.heightAnchor constraintEqualToConstant:5]
    ]];
    UIView *dragArea = [UIView new]; dragArea.translatesAutoresizingMaskIntoConstraints = NO;
    [drawer addSubview:dragArea];
    [NSLayoutConstraint activateConstraints:@[
        [dragArea.leadingAnchor constraintEqualToAnchor:drawer.leadingAnchor],
        [dragArea.trailingAnchor constraintEqualToAnchor:drawer.trailingAnchor],
        [dragArea.topAnchor constraintEqualToAnchor:drawer.topAnchor],
        [dragArea.heightAnchor constraintEqualToConstant:40]
    ]];
    [dragArea addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragDetail:)]];
    UITapGestureRecognizer *dimTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissDetail:)];
    [dim addGestureRecognizer:dimTap];
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [drawer addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:drawer.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:drawer.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:drawer.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:drawer.bottomAnchor]
    ]];
    LCSVIconView *icon = [LCSVIconView new];
    icon.contentMode = UIViewContentModeScaleAspectFit; icon.layer.cornerRadius = 29; icon.clipsToBounds = YES;
    NSString *customIcon = app.bundleID.length ? [NSUserDefaults.standardUserDefaults stringForKey:[@"SimpleCustomIcon." stringByAppendingString:app.bundleID]] : nil;
    [icon load:customIcon.length ? [NSURL URLWithString:customIcon] : app.icon placeholder:@"app"];
    UILabel *name = [UILabel new];
    NSString *customName = app.bundleID.length ? [NSUserDefaults.standardUserDefaults stringForKey:[@"SimpleCustomName." stringByAppendingString:app.bundleID]] : nil;
    name.text = customName.length ? customName : app.name; name.font = [UIFont boldSystemFontOfSize:26]; name.numberOfLines = 0;
    UILabel *dev = [UILabel new]; dev.text = [NSString stringWithFormat:@"开发者：%@", app.developer.length ? app.developer : @"未知"];
    dev.font = [UIFont systemFontOfSize:15]; dev.textColor = UIColor.secondaryLabelColor;
    UIButton *install = [UIButton buttonWithType:UIButtonTypeSystem];
    install.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    // Batch526: text pill, same 80x38 as 历史.
    [install.widthAnchor constraintEqualToConstant:80].active = YES;
    [install.heightAnchor constraintEqualToConstant:38].active = YES;
    [install addTarget:self action:@selector(detailInstall:) forControlEvents:UIControlEventTouchUpInside];
    self.detailApp = app;
    self.detailInstallButton = install;
    [self refreshDetailButton];
    UIButton *historyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [historyButton setTitle:@"历史" forState:UIControlStateNormal];
    historyButton.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    historyButton.layer.cornerRadius = 19;
    [historyButton.widthAnchor constraintEqualToConstant:80].active = YES;
    [historyButton.heightAnchor constraintEqualToConstant:38].active = YES;
    [historyButton addTarget:self action:@selector(toggleHistory:) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[historyButton, install]];
    actions.spacing = 12;
    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[name, dev, actions]];
    right.axis = UILayoutConstraintAxisVertical; right.spacing = 8; right.alignment = UIStackViewAlignmentLeading;
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[icon, right]];
    header.spacing = 16; header.alignment = UIStackViewAlignmentCenter;
    // Batch426: 版本/大小/更新日期 restored to pre-424
    // 上二下一 (版本+大小 one row, 更新日期 full row below).
    UIStackView *info = [UIStackView new]; info.axis = UILayoutConstraintAxisVertical; info.spacing = 10;
    UIStackView *infoRow = [UIStackView new]; infoRow.spacing = 12; infoRow.distribution = UIStackViewDistributionFillEqually;
    [info addArrangedSubview:infoRow];
    // Formatters cached (keyed by locale) instead of built
    // per detail presentation.
    static NSDateFormatter *dateFormatter;
    static NSByteCountFormatter *byteFormatter;
    static NSString *formatterLocale;
    NSString *localeID = NSLocale.currentLocale.localeIdentifier;
    if (![formatterLocale isEqualToString:localeID]) {
        formatterLocale = [localeID copy];
        dateFormatter = [NSDateFormatter new];
        dateFormatter.dateStyle = NSDateFormatterMediumStyle;
        dateFormatter.timeStyle = NSDateFormatterNoStyle;
        byteFormatter = [NSByteCountFormatter new];
        byteFormatter.countStyle = NSByteCountFormatterCountStyleFile;
    }
    NSString *date = app.updateDate ? [dateFormatter stringFromDate:app.updateDate] : @"未知";
    NSString *sizeText = app.size ? [byteFormatter stringFromByteCount:app.size.longLongValue] : @"未知";
    for (NSArray *pair in @[@[[app displayVersion] ?: @"未知", @"版本"], @[sizeText, @"大小"], @[date, @"更新日期"]]) {
        UILabel *card = [UILabel new];
        card.text = [NSString stringWithFormat:@" %@ %@ ", pair[1], pair[0]];
        card.font = [UIFont boldSystemFontOfSize:17]; card.textAlignment = NSTextAlignmentCenter; card.adjustsFontSizeToFitWidth = YES; card.minimumScaleFactor = 0.7; card.numberOfLines = 1; [card setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal]; [card setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        card.backgroundColor = UIColor.whiteColor; card.layer.borderWidth = 1; card.layer.borderColor = [UIColor colorWithWhite:.85 alpha:1].CGColor; card.textColor = UIColor.blackColor;
        card.layer.cornerRadius = 19; card.clipsToBounds = YES;
        [card.heightAnchor constraintEqualToConstant:38].active = YES;
        if ([pair[1] isEqual:@"更新日期"]) [info addArrangedSubview:card]; else [infoRow addArrangedSubview:card];
    }
    UILabel *historyTitle = [UILabel new]; historyTitle.text = @"历史版本"; historyTitle.font = [UIFont boldSystemFontOfSize:26];
    UIStackView *historyStack = [UIStackView new]; historyStack.axis = UILayoutConstraintAxisVertical; historyStack.spacing = 8;
    NSMutableArray *oldVersions = [NSMutableArray array];
    for (id raw in app.history) {
        if (![raw isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *entry = raw;
        if (![entry[@"version"] isKindOfClass:NSString.class] ||
            ![entry[@"url"] isKindOfClass:NSURL.class]) continue;
        if (![entry[@"version"] isEqual:[app displayVersion]]) [oldVersions addObject:entry];
    }
    // History buttons are built on first 历史 tap, not on
    // every detail presentation (long histories were dozens
    // of buttons nobody opened).
    self.detailHistoryEntries = oldVersions;
    self.detailHistoryBuilt = NO;
    historyStack.hidden = YES; historyTitle.hidden = YES;
    self.detailHistoryStack = historyStack;
    self.detailHistoryTitle = historyTitle;
    UILabel *notesTitle = [UILabel new]; notesTitle.text = @"更新内容"; notesTitle.font = [UIFont boldSystemFontOfSize:20];
    UILabel *notes = [UILabel new]; notes.text = app.releaseNotes.length ? LCSVStripMarkdown(app.releaseNotes) : @"无";
    notes.font = [UIFont systemFontOfSize:16]; notes.numberOfLines = 0;
    UILabel *descTitle = [UILabel new]; descTitle.text = @"描述"; descTitle.font = [UIFont boldSystemFontOfSize:20];
    UILabel *desc = [UILabel new]; desc.text = LCSVStripMarkdown(app.fullDescription.length ? app.fullDescription : app.summary);
    desc.font = [UIFont systemFontOfSize:16]; desc.numberOfLines = 0;
    UIScrollView *shots = [UIScrollView new]; shots.showsHorizontalScrollIndicator = NO;
    shots.delegate = self; shots.tag = 71403;
    UIStackView *shotStack = [UIStackView new]; shotStack.spacing = 12;
    shotStack.translatesAutoresizingMaskIntoConstraints = NO;
    [shots addSubview:shotStack];
    [NSLayoutConstraint activateConstraints:@[
        [shotStack.leadingAnchor constraintEqualToAnchor:shots.contentLayoutGuide.leadingAnchor],
        [shotStack.trailingAnchor constraintEqualToAnchor:shots.contentLayoutGuide.trailingAnchor],
        [shotStack.topAnchor constraintEqualToAnchor:shots.contentLayoutGuide.topAnchor],
        [shotStack.bottomAnchor constraintEqualToAnchor:shots.contentLayoutGuide.bottomAnchor],
        [shotStack.heightAnchor constraintEqualToAnchor:shots.frameLayoutGuide.heightAnchor]
    ]];
    // Screenshot views are created (layout identical) but
    // only the initially visible ones load; the rest load
    // as they scroll into view. fullResolution stays YES:
    // NO would route screenshots into the icon disk cache.
    NSMutableArray *shotViews = [NSMutableArray new];
    NSMutableArray *shotURLs = [NSMutableArray new];
    for (id rawURL in app.screenshots) {
        if (![rawURL isKindOfClass:NSURL.class]) continue;
        NSURL *url = rawURL;
        LCSVIconView *shot = [LCSVIconView new];
        shot.fullResolution = YES; shot.userInteractionEnabled = YES;
        shot.contentMode = UIViewContentModeScaleAspectFit; shot.layer.cornerRadius = 14; shot.clipsToBounds = YES;
        objc_setAssociatedObject(shot, "shotURL", url, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [shot addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(previewShot:)]];
        [shot.widthAnchor constraintEqualToConstant:180].active = YES;
        [shot.heightAnchor constraintEqualToConstant:390].active = YES;
        [shotStack addArrangedSubview:shot];
        [shotViews addObject:shot];
        [shotURLs addObject:url];
    }
    self.detailShotViews = shotViews;
    self.detailShotURLs = shotURLs;
    self.detailShotsLoaded = [NSMutableIndexSet new];
    [self lcsv_loadVisibleShots:shots];
    [shots.heightAnchor constraintEqualToConstant:app.screenshots.count ? 390 : 0].active = YES;
    UIScrollView *historyScroll = [UIScrollView new]; historyScroll.showsVerticalScrollIndicator = YES; historyStack.translatesAutoresizingMaskIntoConstraints = NO; [historyScroll addSubview:historyStack]; [NSLayoutConstraint activateConstraints:@[[historyStack.leadingAnchor constraintEqualToAnchor:historyScroll.contentLayoutGuide.leadingAnchor],[historyStack.trailingAnchor constraintEqualToAnchor:historyScroll.contentLayoutGuide.trailingAnchor],[historyStack.topAnchor constraintEqualToAnchor:historyScroll.contentLayoutGuide.topAnchor],[historyStack.bottomAnchor constraintEqualToAnchor:historyScroll.contentLayoutGuide.bottomAnchor],[historyStack.widthAnchor constraintEqualToAnchor:historyScroll.frameLayoutGuide.widthAnchor]]]; [historyScroll.heightAnchor constraintEqualToConstant:180].active = YES; historyScroll.hidden = YES; self.detailHistoryScroll = historyScroll; UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[header, historyTitle, historyScroll, info, shots, notesTitle, notes, descTitle, desc]];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-40],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32],
        [icon.widthAnchor constraintEqualToConstant:96], [icon.heightAnchor constraintEqualToConstant:96],
        [install.widthAnchor constraintEqualToConstant:80], [install.heightAnchor constraintEqualToConstant:38]
    ]];
    LCSVGlassView *topBlur = LCSVMakeGlass(28); topBlur.lcdPopupFrost = YES; topBlur.lcdGradientFade = YES; topBlur.translatesAutoresizingMaskIntoConstraints = NO; [drawer addSubview:topBlur]; [NSLayoutConstraint activateConstraints:@[[topBlur.leadingAnchor constraintEqualToAnchor:drawer.leadingAnchor],[topBlur.trailingAnchor constraintEqualToAnchor:drawer.trailingAnchor],[topBlur.topAnchor constraintEqualToAnchor:drawer.topAnchor],[topBlur.heightAnchor constraintEqualToConstant:28]]]; [drawer bringSubviewToFront:dragArea]; [drawer bringSubviewToFront:grabber]; self.detailVC = detail; [self trackApps:@[app]];
    detail.modalPresentationStyle = UIModalPresentationOverFullScreen;
    drawer.transform = CGAffineTransformMakeTranslation(0, UIScreen.mainScreen.bounds.size.height);
    __weak UIView *weakDim = dim;
    __weak UIView *weakDrawer = drawer;
    [self presentViewController:detail animated:NO completion:^{
        [UIView animateWithDuration:0.32 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            weakDim.alpha = 1;
            weakDrawer.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

- (void)detailInstall:(UIButton *)sender {
    UIViewController *detail = self.detailVC;
    LCSVApp *app = self.detailApp;
    if (!app) return;
    __weak LCSVBrowser *weakSelf = self;
    if (detail) [self dismissDetailDrawer:detail completion:^{ [weakSelf install:app]; }];
    else [self install:app];
}
- (void)previewShot:(UITapGestureRecognizer *)sender {
    NSURL *url = objc_getAssociatedObject(sender.view, "shotURL");
    UIViewController *host = self.detailVC;
    // Batch424: one preview at a time, from the drawer only.
    if (![url isKindOfClass:NSURL.class] || !host || host.presentedViewController) return;
    UIViewController *preview = [UIViewController new];
    preview.view.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.35];
    LCSVGlassView *previewBlur = LCSVMakeGlass(0);
    previewBlur.translatesAutoresizingMaskIntoConstraints = NO; [preview.view addSubview:previewBlur];
    [NSLayoutConstraint activateConstraints:@[[previewBlur.leadingAnchor constraintEqualToAnchor:preview.view.leadingAnchor],[previewBlur.trailingAnchor constraintEqualToAnchor:preview.view.trailingAnchor],[previewBlur.topAnchor constraintEqualToAnchor:preview.view.topAnchor],[previewBlur.bottomAnchor constraintEqualToAnchor:preview.view.bottomAnchor]]];
    LCSVIconView *image = [LCSVIconView new]; image.fullResolution = YES;
    image.contentMode = UIViewContentModeScaleAspectFit; image.layer.cornerRadius = 16; image.clipsToBounds = YES; image.translatesAutoresizingMaskIntoConstraints = NO;
    [preview.view addSubview:image];
    [NSLayoutConstraint activateConstraints:@[
        [image.leadingAnchor constraintEqualToAnchor:preview.view.leadingAnchor constant:48],
        [image.trailingAnchor constraintEqualToAnchor:preview.view.trailingAnchor constant:-48],
        [image.topAnchor constraintEqualToAnchor:preview.view.safeAreaLayoutGuide.topAnchor constant:48],
        [image.bottomAnchor constraintEqualToAnchor:preview.view.safeAreaLayoutGuide.bottomAnchor constant:-48]
    ]];
    [image load:url placeholder:@"photo"];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:36 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    close.tintColor = UIColor.whiteColor; close.translatesAutoresizingMaskIntoConstraints = NO;
    [close addTarget:self action:@selector(closePreview:) forControlEvents:UIControlEventTouchUpInside];
    [preview.view addSubview:close];
    [NSLayoutConstraint activateConstraints:@[
        [close.bottomAnchor constraintEqualToAnchor:image.topAnchor constant:-4],
        [close.trailingAnchor constraintEqualToAnchor:image.trailingAnchor],
        [close.widthAnchor constraintEqualToConstant:44],
        [close.heightAnchor constraintEqualToConstant:44]
    ]];
    preview.modalPresentationStyle = UIModalPresentationOverFullScreen; preview.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    // Batch424: no associated-object retain of the preview
    // on its own view/button (that was a retain cycle).
    [preview.view addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissPreview:)]];
    [host presentViewController:preview animated:YES completion:nil];
}
- (UIViewController *)lcsv_viewControllerForView:(UIView *)view {
    for (UIResponder *r = view; r; r = r.nextResponder)
        if ([r isKindOfClass:UIViewController.class]) return (UIViewController *)r;
    return nil;
}
- (void)closePreview:(UIButton *)sender {
    [[self lcsv_viewControllerForView:sender] dismissViewControllerAnimated:YES completion:nil];
}
- (void)dismissPreview:(UITapGestureRecognizer *)sender {
    [[self lcsv_viewControllerForView:sender.view] dismissViewControllerAnimated:YES completion:nil];
}
- (void)dragDetail:(UIPanGestureRecognizer *)sender {
    UIView *drawer = sender.view.superview;
    if (!drawer.superview || !self.detailVC) return;
    UIView *dim = [drawer.superview viewWithTag:71401];
    CGFloat y = MAX(0, [sender translationInView:drawer.superview].y);
    if (sender.state == UIGestureRecognizerStateChanged) {
        drawer.transform = CGAffineTransformMakeTranslation(0, y);
        dim.alpha = MAX(0, MIN(1, 1 - y / 360.0));
    } else if (sender.state == UIGestureRecognizerStateEnded || sender.state == UIGestureRecognizerStateCancelled) {
        if (y > 120 || [sender velocityInView:drawer.superview].y > 800) {
            [self dismissDetailDrawer:self.detailVC completion:nil];
        } else {
            [UIView animateWithDuration:0.25 animations:^{ drawer.transform = CGAffineTransformIdentity; dim.alpha = 1; }];
        }
    }
}
- (void)dismissDetail:(UITapGestureRecognizer *)sender {
    [self dismissDetailDrawer:self.detailVC completion:nil];
}
- (void)lcsv_loadVisibleShots:(UIScrollView *)shots {
    if (!self.detailShotViews.count) return;
    // Visible window plus one shot of lookahead each side.
    // Before first layout bounds are zero; load the first
    // three (what a phone-width drawer shows).
    CGFloat width = shots.bounds.size.width;
    CGFloat left = shots.contentOffset.x - 192;
    CGFloat right = shots.contentOffset.x + (width > 0 ? width : 384) + 192;
    for (NSUInteger i = 0; i < self.detailShotViews.count; i++) {
        if ([self.detailShotsLoaded containsIndex:i]) continue;
        CGFloat x = i * 192;   // 180 wide + 12 spacing
        if (x + 180 < left || x > right) continue;
        [self.detailShotsLoaded addIndex:i];
        [self.detailShotViews[i] load:self.detailShotURLs[i] placeholder:@"photo"];
    }
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView.tag == 71403) [self lcsv_loadVisibleShots:scrollView];
}
- (void)toggleHistory:(UIButton *)sender {
    UIScrollView *scroll = self.detailHistoryScroll;
    if (!scroll) return;
    if (!self.detailHistoryBuilt) {
        self.detailHistoryBuilt = YES;
        UIStackView *historyStack = self.detailHistoryStack;
        for (NSDictionary *entry in self.detailHistoryEntries) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            [button setTitle:[NSString stringWithFormat:@"%@ 下载", entry[@"version"]] forState:UIControlStateNormal];
            button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
            objc_setAssociatedObject(button, "url", entry[@"url"], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [button addTarget:self action:@selector(historyDownload:) forControlEvents:UIControlEventTouchUpInside];
            [historyStack addArrangedSubview:button];
        }
        if (!self.detailHistoryEntries.count) { UILabel *empty = [UILabel new]; empty.text = @"没有历史版本"; empty.textColor = UIColor.secondaryLabelColor; [historyStack addArrangedSubview:empty]; }
    }
    scroll.hidden = !scroll.hidden;
    self.detailHistoryStack.hidden = scroll.hidden;
    self.detailHistoryTitle.hidden = scroll.hidden;
}
- (void)historyDownload:(UIButton *)sender {
    NSURL *url = objc_getAssociatedObject(sender, "url");
    if (![url isKindOfClass:NSURL.class]) return;
    // Batch421 (user: 历史版本选择后全后台自动安装,装完自动
    // 清理安装包): download once here with row progress, then
    // hand the local IPA to the host from SimpleInstalls
    // (Batch423: Inbox creation had no permission). Drawer closes first so the
    // progress is visible in the list and colours don't flip.
    UIViewController *presented = self.detailVC;
    LCSVApp *app = self.detailApp;
    if (!app) return;
    NSString *label = [NSString stringWithFormat:@"%@ %@", app.name ?: @"",
                       [sender titleForState:UIControlStateNormal] ?: @""];
    [self trackApps:@[app]];
    void (^begin)(void) = ^{
        [LCSVAppUpdater.shared installApp:app downloadURL:url label:label];
    };
    if (presented) [self dismissDetailDrawer:presented completion:begin];
    else begin();
}
- (void)install:(LCSVApp *)app {
    if (!app) return;
    [self trackApps:@[app]];
    NSArray *installed = app.bundleID.length
        ? LCSVStore.shared.installed[app.bundleID] : nil;
    if (!installed.count) installed = [self installedForApp:app];
    if (installed.count) {
        if (app.download && LCSVHasUpdate(app, installed) &&
            [LCSVAppUpdater.shared canPrepareUpdate:app])
            [LCSVAppUpdater.shared start:@[app]];
        return;
    }
    // Batch421: new installs download here once with row
    // progress, then the local IPA goes to the host.
    if (!LCSVStore.shared.isScanningInstalled && app.download)
        [LCSVAppUpdater.shared installApp:app downloadURL:app.download label:app.name ?: @""];
}
#pragma mark - 编辑 / 删除

- (BOOL)tableView:(UITableView *)view canEditRowAtIndexPath:(NSIndexPath *)path {
    if (!self.showsSources || !self.managing) return NO;
    // Batch418: built-in source cannot be deleted.
    if (path.section < 0 || path.section >= (NSInteger)self.sections.count) return NO;
    return ![LCSVStore isBuiltinAddress:self.sections[path.section]];
}
- (UITableViewCellEditingStyle)tableView:(UITableView *)view editingStyleForRowAtIndexPath:(NSIndexPath *)path { return UITableViewCellEditingStyleNone; }
- (BOOL)tableView:(UITableView *)view canMoveRowAtIndexPath:(NSIndexPath *)path { return NO; }
- (UISwipeActionsConfiguration *)tableView:(UITableView *)view trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)path {
    if (!self.showsSources || !self.managing) return nil;
    NSInteger index = path.section;
    if (index < 0 || index >= (NSInteger)self.sections.count) return nil;
    NSString *url = self.sections[index];
    if ([LCSVStore isBuiltinAddress:url]) return nil;   // Batch418: built-in, no delete

    __weak LCSVBrowser *weakSelf = self;
    UIContextualAction *delete = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"删除" handler:^(UIContextualAction *action, UIView *sourceView, void (^completion)(BOOL)) {
        completion(NO);
        LCSVBrowser *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.presentedViewController) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"删除这个源？" message:[strongSelf nameForSource:url] preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [LCSVStore.shared remove:url];
            [weakSelf rebuild];
        }]];
        [strongSelf presentViewController:alert animated:YES completion:nil];
    }];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration configurationWithActions:@[delete]];
    // Batch491: swipe reveals 删除, tap confirms in the
    // alert; a full swipe must not skip either step.
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
@end
