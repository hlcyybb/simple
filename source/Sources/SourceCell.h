#import <UIKit/UIKit.h>
#import "GroupCell.h"

/// 源列表的一行（单行胶囊组）。
@interface LCSVSourceCell : LCSVGroupCell

@property(nonatomic,strong,readonly) UISwitch *toggle;
/// 编辑态右侧的三道杠，拖动排序挂在它身上
@property(nonatomic,strong,readonly) UIView *handleView;
@property(nonatomic,copy) void (^onToggle)(BOOL enabled);

- (void)showName:(NSString *)name status:(NSString *)status iconURL:(NSURL *)iconURL;
/// Batch491: edit mode shows only the reorder handle; delete
/// is the table's trailing swipe action, no front badge.
- (void)setManaging:(BOOL)managing;

@end
