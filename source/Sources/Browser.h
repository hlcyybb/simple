#import <UIKit/UIKit.h>
#import "Store.h"

@interface LCSVBrowser : UITableViewController
- (instancetype)initWithAddress:(NSString *)address;
@end

@interface LCSVEditor : UITableViewController
@property(nonatomic,copy) void (^didClose)(void);
- (instancetype)initWithAddress:(NSString *)address;
@end
