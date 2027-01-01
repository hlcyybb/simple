#import <UIKit/UIKit.h>
#import "Catalog.h"
#import "Installed.h"
#import "GroupCell.h"

// Batch526 (user: 安装,已安装,更新改回文字加彩色底):
// state text on a state-coloured pill, no icon.

// Shared icon loading for source rows and application rows.
@interface LCSVIconView : UIImageView
@property(nonatomic) BOOL fullResolution;
- (void)load:(NSURL *)url placeholder:(NSString *)symbol;
/// 真图到位（含命中内存缓存）时在主线程回调，用来按图标取色。
/// 占位图、下载失败都不回调；失败后同一地址有冷却期，不会无间隔重试。
- (void)load:(NSURL *)url placeholder:(NSString *)symbol completion:(void (^)(UIImage *image))completion;
/// 取消在途任务并清掉图片/回调（单元格复用时用，防闪旧图、旧回调错位）。
- (void)cancelLoad;
@end

/// 普通列表行（搜索 / 全部应用 / 可更新）：图标 + 两行文字 + 胶囊按钮
@interface LCSVAppCell : LCSVGroupCell
/// 覆盖显示的名字 / 图标（源详情页支持自定义名称与自定义图标时用）
@property(nonatomic,copy) NSString *displayNameOverride;
@property(nonatomic,strong) NSURL *iconOverride;
// Batch421: progress = @{fraction, stage} or nil.
// Batch423: failure reason stays visible on the row.
- (void)showApp:(LCSVApp *)app installed:(NSArray<LCSVInstalledVersion *> *)installed
         update:(BOOL)update title:(NSString *)action enabled:(BOOL)enabled
       progress:(NSDictionary *)progress failure:(NSString *)failure
        install:(void (^)(LCSVApp *))install;
/// 进度 tick 只更新按钮标题/摘要行/进度条，不重配整行、不重载图标。
- (void)updateProgressOnly:(NSDictionary *)progress;
@end
