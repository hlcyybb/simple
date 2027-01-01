#import "Browser.h"

@interface LCSVEditor () <UITextViewDelegate>
@property(nonatomic,copy) NSString *old, *checkedAddress, *status;
@property(nonatomic,strong) LCSVCatalog *checked;
@property(nonatomic,strong) NSData *bytes;
@property(nonatomic,strong) UITextView *address;
@property(nonatomic) NSUInteger generation, extractGeneration;
@property(nonatomic,strong) NSMutableDictionary *sourceStatus;
// Batch424: extracted addresses + subscribed set are cached;
// typing debounces instead of rescanning/rebuilding per key.
@property(nonatomic,copy) NSArray<NSString *> *extractedCache;
@property(nonatomic,copy) NSString *extractedCacheText;
@property(nonatomic,copy) NSSet<NSString *> *subscribedSet;
@property(nonatomic) BOOL editingAddress;
@end

@implementation LCSVEditor
- (instancetype)initWithAddress:(NSString *)address {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) _old = [address copy];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.old ? @"编辑源" : @"添加源";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    self.address = [UITextView new];
    self.address.text = self.old ?: @"";
    self.address.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.address.adjustsFontForContentSizeCategory = YES;
    self.address.keyboardType = UIKeyboardTypeURL;
    self.address.autocorrectionType = UITextAutocorrectionTypeNo;
    self.address.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.address.smartDashesType = UITextSmartDashesTypeNo;
    self.address.smartQuotesType = UITextSmartQuotesTypeNo;
    self.address.delegate = self;
    self.address.accessibilityLabel = @"订阅地址";
    // Batch418: built-in source address is not editable and
    // its URL is not shown -- only the 内置源 label.
    if ([LCSVStore isBuiltinAddress:self.old]) {
        self.address.editable = NO;
        self.address.text = @"内置源";
    }
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.sourceStatus = [NSMutableDictionary new];
    [self refreshSubscribed];
    self.extractedCache = [self extractedAddresses];
}
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
}
static NSString *LCSVNormalizedAddress(NSString *address) {
    NSString *a = [[address stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString] ?: @"";
    while ([a hasSuffix:@"/"]) a = [a substringToIndex:a.length - 1];
    return a;
}
// Pure extraction (no UI/self state): runs on a background queue
// from the debounced path; the synchronous extractedAddresses
// below shares it for save/add taps. Set de-duplication keeps
// first-seen order (was containsObject: O(N^2) on big pastes).
static NSArray<NSString *> *LCSVExtractAddressesFromText(NSString *rawText) {
    NSMutableArray *result = [NSMutableArray new];
    NSMutableSet<NSString *> *seen = [NSMutableSet new];
    NSString *text = rawText ?: @"";
    // Join URLs broken across lines by pasted text wrapping.
    text = [text stringByReplacingOccurrencesOfString:@"-\n" withString:@"-"];
    text = [text stringByReplacingOccurrencesOfString:@"/\n" withString:@"/"];
    static NSArray<NSRegularExpression *> *regexes;
    static NSCharacterSet *trailingPunctuation;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *compiled = [NSMutableArray new];
        for (NSString *pattern in @[
            @"https?://[^\\s`'\"<>\\[\\]{}|]+",
            @"altstore://[^\\s`'\"<>]+",
            @"[A-Za-z0-9.-]+\\.[A-Za-z]{2,}(?:/[^\\s`'\"<>]*)?\\.json(?:\\?[^\\s`'\"<>]*)?"
        ]) {
            NSRegularExpression *regex = [NSRegularExpression
                regularExpressionWithPattern:pattern
                options:NSRegularExpressionCaseInsensitive error:nil];
            if (regex) [compiled addObject:regex];
        }
        regexes = compiled;
        trailingPunctuation = [NSCharacterSet characterSetWithCharactersInString:
            @"`'\"，。；、：:）)】》>.,;!"];
    });
    for (NSRegularExpression *regex in regexes) {
        [regex enumerateMatchesInString:text options:0
                                  range:NSMakeRange(0, text.length)
                             usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
            NSString *url = [text substringWithRange:match.range];
            NSUInteger length = url.length;
            while (length && [trailingPunctuation characterIsMember:[url characterAtIndex:length - 1]])
                length--;
            if (length != url.length) url = [url substringToIndex:length];
            if ([url hasPrefix:@"altstore://"] && url.length > 11) {
                NSString *inner = [url substringFromIndex:11];
                inner = [inner stringByRemovingPercentEncoding] ?: inner;
                NSRange q = [inner rangeOfString:@"url="];
                if (q.location != NSNotFound) inner = [inner substringFromIndex:q.location + 4];
                url = inner;
            }
            if (!url.length) return;
            if (![url containsString:@"://"]) url = [@"https://" stringByAppendingString:url];
            NSString *normalized = LCSVAddress(url).absoluteString ?: url;
            if (normalized.length && ![seen containsObject:normalized]) {
                [seen addObject:normalized];
                [result addObject:normalized];
            }
        }];
    }
    return result;
}
static NSSet<NSString *> *LCSVSubscribedSetSnapshot(void) {
    NSMutableSet *set = [NSMutableSet new];
    for (id existing in LCSVStore.shared.addresses)
        if ([existing isKindOfClass:NSString.class])
            [set addObject:LCSVNormalizedAddress(existing)];
    return set;
}
- (void)refreshSubscribed {
    self.subscribedSet = LCSVSubscribedSetSnapshot();
}
- (void)reloadStatusRow {
    if (!self.isViewLoaded || [LCSVStore isBuiltinAddress:self.old]) return;
    if ([self.tableView numberOfSections] > 0 &&
        [self.tableView numberOfRowsInSection:0] > 1)
        [self.tableView reloadRowsAtIndexPaths:
            @[[NSIndexPath indexPathForRow:1 inSection:0]]
            withRowAnimation:UITableViewRowAnimationNone];
}
- (void)reloadExtractedRowForAddress:(NSString *)address {
    NSUInteger row = [self.extractedCache indexOfObject:address];
    if (row == NSNotFound || !self.isViewLoaded) { [self.tableView reloadData]; return; }
    if ([self.tableView numberOfSections] > 1 &&
        (NSInteger)row < [self.tableView numberOfRowsInSection:1])
        [self.tableView reloadRowsAtIndexPaths:
            @[[NSIndexPath indexPathForRow:(NSInteger)row inSection:1]]
            withRowAnimation:UITableViewRowAnimationNone];
    else [self.tableView reloadData];
}
- (void)close {
    self.generation++;
    self.extractGeneration++;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self dismissViewControllerAnimated:YES completion:self.didClose];
}
- (void)textViewDidBeginEditing:(UITextView *)view { self.editingAddress = YES; }
- (void)textViewDidEndEditing:(UITextView *)view { self.editingAddress = NO; }
- (void)textViewDidChange:(UITextView *)view {
    self.generation++;
    self.checked = nil; self.bytes = nil; self.checkedAddress = nil;
    // Batch424: debounce ~200ms; the regex scan + table
    // rebuild happen once per pause, not per keystroke.
    NSUInteger generation = ++self.extractGeneration;
    [NSObject cancelPreviousPerformRequestsWithTarget:self
        selector:@selector(lcsv_extractDebounced:) object:nil];
    [self performSelector:@selector(lcsv_extractDebounced:)
               withObject:@(generation) afterDelay:0.2];
}
- (void)lcsv_extractDebounced:(NSNumber *)generation {
    if (generation.unsignedIntegerValue != self.extractGeneration) return;
    // Regex scan + subscribed-set rebuild off the main thread;
    // generation + text identity discard stale results.
    NSString *text = self.address.text ?: @"";
    NSUInteger oldCount = self.extractedCache.count;
    __weak LCSVEditor *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSString *> *addresses = LCSVExtractAddressesFromText(text);
        NSSet<NSString *> *subscribed = LCSVSubscribedSetSnapshot();
        dispatch_async(dispatch_get_main_queue(), ^{
            LCSVEditor *self = weakSelf;
            if (!self || generation.unsignedIntegerValue != self.extractGeneration ||
                ![text isEqualToString:(self.address.text ?: @"")]) return;
            self.extractedCache = addresses;
            self.extractedCacheText = text;
            self.subscribedSet = subscribed;
            NSUInteger count = addresses.count;
            self.navigationItem.rightBarButtonItem.title = count > 1 ? @"全部保存" : @"保存";
            self.status = count
                ? [NSString stringWithFormat:@"识别到 %lu 个源，点%@全部添加。",
                      (unsigned long)count, count > 1 ? @"全部保存" : @"保存"]
                : nil;
            if (count != oldCount) {
                [self.tableView reloadData];
                if (self.editingAddress) [self.address becomeFirstResponder];
            } else {
                [self reloadStatusRow];
            }
        });
    });
}
- (void)setMessage:(NSString *)text {
    if (self.status == text || [self.status isEqualToString:text]) return;
    self.status = text;
    [self reloadStatusRow];   // Batch424: one row, not the table
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // Batch418: built-in source has no 移除订阅 section.
    BOOL removable = self.old && ![LCSVStore isBuiltinAddress:self.old];
    return (removable ? 2 : 1) + (self.extractedCache.count >= 1 ? 1 : 0);
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    // Batch418: built-in source -- only the label row, no
    // 检查地址/复制地址 rows showing the URL.
    if (section == 0) return [LCSVStore isBuiltinAddress:self.old] ? 1 : 3;
    if (self.extractedCache.count >= 1 && section == 1) return self.extractedCache.count;
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return [LCSVStore isBuiltinAddress:self.old] ? @"内置源" : @"订阅地址";
    if (section == 1 && self.extractedCache.count >= 1) return [NSString stringWithFormat:@"识别到 %lu 个源", (unsigned long)self.extractedCache.count];
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    if (path.section == 0 && path.row == 0) {
        UIView *field = self.address;
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:field];
        UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:m.leadingAnchor], [field.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            [field.topAnchor constraintEqualToAnchor:m.topAnchor], [field.bottomAnchor constraintEqualToAnchor:m.bottomAnchor],
            [field.heightAnchor constraintGreaterThanOrEqualToConstant:120]
        ]];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (path.section == 1 && self.extractedCache.count >= 1 &&
               path.row >= 0 && path.row < (NSInteger)self.extractedCache.count) {
        NSString *address = self.extractedCache[path.row];
        cell.textLabel.text = address;
        cell.textLabel.numberOfLines = 2;
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        BOOL subscribed = [self.subscribedSet containsObject:LCSVNormalizedAddress(address)];
        if (subscribed && !self.sourceStatus[address]) self.sourceStatus[address] = @"已添加";
        cell.detailTextLabel.text = self.sourceStatus[address] ?: @"待添加";
        cell.detailTextLabel.numberOfLines = 0;
        if ([self.sourceStatus[address] hasPrefix:@"已添加"]) {
            cell.accessoryType = UITableViewCellAccessoryCheckmark;
        } else {
            UIButton *add = [UIButton buttonWithType:UIButtonTypeSystem];
            BOOL adding = [self.sourceStatus[address] hasPrefix:@"正在添加"];
            [add setTitle:adding ? @"添加中" : ([self.sourceStatus[address] hasPrefix:@"失败"] ? @"重试" : @"添加") forState:UIControlStateNormal];
            add.enabled = !adding;
            add.tag = path.row;
            [add addTarget:self action:@selector(addOne:) forControlEvents:UIControlEventTouchUpInside];
            [add sizeToFit];
            cell.accessoryView = add;
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (path.section == 1 || path.section == 2) {
        cell.textLabel.text = @"移除订阅";
        cell.textLabel.textColor = UIColor.systemRedColor;
    } else {
        cell.textLabel.text = path.row == 1 ? @"检查地址" : @"复制地址";
        cell.textLabel.textColor = self.view.tintColor;
        if (path.row == 1) {
            cell.detailTextLabel.text = self.status ?: @"可整段粘贴，自动识别全部源链接，点保存批量添加。";
            cell.detailTextLabel.numberOfLines = 0;
        }
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (![LCSVStore isBuiltinAddress:self.old] && self.old &&
        ((path.section == 1 && self.extractedCache.count == 0) || path.section == 2)) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"移除订阅？" message:[LCSVStore.shared nameFor:self.old] preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        __weak LCSVEditor *weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:@"移除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [LCSVStore.shared remove:weakSelf.old];
            [weakSelf close];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    } else if (path.section == 0 && path.row == 1) [self validateThenSave:NO];
    else if (path.section == 0 && path.row == 2 && self.address.text.length) {
        UIPasteboard.generalPasteboard.string = self.address.text;
        [self setMessage:@"地址已复制"];
    }
}
- (NSString *)currentAddress {
    // Batch418: built-in source field shows only the label.
    if ([LCSVStore isBuiltinAddress:self.old]) return self.old;
    if (self.old && [self.address.text isEqualToString:self.old]) return self.old;
    if (!self.address.text.length) return nil;
    return LCSVAddress(self.address.text).absoluteString;
}
- (void)validateThenSave:(BOOL)save {
    if (!self.old && self.extractedCache.count >= 1) {
        [self setMessage:[NSString stringWithFormat:@"识别到 %lu 个源，点保存批量添加。", (unsigned long)self.extractedCache.count]];
        return;
    }
    NSString *address = [self currentAddress];
    if (!address) { [self setMessage:@"请输入有效的订阅地址。"]; return; }
    NSUInteger generation = ++self.generation;
    [self setMessage:@"正在检查…"];
    __weak LCSVEditor *weakSelf = self;
    [LCSVStore.shared check:address completion:^(LCSVCatalog *catalog, NSData *data, NSError *error) {
        LCSVEditor *self = weakSelf;
        if (!self || generation != self.generation || !self.viewIfLoaded.window) return;
        if (!catalog) { self.checked = nil; self.bytes = nil; self.checkedAddress = nil; [self setMessage:error.localizedDescription ?: @"检查失败"]; return; }
        self.checked = catalog; self.bytes = data; self.checkedAddress = address;
        [self setMessage:[NSString stringWithFormat:@"%@ · %lu 个应用", catalog.name ?: @"", (unsigned long)catalog.apps.count]];
        if (save) [self save];
    }];
}
- (NSArray<NSString *> *)extractedAddresses {
    NSString *rawText = self.address.text ?: @"";
    if (self.extractedCache &&
        [self.extractedCacheText isEqualToString:rawText])
        return self.extractedCache;
    NSArray<NSString *> *result = LCSVExtractAddressesFromText(rawText);
    self.extractedCache = result;
    self.extractedCacheText = rawText;
    return result;
}
// Shared check-result handling for addOne:/batchSave: (was two
// copies of save + status + subscribed refresh). Returns YES
// only when the source was actually saved.
- (BOOL)applyCheckedAddress:(NSString *)address catalog:(LCSVCatalog *)catalog
                      bytes:(NSData *)data error:(NSError *)error {
    if (!catalog) {
        self.sourceStatus[address] = [NSString stringWithFormat:@"失败：%@",
            error.localizedDescription ?: @"检查失败"];
        return NO;
    }
    NSError *saveError = [LCSVStore.shared saveOld:nil next:address alias:@"" catalog:catalog bytes:data];
    if (saveError) {
        self.sourceStatus[address] = [NSString stringWithFormat:@"失败：%@",
            saveError.localizedDescription ?: @"保存失败"];
        return NO;
    }
    self.sourceStatus[address] = [NSString stringWithFormat:@"已添加 · %@ · %lu 个应用",
        catalog.name ?: @"", (unsigned long)catalog.apps.count];
    [self refreshSubscribed];
    return YES;
}
- (void)addOne:(UIButton *)sender {
    NSArray *addresses = [self extractedAddresses];
    if (sender.tag < 0 || sender.tag >= (NSInteger)addresses.count) return;
    NSString *address = addresses[sender.tag];
    self.sourceStatus[address] = @"正在添加…";
    [self reloadExtractedRowForAddress:address];
    __weak LCSVEditor *weakSelf = self;
    [LCSVStore.shared check:address completion:^(LCSVCatalog *catalog, NSData *data, NSError *error) {
        LCSVEditor *self = weakSelf;
        if (!self) return;
        [self applyCheckedAddress:address catalog:catalog bytes:data error:error];
        [self reloadExtractedRowForAddress:address];
    }];
}
- (void)batchSave:(NSArray<NSString *> *)addresses index:(NSUInteger)index added:(NSUInteger)added failed:(NSMutableArray *)failed {
    if (index >= addresses.count) {
        if (failed.count) [self setMessage:[NSString stringWithFormat:@"已添加 %lu 个，失败 %lu 个：%@", (unsigned long)added, (unsigned long)failed.count, [failed componentsJoinedByString:@"、"]]];
        else [self close];
        return;
    }
    NSString *address = addresses[index];
    if ([self.sourceStatus[address] hasPrefix:@"已添加"]) { [self batchSave:addresses index:index + 1 added:added failed:failed]; return; }
    self.sourceStatus[address] = @"正在添加…";
    [self reloadExtractedRowForAddress:address];
    [self setMessage:[NSString stringWithFormat:@"正在添加 %lu/%lu…", (unsigned long)index + 1, (unsigned long)addresses.count]];
    __weak LCSVEditor *weakSelf = self;
    [LCSVStore.shared check:address completion:^(LCSVCatalog *catalog, NSData *data, NSError *error) {
        LCSVEditor *self = weakSelf;
        if (!self) return;
        if (!catalog && ![failed containsObject:[address stringByAppendingString:@"#retry"]]) {
            [failed addObject:[address stringByAppendingString:@"#retry"]];
            [self batchSave:addresses index:index added:added failed:failed];
            return;
        }
        [failed removeObject:[address stringByAppendingString:@"#retry"]];
        BOOL saved = [self applyCheckedAddress:address catalog:catalog bytes:data error:error];
        if (!saved) [failed addObject:address];
        [self reloadExtractedRowForAddress:address];
        [self batchSave:addresses index:index + 1 added:added + (saved ? 1 : 0) failed:failed];
    }];
}
- (void)save {
    if (!self.old) {
        NSArray *addresses = [self extractedAddresses];
        if (addresses.count > 1) { [self batchSave:addresses index:0 added:0 failed:[NSMutableArray new]]; return; }
        if (addresses.count == 1) self.address.text = addresses.firstObject;
    }
    NSString *address = [self currentAddress];
    if (!address) { [self setMessage:@"请输入有效的订阅地址。"]; return; }
    if (![self.old isEqualToString:address] && ![self.checkedAddress isEqualToString:address]) {
        [self validateThenSave:YES];
        return;
    }
    NSString *alias = self.old ? ([LCSVStore.shared aliasFor:self.old] ?: @"") : @"";
    NSError *error = [LCSVStore.shared saveOld:self.old next:address alias:alias catalog:self.checked bytes:self.bytes];
    if (error) [self setMessage:error.localizedDescription];
    else [self close];
}
@end
