#import <UIKit/UIKit.h>

// Batch420 (user: 只缓存图标,没加载过的不缓存): only icons that
// have actually been shown touch the disk cache, keyed by URL.
// Screenshots are memory-only. Callers must only cache data that
// already decoded as an image; undecodable cached data must be
// invalidated so it is not served forever.
FOUNDATION_EXPORT NSData *LCSVCachedImageData(NSURL *url);
FOUNDATION_EXPORT void LCSVCacheImageData(NSData *data, NSURL *url);
FOUNDATION_EXPORT void LCSVInvalidateCachedImageData(NSURL *url);

/// 带持久化缓存与指纹兜底的取色：sourceKey 是稳定标识（源 URL / bundleID）。
/// 取色只用已落盘的图标缓存或已显示的图标（见 LCSVSeedGroupColors），
/// 绝不自行下载：没加载过的图标不缓存、不发网络请求。
/// 读盘/解码/算色全在后台；ready 只在算出新颜色时于主线程回调一次，
/// 失败/无缓存不回调，调用方保持兜底色，不会形成重试循环。
FOUNDATION_EXPORT UIColor *LCSVGroupBackgroundForSource(NSString *sourceKey, NSURL *icon, BOOL dark, void (^ready)(void));
FOUNDATION_EXPORT UIColor *LCSVGroupAccentForSource(NSString *sourceKey, NSURL *icon, BOOL dark, void (^ready)(void));
/// 用已经显示出来的图标在后台算好四种组合（深/浅 × 底色/强调色）入缓存，
/// ready 在主线程回调；图标为空或算不出颜色时不回调。
FOUNDATION_EXPORT void LCSVSeedGroupColors(UIImage *image, NSURL *icon, void (^ready)(void));
/// 图标边长按当前字体档位缩放（无障碍大字号时图标跟着变大）。
FOUNDATION_EXPORT CGFloat LCSVScaledSide(CGFloat base);

/// 胶囊组单元格基类：底色取色、圆角、字体缩放全都统一在这里。
/// 子类只要把自己的内容加到 cardView 上即可，不需要再画卡片背景。
@interface LCSVGroupCell : UITableViewCell

/// 真正的卡片容器：圆角、底色都画在它身上。
/// 子类把自己的内容加到这个 view 上（不是 contentView），卡片上下各留间距。
@property(nonatomic,strong,readonly) UIView *cardView;
/// 整组用来取色的图标（一般传这一组对应的源图标）
@property(nonatomic,strong) NSURL *groupIcon;
/// 稳定标识：源的地址或 App 的 bundleID。用来持久化取色结果，避免每次进入都从白色开始。
@property(nonatomic,copy) NSString *groupSourceKey;
/// 普通底色：不按图标取色渲染，用系统分组灰底（跟应用页两列卡一致）。
@property(nonatomic) BOOL plainGroupBackground;
/// 手动刷新底色（字体/外观变化、图标晚到时用）
- (void)refreshGroupAppearance;

@end
