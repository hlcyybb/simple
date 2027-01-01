#import "SourceCell.h"
#import "AppCell.h"

// Batch480: the reorder handle's touch area is much larger
// than the three-line glyph. The frame already spans the
// full card height (below); pointInside widens it further
// to the left so a finger landing beside the glyph still
// grabs the handle instead of falling through to the
// table's long-press.
@interface LCSVHandleView : UIImageView
@end
@implementation LCSVHandleView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled) return NO;
    CGRect area = CGRectInset(self.bounds, -24, 0);
    return CGRectContainsPoint(area, point);
}
@end

@implementation LCSVSourceCell {
    LCSVIconView *_icon;
    UILabel *_name, *_count;
    UISwitch *_toggle;
    UIStackView *_text, *_right;
    UIImageView *_handle;
    NSLayoutConstraint *_textToRight, *_textToHandle;
    NSLayoutConstraint *_iconWidth, *_iconHeight;
    BOOL _managing;
    NSUInteger _toggleGeneration;   // 换源/复用后旧的开关取色回调作废
    NSString *_appliedTintKey;      // 开关色已应用状态，同参数早退
    UIColor *_appliedTint;
    NSURL *_seededIconURL;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:identifier])) return nil;
    _icon = [LCSVIconView new];
    _icon.translatesAutoresizingMaskIntoConstraints = NO;
    _icon.contentMode = UIViewContentModeScaleAspectFit;
    _icon.layer.cornerRadius = 10;
    _icon.layer.cornerCurve = kCACornerCurveContinuous;
    _icon.clipsToBounds = YES;
    _iconWidth = [_icon.widthAnchor constraintEqualToConstant:LCSVScaledSide(52)];
    _iconHeight = [_icon.heightAnchor constraintEqualToConstant:LCSVScaledSide(52)];
    _iconWidth.active = YES;
    _iconHeight.active = YES;

    _name = [UILabel new];
    _name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _name.adjustsFontForContentSizeCategory = YES;
    _name.textColor = UIColor.labelColor;
    _name.numberOfLines = 1;   // Batch425: constant row height, no shift
    _name.lineBreakMode = NSLineBreakByTruncatingTail;
    // 关键：名字比开关“先让步”，长域名截断而不是把开关挤出去
    [_name setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    _count = [UILabel new];
    _count.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _count.adjustsFontForContentSizeCategory = YES;
    _count.textColor = UIColor.secondaryLabelColor;
    _count.numberOfLines = 1;
    [_count setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    _text = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _count]];
    _text.axis = UILayoutConstraintAxisVertical;
    _text.spacing = 3;
    _text.translatesAutoresizingMaskIntoConstraints = NO;

    _toggle = [UISwitch new];
    _toggle.translatesAutoresizingMaskIntoConstraints = NO;
    [_toggle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_toggle addTarget:self action:@selector(toggleChanged) forControlEvents:UIControlEventValueChanged];

    _right = [[UIStackView alloc] initWithArrangedSubviews:@[_toggle]];
    _right.axis = UILayoutConstraintAxisHorizontal;
    _right.alignment = UIStackViewAlignmentCenter;
    _right.spacing = 10;
    _right.translatesAutoresizingMaskIntoConstraints = NO;

    _handle = [[LCSVHandleView alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal"]];
    _handle.translatesAutoresizingMaskIntoConstraints = NO;
    _handle.tintColor = UIColor.tertiaryLabelColor;
    _handle.contentMode = UIViewContentModeCenter;
    _handle.userInteractionEnabled = YES;
    _handle.hidden = YES;

    [self.cardView addSubview:_icon];
    [self.cardView addSubview:_text];
    [self.cardView addSubview:_right];
    [self.cardView addSubview:_handle];

    _textToRight = [_text.trailingAnchor constraintEqualToAnchor:_right.leadingAnchor constant:-10];
    // Batch480: text keeps its old trailing position (card
    // trailing -60, as when the handle was 44 wide at -10);
    // the handle frame itself is now wider/taller for touch
    // only and must not squeeze the name.
    _textToHandle = [_text.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor constant:-60];
    _textToHandle.active = NO;

    [NSLayoutConstraint activateConstraints:@[
        [_icon.leadingAnchor constraintEqualToAnchor:self.cardView.layoutMarginsGuide.leadingAnchor],
        [_icon.centerYAnchor constraintEqualToAnchor:self.cardView.centerYAnchor],

        [_text.leadingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:12],
        [_text.topAnchor constraintEqualToAnchor:self.cardView.topAnchor constant:12],
        [_text.bottomAnchor constraintEqualToAnchor:self.cardView.bottomAnchor constant:-12],
        _textToRight,

        [_right.trailingAnchor constraintEqualToAnchor:self.cardView.layoutMarginsGuide.trailingAnchor],
        [_right.centerYAnchor constraintEqualToAnchor:self.cardView.centerYAnchor],

        // Batch480: full card height x 64 wide touch frame
        // (was 44x44); glyph stays centred at the same spot
        // (centre = card trailing -32, as before), and
        // pointInside adds 24pt more on the left.
        [_handle.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor],
        [_handle.topAnchor constraintEqualToAnchor:self.cardView.topAnchor],
        [_handle.bottomAnchor constraintEqualToAnchor:self.cardView.bottomAnchor],
        [_handle.widthAnchor constraintEqualToConstant:64],

        [self.cardView.heightAnchor constraintGreaterThanOrEqualToConstant:78]
    ]];

    return self;
}

- (UISwitch *)toggle { return _toggle; }
- (UIView *)handleView { return _handle; }

- (void)showName:(NSString *)name status:(NSString *)status iconURL:(NSURL *)iconURL {
    if (![_name.text isEqualToString:name]) _name.text = name;
    if (![_count.text isEqualToString:status]) _count.text = status;
    if (![_name.accessibilityLabel isEqualToString:name]) _name.accessibilityLabel = name;
    self.groupIcon = iconURL;

    __weak typeof(self) weakSelf = self;
    [_icon load:iconURL placeholder:@"books.vertical" completion:^(UIImage *image) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !image) return;
        if (![strongSelf.groupIcon isEqual:iconURL] &&
            strongSelf.groupIcon != iconURL) return;
        if ([strongSelf->_seededIconURL isEqual:iconURL]) return;
        strongSelf->_seededIconURL = iconURL;
        // 用已显示的图标后台算色（取色本身不下载、不落盘未加载图标）；
        // 算好后底色与开关一起按当前源刷新。
        LCSVSeedGroupColors(image, iconURL, ^{
            __strong typeof(weakSelf) cell = weakSelf;
            if (!cell) return;
            if (![cell.groupIcon isEqual:iconURL] &&
                cell.groupIcon != iconURL) return;
            [cell refreshGroupAppearance];
            [cell refreshToggleTintForce:YES];
        });
    }];
    [self refreshToggleTint];
}

/// 调用方在 showName: 之后才设 groupSourceKey/groupIcon 时，
/// 开关颜色必须跟着当前源走，不能停在上一源的颜色上。
- (void)setGroupSourceKey:(NSString *)groupSourceKey {
    if (self.groupSourceKey == groupSourceKey ||
        [self.groupSourceKey isEqualToString:groupSourceKey]) return;
    [super setGroupSourceKey:groupSourceKey];
    if (_toggle) [self refreshToggleTint];
}

- (void)setGroupIcon:(NSURL *)groupIcon {
    if (self.groupIcon == groupIcon ||
        [self.groupIcon isEqual:groupIcon]) return;
    [super setGroupIcon:groupIcon];
    if (_toggle) [self refreshToggleTint];
}

- (void)refreshToggleTint { [self refreshToggleTintForce:NO]; }
- (void)refreshToggleTintForce:(BOOL)force {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    NSString *sourceKey = self.groupSourceKey;
    NSURL *icon = self.groupIcon;
    NSString *appliedKey = [NSString stringWithFormat:@"%d|%@|%@",
        dark ? 1 : 0, sourceKey ?: @"", icon.absoluteString ?: @""];
    // 已应用同一状态且不是异步真色回调：不重复取色/写 Defaults。
    if (!force && [appliedKey isEqualToString:_appliedTintKey] && _appliedTint &&
        [_toggle.onTintColor isEqual:_appliedTint]) return;
    NSUInteger generation = ++_toggleGeneration;
    __weak typeof(self) weakSelf = self;
    _toggle.onTintColor = LCSVGroupAccentForSource(sourceKey, icon, dark, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_toggleGeneration != generation) return;
        if (![strongSelf.groupSourceKey isEqualToString:sourceKey] &&
            strongSelf.groupSourceKey != sourceKey) return;
        if (![strongSelf.groupIcon isEqual:icon] &&
            strongSelf.groupIcon != icon) return;
        [strongSelf refreshToggleTintForce:YES];
    });
    _appliedTintKey = appliedKey;
    _appliedTint = _toggle.onTintColor;
}

- (void)setManaging:(BOOL)managing {
    if (_managing == managing) return;
    _managing = managing;
    _right.hidden = managing;
    _handle.hidden = !managing;
    // Batch491: no layout animation here. This runs from
    // cellForRow / prepareForReuse on every reload, and
    // animating it replayed the pre-edit layout for 0.25s
    // (the reorder flash of the original content). The card
    // keeps full width in both modes now that the front
    // delete badge is deleted; delete is trailing swipe.
    if (managing) {
        _textToRight.active = NO;
        _textToHandle.active = YES;
        [self.cardView bringSubviewToFront:_handle];
    } else {
        _textToHandle.active = NO;
        _textToRight.active = YES;
    }
}

// Batch496 (user: 调节还是来回闪): the group cell dims
// its card to 0.85 while highlighted; during a reorder
// drag that made the dragged card translucent, so the
// neighbour showed through it as they crossed. Managing
// mode never dims.
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    if (_managing) {
        [super setHighlighted:NO animated:NO];
        self.cardView.alpha = 1.0;
        return;
    }
    [super setHighlighted:highlighted animated:animated];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.onToggle = nil;
    _toggleGeneration++;            // 在途开关取色回调作废
    [_icon cancelLoad];             // 取消旧任务、清旧图，复用不闪上一源
    _name.text = nil;
    _count.text = nil;
    _toggle.on = NO;
    _toggle.onTintColor = nil;      // 不带上一源的开关颜色复用
    _appliedTintKey = nil;
    _appliedTint = nil;
    _seededIconURL = nil;
    [self setManaging:NO];
}

- (void)toggleChanged {
    if (self.onToggle) self.onToggle(_toggle.isOn);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.preferredContentSizeCategory != self.traitCollection.preferredContentSizeCategory) {
        _iconWidth.constant = LCSVScaledSide(52);
        _iconHeight.constant = LCSVScaledSide(52);
    }
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self refreshToggleTint];
    }
}

@end
