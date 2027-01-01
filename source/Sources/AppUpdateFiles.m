#import "AppUpdateFiles.h"
#import "Catalog.h"
#import <sys/stat.h>
#import <sys/file.h>
#import <fcntl.h>
#import <unistd.h>
#import <stdio.h>

// Identity snapshots re-read the same Info.plist/LCAppInfo.plist
// several times per update (prepare -> sign check -> activate
// under lock, extract -> caller). Cache by path+inode+size+mtime
// (nsec): an unchanged file returns the same immutable dictionary,
// any rewrite changes the stamp and re-reads. Bounded, cleared whole.
NSDictionary *LCSVReadUpdatePlist(NSURL *url) {
    if (!url.path.length) return nil;
    struct stat st;
    BOOL stamped = stat(url.path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode);
    NSString *stamp = stamped ? [NSString stringWithFormat:@"%@|%llu|%llu|%lld|%lld.%09ld",
        url.path, (unsigned long long)st.st_dev, (unsigned long long)st.st_ino,
        (long long)st.st_size, (long long)st.st_mtimespec.tv_sec, (long)st.st_mtimespec.tv_nsec] : nil;
    static NSMutableDictionary<NSString *, NSDictionary *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    if (stamp) @synchronized (cache) { if (cache[stamp]) return cache[stamp]; }
    NSData *data = [NSData dataWithContentsOfFile:url.path];
    id plist = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    NSDictionary *result = [plist isKindOfClass:NSDictionary.class] ? plist : nil;
    if (result && stamp) @synchronized (cache) {
        if (cache.count > 256) [cache removeAllObjects];
        cache[stamp] = result;
    }
    return result;
}

BOOL LCSVWriteUpdatePlist(NSDictionary *plist, NSURL *url, NSError **error) {
    if (!plist || !url) { if (error) *error = LCSVError(@"无法写入更新信息。"); return NO; }
    NSData *bytes = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    return bytes && [bytes writeToURL:url options:NSDataWritingAtomic error:error];
}

NSDictionary *LCSVTargetSnapshot(NSURL *target) {
    if (!target.path.length) return nil;
    struct stat st;
    if (lstat(target.path.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return nil;
    NSDictionary *info = LCSVReadUpdatePlist([target URLByAppendingPathComponent:@"Info.plist"]);
    NSURL *url = [target URLByAppendingPathComponent:@"LCAppInfo.plist"];
    NSDictionary *settings = LCSVReadUpdatePlist(url);
    if (!info || (!settings && [NSFileManager.defaultManager fileExistsAtPath:url.path])) return nil;
    return @{@"name": target.lastPathComponent, @"inode": @(st.st_ino), @"info": info, @"settings": settings ?: @{}};
}

NSDictionary *LCSVUpdateSettings(NSDictionary *snapshot) {
    // Older hosts kept these settings in Info.plist. Never carry signing or patch state to a new binary.
    NSArray *keys = @[@"LCDataUUID", @"LCContainers", @"LCTweakFolder", @"isLocked", @"isHidden", @"doUseLCBundleId",
                      @"LCSelectedLanguage", @"LCOrientationLock", @"MultitaskSpecified", @"spoofSDKVersion",
                      @"doSymlinkInbox", @"dontLoadTweakLoader", @"dontInjectTweakLoader", @"hideLiveContainer",
                      @"fixFilePickerNew", @"fixLocalNotification", @"fixBackgroundTaskIdentifiers", @"isJITNeeded",
                      @"jitLaunchScriptJs", @"helperProcessesSupport", @"classicMode", @"lastLaunched", @"remark",
                      @"dontSign", @"selected32BitEmulator"];
    NSMutableDictionary *settings = [[snapshot objectForKey:@"settings"] mutableCopy] ?: [NSMutableDictionary new];
    [settings removeObjectsForKeys:@[@"LCPatchRevision", @"LCOrignalBundleIdentifier", @"LCJITLessSignID",
                                     @"LCExpirationDate", @"LCTeamId", @"is32bit", @"cachedColor", @"cachedColorDark",
                                     @"LCClassicModeCache", @"LCTweakLoaderCantInject", @"segCountMismatch"]];
    for (NSString *key in keys) {
        id value = [[snapshot objectForKey:@"settings"] objectForKey:key] ?: [[snapshot objectForKey:@"info"] objectForKey:key];
        if (value) [settings setObject:value forKey:key];
    }
    return settings;
}

NSURL *LCSVUpdateWorkspace(NSURL *applications) {
    NSURL *root = [applications URLByAppendingPathComponent:@".LCSourceView-updates" isDirectory:YES];
    // Distinct host installations can share Applications, but own separate pending updates.
    return [root URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"local" isDirectory:YES];
}

// Batch421 (user: 为什么更新要重启/覆盖没成功为什么): compare
// identity only. The host rewrites cache fields in
// LCAppInfo.plist (cachedColor, lastLaunched, ...) between
// snapshot and exchange, so whole-dictionary equality almost
// never held and direct covering almost never happened.
// Batch424: missing identity fields reject (was: absent on
// either side silently passed). Still identity-only per
// Batch421 -- host cache fields (cachedColor/lastLaunched/...)
// are never compared, so 待重启 does not come back.
static NSString *IdentityValue(NSDictionary *snapshot, NSArray *keys) {
    for (NSString *key in keys) {
        id value = snapshot[@"info"][key] ?: snapshot[@"settings"][key];
        if ([value isKindOfClass:NSString.class] && [value length]) return value;
        if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    }
    return nil;
}
static BOOL SameIdentity(NSDictionary *a, NSDictionary *b, NSString **reason) {
    if (!a || !b) { if (reason) *reason = @"应用信息缺失"; return NO; }
    // Bundle identity: at least one ID key must be present on
    // BOTH sides and equal; every ID present on both must match.
    NSArray *idKeys = @[@"CFBundleIdentifier", @"LCOrignalBundleIdentifier", @"LCBundleIdentifier"];
    BOOL sawID = NO;
    for (NSString *key in idKeys) {
        id av = a[@"info"][key] ?: a[@"settings"][key];
        id bv = b[@"info"][key] ?: b[@"settings"][key];
        if (av && bv) {
            sawID = YES;
            if (![[av description] isEqual:[bv description]]) {
                if (reason) *reason = [NSString stringWithFormat:@"标识不一致（%@ ≠ %@）", av, bv];
                return NO;
            }
        }
    }
    if (!sawID) { if (reason) *reason = @"标识缺失"; return NO; }
    NSString *av = IdentityValue(a, @[@"CFBundleShortVersionString"]);
    NSString *bv = IdentityValue(b, @[@"CFBundleShortVersionString"]);
    if (!av.length || !bv.length) { if (reason) *reason = @"版本缺失"; return NO; }
    if (![av isEqual:bv]) {
        if (reason) *reason = [NSString stringWithFormat:@"版本不一致（%@ ≠ %@）", av, bv];
        return NO;
    }
    NSString *ab = IdentityValue(a, @[@"CFBundleVersion"]);
    NSString *bb = IdentityValue(b, @[@"CFBundleVersion"]);
    if ((ab.length == 0) != (bb.length == 0) || (ab.length && ![ab isEqual:bb])) {
        if (reason) *reason = [NSString stringWithFormat:@"构建不一致（%@ ≠ %@）", ab ?: @"无", bb ?: @"无"];
        return NO;
    }
    // Container identity: if either side has LCDataUUID both
    // must have it and match (containers must survive cover).
    id au = a[@"settings"][@"LCDataUUID"] ?: a[@"info"][@"LCDataUUID"];
    id bu = b[@"settings"][@"LCDataUUID"] ?: b[@"info"][@"LCDataUUID"];
    if ((au == nil) != (bu == nil) || (au && ![au isEqual:bu])) {
        if (reason) *reason = @"容器标识不一致";
        return NO;
    }
    for (NSString *key in @[@"isHidden", @"isLocked"]) {
        BOOL x = [(a[@"settings"][key] ?: a[@"info"][key]) boolValue];
        BOOL y = [(b[@"settings"][key] ?: b[@"info"][key]) boolValue];
        if (x != y) { if (reason) *reason = [NSString stringWithFormat:@"%@ 状态不一致", key]; return NO; }
    }
    return YES;
}

BOOL LCSVActivateUpdateWithReason(NSURL *work, NSURL *applications, NSDictionary *receipt, NSString **reason) {
    NSDictionary *original = [receipt objectForKey:@"original"];
    NSDictionary *replacement = [receipt objectForKey:@"replacement"];
    if (!work.path.length || !applications.path.length ||
        ![original isKindOfClass:NSDictionary.class] || ![replacement isKindOfClass:NSDictionary.class]) {
        if (reason) *reason = @"更新凭证无效";
        return NO;
    }
    NSString *name = [original objectForKey:@"name"];
    if (![name isKindOfClass:NSString.class] || ![name isEqual:name.lastPathComponent] || ![name.pathExtension isEqual:@"app"]) {
        if (reason) *reason = @"应用名称无效";
        return NO;
    }
    if (![original objectForKey:@"inode"] || ![replacement objectForKey:@"inode"]) {
        if (reason) *reason = @"应用 inode 缺失";
        return NO;
    }
    NSURL *target = [applications URLByAppendingPathComponent:name];
    NSURL *ready = [work URLByAppendingPathComponent:@"Replacement.app"];
    int fd = open(target.path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) { if (reason) *reason = @"原应用不存在"; return NO; }
    // Brief retry: the host may hold the lock for a moment.
    BOOL locked = NO;
    for (int attempt = 0; attempt < 20 && !locked; attempt++) {
        locked = flock(fd, LOCK_EX | LOCK_NB) == 0;
        if (!locked) usleep(100000);
    }
    if (!locked) { close(fd); if (reason) *reason = @"原应用被占用"; return NO; }
    NSDictionary *current = LCSVTargetSnapshot(target);
    NSDictionary *readyNow = LCSVTargetSnapshot(ready);
    // A process exit after the exchange but before cleanup must never swap the old bundle back.
    BOOL installed = current && [[current objectForKey:@"inode"] isEqual:[replacement objectForKey:@"inode"]];
    if (installed) {
        NSString *why = nil;
        if (!SameIdentity(current, replacement, &why)) {
            installed = NO;
            if (reason) *reason = why ?: @"已覆盖应用身份不一致";
        }
    } else if (!current) {
        if (reason) *reason = @"原应用信息缺失";
    } else if (![[current objectForKey:@"inode"] isEqual:[original objectForKey:@"inode"]]) {
        if (reason) *reason = @"原应用已被替换";
    } else if (!readyNow) {
        if (reason) *reason = @"新版应用信息缺失";
    } else if (![[readyNow objectForKey:@"inode"] isEqual:[replacement objectForKey:@"inode"]]) {
        // Batch424: Replacement inode was never verified -- a
        // swapped staging bundle could be exchanged in.
        if (reason) *reason = @"新版应用已被替换";
    } else {
        NSString *why = nil;
        if (!SameIdentity(current, original, &why)) {
            if (reason) *reason = why ?: @"原应用身份不一致";
        } else if (!SameIdentity(readyNow, replacement, &why)) {
            if (reason) *reason = why ?: @"新版应用身份不一致";
        } else {
            installed = renamex_np(ready.path.fileSystemRepresentation, target.path.fileSystemRepresentation, RENAME_SWAP) == 0;
            if (!installed && reason) *reason = @"覆盖交换失败";
        }
    }
    close(fd);
    return installed;
}
