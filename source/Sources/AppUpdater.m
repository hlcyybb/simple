#import "AppUpdater.h"
#import "AppUpdateFiles.h"
#import "UpdateIPA.h"
#import <UIKit/UIKit.h>
#import <sys/stat.h>
#import <string.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdlib.h>

NSNotificationName const LCSVAppUpdateChanged = @"LCSourceView.appUpdateChanged";

@interface NSObject (LCSVHostAppUpdate)
+ (NSString *)appUrlScheme;
+ (NSString *)appGroupID;
- (instancetype)initWithBundlePath:(NSString *)path;
- (void)setDoUseLCBundleId:(bool)value;
- (void)patchExecAndSignIfNeedWithCompletionHandler:(void (^)(bool, NSString *))completion
                                    progressHandler:(void (^)(NSProgress *))progress forceSign:(BOOL)force;
@end

static BOOL PrimaryHost(void) {
    Class utils = NSClassFromString(@"LCUtils");
    return [utils respondsToSelector:@selector(appUrlScheme)] && [[[utils appUrlScheme] lowercaseString] isEqual:@"livecontainer"];
}

static NSString *const SignTimeout = @"LCSourceView.SignTimeout";

static NSError *SignUpdate(NSURL *ready, BOOL useHostID, void (^progress)(double)) {
    Class model = NSClassFromString(@"LCAppInfo");
    if (![model instancesRespondToSelector:@selector(initWithBundlePath:)] ||
        ![model instancesRespondToSelector:@selector(patchExecAndSignIfNeedWithCompletionHandler:progressHandler:forceSign:)] ||
        ![model instancesRespondToSelector:@selector(setDoUseLCBundleId:)])
        return LCSVError(@"当前宿主缺少应用更新接口。");
    NSObject *hostApp = [[model alloc] initWithBundlePath:ready.path];
    if (!hostApp) return LCSVError(@"宿主无法读取新版应用。");

    dispatch_semaphore_t signedApp = dispatch_semaphore_create(0);
    __block BOOL success = NO;
    __block NSString *reason = nil;
    [hostApp patchExecAndSignIfNeedWithCompletionHandler:^(bool ok, NSString *message) {
        success = ok;
        reason = [message copy];
        dispatch_semaphore_signal(signedApp);
    } progressHandler:^(NSProgress *signProgress) {
        // Batch421: signing progress was an empty block; feed
        // the row progress bar (indeterminate when unmeasurable).
        if (progress) progress(signProgress.totalUnitCount > 0 ? signProgress.fractionCompleted : -1);
    } forceSign:NO];
    if (dispatch_semaphore_wait(signedApp, dispatch_time(DISPATCH_TIME_NOW, 15 * 60 * NSEC_PER_SEC)) != 0)
        return [NSError errorWithDomain:SignTimeout code:1 userInfo:@{NSLocalizedDescriptionKey:@"宿主签名超时，请重启后重试。"}];
    if (!success) return LCSVError(reason ?: @"宿主处理 IPA 失败。");
    if (useHostID) [hostApp setDoUseLCBundleId:true];
    return nil;
}


// Batch485 (user: 点击更新下载完后台自动安装很慢): after the
// download the chain was extract -> whole-bundle copy -> host
// sign -> synchronous delete of the old bundle + temp tree.
// The copy and the deletes are ours to remove: stage by rename
// when the source is consumed and on the same volume (single
// target / last target / install handoff), and delete staging
// trees off the worker so completion is not gated on unlinking
// thousands of files. Host signing itself is unchanged.
static void RemoveAsync(NSURL *url) {
    if (!url) return;
    // Serial utility queue: many staging-tree deletes must not
    // fan out onto the global pool and contend with downloads.
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("LCSourceView.cleanup", DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    });
    dispatch_async(queue, ^{
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    });
}
// NO only when capacity is known and insufficient.
static BOOL HasFreeSpace(NSURL *url, int64_t needed) {
    if (needed <= 0) return YES;
    NSNumber *freeBytes = nil;
    [url getResourceValue:&freeBytes
                   forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    return !freeBytes || freeBytes.longLongValue >= needed;
}
static BOOL StageItem(NSURL *source, NSURL *destination, BOOL consume, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    if (consume) {
        id sourceVolume = nil, destinationVolume = nil;
        [source getResourceValue:&sourceVolume forKey:NSURLVolumeIdentifierKey error:nil];
        [destination.URLByDeletingLastPathComponent
            getResourceValue:&destinationVolume forKey:NSURLVolumeIdentifierKey error:nil];
        if (sourceVolume && [sourceVolume isEqual:destinationVolume])
            return [files moveItemAtURL:source toURL:destination error:error];
    }
    return [files copyItemAtURL:source toURL:destination error:error];
}
static BOOL InTemporaryDirectory(NSURL *url) {
    NSString *temp = NSFileManager.defaultManager.temporaryDirectory.path;
    return temp.length && [url.path hasPrefix:[temp stringByAppendingString:@"/"]];
}

static NSError *PrepareCopy(NSURL *source, LCSVApp *app, LCSVInstalledVersion *target, BOOL consumeSource, void (^progress)(double), BOOL *covered) {
    NSURL *destination = target.bundleURL;
    NSDictionary *original = LCSVTargetSnapshot(destination);
    NSDictionary *info = original[@"info"], *settings = LCSVUpdateSettings(original);
    NSString *identifier = original[@"settings"][@"LCOrignalBundleIdentifier"] ?: info[@"LCOrignalBundleIdentifier"] ?:
                           info[@"LCBundleIdentifier"] ?: info[@"CFBundleIdentifier"];
    if (![identifier isEqual:app.bundleID])
        return LCSVError([NSString stringWithFormat:@"原安装标识不符：期望 %@，实际 %@，请刷新后重试。",
                          app.bundleID ?: @"无", identifier ?: @"无"]);
    if ([settings[@"isHidden"] boolValue])
        return LCSVError(@"原安装已隐藏，请刷新后重试。");
    if (![[info[@"CFBundleShortVersionString"] description] isEqual:target.version] ||
        ![([info[@"CFBundleVersion"] description] ?: @"") isEqual:target.build])
        return LCSVError([NSString stringWithFormat:@"原安装版本已变更：期望 %@ (%@)，实际 %@ (%@)，请刷新后重试。",
                          target.version ?: @"无", target.build ?: @"无",
                          [info[@"CFBundleShortVersionString"] description] ?: @"无",
                          [info[@"CFBundleVersion"] description] ?: @"无"]);

    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *root = LCSVUpdateWorkspace(destination.URLByDeletingLastPathComponent);
    NSURL *work = [root URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSURL *ready = [work URLByAppendingPathComponent:@"Replacement.app"];
    NSError *error = nil;
    if (![files createDirectoryAtURL:work withIntermediateDirectories:YES attributes:nil error:&error]) return error;
    if (StageItem(source, ready, consumeSource && InTemporaryDirectory(source), &error)) {
        NSMutableDictionary *preferences = settings.mutableCopy;
        BOOL useHostID = [preferences[@"doUseLCBundleId"] boolValue];
        [preferences removeObjectForKey:@"doUseLCBundleId"];
        preferences[@"installationDate"] = NSDate.date;
        Class shared = NSClassFromString(@"LCSharedUtils");
        NSString *suite = [shared respondsToSelector:@selector(appGroupID)] ? [shared appGroupID] : nil;
        NSUserDefaults *defaults = suite ? [[NSUserDefaults alloc] initWithSuiteName:suite] : NSUserDefaults.standardUserDefaults;
        if ([defaults boolForKey:@"LCDontSignApp"]) preferences[@"dontSign"] = @YES;
        NSURL *settingsURL = [ready URLByAppendingPathComponent:@"LCAppInfo.plist"];
        if (!LCSVWriteUpdatePlist(preferences, settingsURL, &error)) {
            RemoveAsync(work);
            return error;
        }
        error = SignUpdate(ready, useHostID, progress);
        NSDictionary *replacement = !error ? LCSVTargetSnapshot(ready) : nil;
        // Batch421 (user: 为什么更新要重启): the old check compared
        // the WHOLE snapshot; the host rewrites cache fields
        // (cachedColor/lastLaunched/...) while signing, so it
        // almost never matched and every update fell back to
        // 待重启. Only identity fields must stay put.
        NSDictionary *now = !error ? LCSVTargetSnapshot(destination) : nil;
        NSDictionary *nowInfo = now[@"info"];
        if (!error && (!replacement || !now ||
            ![now[@"inode"] isEqual:original[@"inode"]] ||
            ![[nowInfo[@"CFBundleShortVersionString"] description] isEqual:target.version] ||
            ![([nowInfo[@"CFBundleVersion"] description] ?: @"") isEqual:target.build]))
            error = LCSVError([NSString stringWithFormat:@"准备期间应用已变更：期望 %@ (%@)，实际 %@ (%@)，请刷新后重试。",
                              target.version ?: @"无", target.build ?: @"无",
                              [nowInfo[@"CFBundleShortVersionString"] description] ?: @"无",
                              [nowInfo[@"CFBundleVersion"] description] ?: @"无"]);
        if (!error) {
            NSDictionary *receipt = @{@"original": original, @"replacement": replacement};
            LCSVWriteUpdatePlist(receipt, [work URLByAppendingPathComponent:@"Ready.plist"], &error);
            NSString *activateReason = nil;
            if (!error && LCSVActivateUpdateWithReason(work, destination.URLByDeletingLastPathComponent, receipt, &activateReason)) {
                if (covered) *covered = YES;   // 直接覆盖完成,不用重启
                // work now holds the OLD bundle; deleting it
                // synchronously gated the whole update on
                // unlinking the replaced app.
                RemoveAsync(work);
                return nil;
            }
            if (!error) {
                // Exchange failed: keep Ready.plist for the next
                // host startup (待重启), covered stays NO. The
                // reason is recorded on the job by the caller
                // via the pending status; log it in defaults for
                // diagnosis instead of dropping it.
                if (activateReason.length)
                    [NSUserDefaults.standardUserDefaults setObject:activateReason
                        forKey:[@"SimpleLastActivateReason." stringByAppendingString:app.bundleID ?: @""]];
            }
        }
    }
    // A timed-out signer may still own the staging files. Startup removes unfinished work.
    if (error && ![error.domain isEqual:SignTimeout]) RemoveAsync(work);
    return error;
}

// Batch421 (user: 下载,更新,为什么没有进度显示): download
// with a delegate so rows can show percent + bar.
// Batch425 (user: 为什么下载这么慢/多线程): one IPA was one
// connection; a throttled source capped the whole download.
// Now: HEAD probe first -- only when the server advertises
// Accept-Ranges and the package is over 2MB, split into
// 4-16 Range chunks downloaded in parallel, each verified
// 206 + exact size, then merged and size/ZIP checked. Any
// doubt (no ranges, small file, HEAD fails) falls back to
// the single-connection path; a chunk answered 200 (range
// ignored) also falls back instead of merging garbage.
// One delegate for both download shapes (was two near-copies):
// single-connection download task, and chunked Range data tasks
// writing straight into the preallocated IPA at their offsets
// (pwrite) -- no part files and no whole-IPA merge copy after.
@interface LCSVDownloadDelegate : NSObject <NSURLSessionDownloadDelegate, NSURLSessionDataDelegate>
@property(nonatomic,copy) void (^progress)(double);
@property(nonatomic,strong) NSURL *destination;          // single mode
@property(nonatomic,strong) NSError *problem;
@property(nonatomic,strong) dispatch_semaphore_t done;
@property(nonatomic) double lastReported;
@property(nonatomic) NSTimeInterval lastTime;
// Chunked mode (offsets != nil):
@property(nonatomic) int64_t totalBytes, totalWritten;
@property(nonatomic) int fd;
@property(nonatomic) BOOL closed, rangeIgnored, writeFailed;
@property(nonatomic) int writeErrno;
@property(nonatomic,strong) NSMutableDictionary<NSNumber *, NSNumber *> *offsets, *expected, *written;
@property(nonatomic,strong) NSMutableSet<NSNumber *> *slotHeld;
@property(nonatomic) NSInteger remaining;
@property(nonatomic,weak) NSURLSession *session;
- (void)abortUncreated:(NSInteger)count;
@end
// Global chunk-connection budget across all concurrent jobs
// (was 3 jobs x 16 chunks = 48 connections).
static dispatch_semaphore_t LCSVChunkSlots(void) {
    static dispatch_semaphore_t slots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ slots = dispatch_semaphore_create(12); });
    return slots;
}
@implementation LCSVDownloadDelegate
- (void)reportFraction:(double)fraction {
    if (!self.progress) return;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    @synchronized (self) {
        if (fraction >= 0 && fraction < 1 &&
            fabs(fraction - self.lastReported) < 0.02 && now - self.lastTime < 0.5) return;
        self.lastReported = fraction; self.lastTime = now;
    }
    self.progress(fraction);
}
// First failure wins and cancels every sibling chunk at once
// (was: remaining chunks downloaded to completion, then failed).
- (void)failWithError:(NSError *)error rangeIgnored:(BOOL)rangeIgnored {
    BOOL first = NO;
    @synchronized (self) {
        if (!self.problem && !self.rangeIgnored) {
            if (rangeIgnored) self.rangeIgnored = YES;
            else self.problem = error;
            first = YES;
        }
    }
    if (first && self.offsets) [self.session invalidateAndCancel];
}
- (void)abortUncreated:(NSInteger)count {
    BOOL finished = NO;
    @synchronized (self) {
        self.remaining -= count;
        finished = self.remaining <= 0;
    }
    if (finished) dispatch_semaphore_signal(self.done);
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)written totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected {
    [self reportFraction:expected > 0 ? (double)total / (double)expected : -1];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
    didFinishDownloadingToURL:(NSURL *)location {
    NSInteger code = [task.response isKindOfClass:NSHTTPURLResponse.class]
        ? [(NSHTTPURLResponse *)task.response statusCode] : 200;
    if (code < 200 || code >= 300) { self.problem = LCSVError([NSString stringWithFormat:@"HTTP %ld", (long)code]); return; }
    NSError *error = nil;
    if (![NSFileManager.defaultManager moveItemAtURL:location toURL:self.destination error:&error])
        self.problem = error ?: LCSVError(@"无法保存 IPA。");
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if (!self.offsets) { completionHandler(NSURLSessionResponseAllow); return; }
    NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class]
        ? [(NSHTTPURLResponse *)response statusCode] : 0;
    int64_t expected = 0;
    @synchronized (self) { expected = self.expected[@(task.taskIdentifier)].longLongValue; }
    if (code == 200) {   // server ignored Range: caller falls back
        [self failWithError:nil rangeIgnored:YES];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    if (code != 206 || (response.expectedContentLength > 0 &&
                        response.expectedContentLength != expected)) {
        [self failWithError:LCSVError([NSString stringWithFormat:@"HTTP %ld", (long)code])
               rangeIgnored:NO];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveData:(NSData *)data {
    double fraction = -1;
    BOOL overflow = NO, writeFailed = NO;
    @synchronized (self) {
        if (self.closed || self.problem || self.rangeIgnored) return;
        NSNumber *key = @(task.taskIdentifier);
        int64_t offset = self.offsets[key].longLongValue;
        int64_t expected = self.expected[key].longLongValue;
        int64_t written = self.written[key].longLongValue;
        if (written + (int64_t)data.length > expected) {
            overflow = YES;
        } else {
            const unsigned char *bytes = data.bytes;
            int64_t sent = 0;
            while (sent < (int64_t)data.length) {
                ssize_t wrote = pwrite(self.fd, bytes + sent,
                                       (size_t)(data.length - sent),
                                       (off_t)(offset + written + sent));
                if (wrote < 0 && errno == EINTR) continue;
                if (wrote <= 0) {
                    writeFailed = YES;
                    self.writeErrno = wrote < 0 ? errno : 0;
                    break;
                }
                sent += wrote;
            }
            if (!writeFailed) {
                self.written[key] = @(written + (int64_t)data.length);
                self.totalWritten += (int64_t)data.length;
                if (self.totalBytes > 0)
                    fraction = (double)self.totalWritten / (double)self.totalBytes;
            }
        }
    }
    if (overflow) [self failWithError:LCSVError(@"下载分片大小不符，请重试。") rangeIgnored:NO];
    else if (writeFailed) {
        @synchronized (self) { self.writeFailed = YES; }
        [self failWithError:LCSVError(@"无法保存 IPA。") rangeIgnored:NO];
    }
    else [self reportFraction:fraction];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (!self.offsets) {
        if (error && !self.problem) self.problem = error;
        dispatch_semaphore_signal(self.done);
        return;
    }
    BOOL finished = NO, releaseSlot = NO;
    @synchronized (self) {
        NSNumber *key = @(task.taskIdentifier);
        if (!self.problem && !self.rangeIgnored) {
            if (error) self.problem = error;
            else if (self.written[key].longLongValue != self.expected[key].longLongValue)
                self.problem = LCSVError(@"下载分片大小不符，请重试。");
        }
        releaseSlot = [self.slotHeld containsObject:key];
        [self.slotHeld removeObject:key];
        finished = --self.remaining <= 0;
    }
    if (releaseSlot) dispatch_semaphore_signal(LCSVChunkSlots());
    if (finished) dispatch_semaphore_signal(self.done);
}
@end

static NSURL *FetchSingle(NSURL *url, NSURL *ipa, void (^progress)(double), NSError **error) {
    LCSVDownloadDelegate *delegate = [LCSVDownloadDelegate new];
    delegate.progress = progress;
    delegate.destination = ipa;
    delegate.done = dispatch_semaphore_create(0);
    delegate.lastReported = -2;
    delegate.fd = -1;
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.defaultSessionConfiguration;
    config.timeoutIntervalForRequest = 60;
    config.timeoutIntervalForResource = 3600;
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 1;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate
                                                     delegateQueue:queue];
    delegate.session = session;
    NSURLSessionDownloadTask *task = [session downloadTaskWithURL:url];
    [task resume];
    if (dispatch_semaphore_wait(delegate.done,
            dispatch_time(DISPATCH_TIME_NOW, 3660LL * NSEC_PER_SEC)) != 0) {
        [task cancel];
        if (!delegate.problem) delegate.problem = LCSVError(@"下载超时，请重试。");
    }
    [session finishTasksAndInvalidate];
    if (error) *error = delegate.problem;
    return delegate.problem ? nil : ipa;
}

// HEAD probe result cache (30s): repeated attempts/jobs against
// the same URL must not each pay a serial HEAD round-trip.
static NSMutableDictionary<NSString *, NSArray *> *LCSVProbeCache(void) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary new]; });
    return cache;
}
// Returns the merged IPA, or nil with *error nil when the
// caller should fall back to a single connection. Batch547
// (user: 音多下载合并大小不符/改): a chunked failure with an
// error also falls back once when *fallback is YES (download
// shape/server problem); local disk/save failures and timeouts
// set it NO -- a single connection cannot fix those.
static NSURL *FetchChunked(NSURL *url, NSURL *temp, NSURL *ipa,
                           void (^progress)(double), NSError **error,
                           BOOL *fallback) {
    if (fallback) *fallback = YES;
    int64_t total = 0;
    BOOL rangesOK = NO, probed = NO;
    NSString *cacheKey = url.absoluteString;
    @synchronized (LCSVProbeCache()) {
        NSArray *hit = LCSVProbeCache()[cacheKey];
        if (hit && -[(NSDate *)hit[0] timeIntervalSinceNow] < 30) {
            total = [hit[1] longLongValue];
            rangesOK = [hit[2] boolValue];
            probed = YES;
        }
    }
    if (!probed) {
        // HEAD probe: ranges + total size, no body wasted.
        NSMutableURLRequest *probe = [NSMutableURLRequest requestWithURL:url];
        probe.HTTPMethod = @"HEAD";
        probe.timeoutInterval = 8;
        NSURLSessionConfiguration *probeConfig = NSURLSessionConfiguration.defaultSessionConfiguration;
        probeConfig.timeoutIntervalForRequest = 8;
        NSURLSession *probeSession = [NSURLSession sessionWithConfiguration:probeConfig];
        dispatch_semaphore_t probeDone = dispatch_semaphore_create(0);
        __block NSHTTPURLResponse *probeResponse = nil;
        __block NSError *probeError = nil;
        [[probeSession dataTaskWithRequest:probe
                         completionHandler:^(NSData *data, NSURLResponse *response, NSError *err) {
            probeResponse = [response isKindOfClass:NSHTTPURLResponse.class]
                ? (NSHTTPURLResponse *)response : nil;
            probeError = err;
            dispatch_semaphore_signal(probeDone);
        }] resume];
        BOOL probeTimedOut = dispatch_semaphore_wait(probeDone,
            dispatch_time(DISPATCH_TIME_NOW, 9LL * NSEC_PER_SEC)) != 0;
        [probeSession invalidateAndCancel];
        if (probeTimedOut || probeError || !probeResponse) return nil;
        if (probeResponse.statusCode == 200) {
            total = probeResponse.expectedContentLength;
            NSString *ranges = [probeResponse valueForHTTPHeaderField:@"Accept-Ranges"];
            rangesOK = [ranges.lowercaseString containsString:@"bytes"];
        }
        // Cache definitive answers only (transient errors retry).
        @synchronized (LCSVProbeCache()) {
            if (LCSVProbeCache().count > 256) [LCSVProbeCache() removeAllObjects];
            LCSVProbeCache()[cacheKey] = @[NSDate.date, @(total), @(rangesOK)];
        }
    }
    // Small packages: one connection beats probe+chunk overhead.
    if (total <= 8 * 1024 * 1024 || !rangesOK) return nil;
    if (!HasFreeSpace(temp, total)) {
        if (fallback) *fallback = NO;
        if (error) *error = LCSVError(@"磁盘空间不足，无法下载 IPA。");
        return nil;
    }

    NSInteger chunks = (NSInteger)(total / (8 * 1024 * 1024));
    chunks = MAX(4, MIN(12, chunks));
    int64_t chunkSize = (total + chunks - 1) / chunks;

    // Preallocate the IPA; chunks pwrite into place in parallel.
    // Batch547: O_RDWR, not O_WRONLY -- the final ZIP-magic
    // check preads the head back through this fd, and pread on
    // a write-only fd fails (EBADF), which read as 合并大小不符
    // after an otherwise complete download.
    int fd = open(ipa.path.fileSystemRepresentation,
                  O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0 || ftruncate(fd, (off_t)total) != 0) {
        int saveErrno = errno;
        if (fd >= 0) close(fd);
        [NSFileManager.defaultManager removeItemAtURL:ipa error:nil];
        if (fallback) *fallback = NO;
        if (error) *error = LCSVError([NSString stringWithFormat:
            @"无法保存 IPA（错误 %d）。", saveErrno]);
        return nil;
    }
    LCSVDownloadDelegate *delegate = [LCSVDownloadDelegate new];
    delegate.progress = progress;
    delegate.totalBytes = total;
    delegate.fd = fd;
    delegate.offsets = [NSMutableDictionary new];
    delegate.expected = [NSMutableDictionary new];
    delegate.written = [NSMutableDictionary new];
    delegate.slotHeld = [NSMutableSet new];
    delegate.done = dispatch_semaphore_create(0);
    delegate.lastReported = -2;
    delegate.remaining = chunks;
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.defaultSessionConfiguration;
    config.timeoutIntervalForRequest = 60;
    config.timeoutIntervalForResource = 3600;
    config.HTTPMaximumConnectionsPerHost = chunks;
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 2;   // pwrite is serialized; fewer wakeups
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate
                                                     delegateQueue:queue];
    delegate.session = session;
    NSInteger created = 0;
    for (NSInteger i = 0; i < chunks; i++) {
        // Global connection budget: wait for a slot, but abandon
        // creation promptly when a sibling already failed.
        BOOL acquired = NO;
        while (!delegate.problem && !delegate.rangeIgnored) {
            if (dispatch_semaphore_wait(LCSVChunkSlots(),
                    dispatch_time(DISPATCH_TIME_NOW, 500LL * NSEC_PER_MSEC)) == 0) {
                acquired = YES;
                break;
            }
        }
        if (!acquired) break;
        int64_t start = i * chunkSize;
        int64_t end = MIN(total, start + chunkSize) - 1;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        [request setValue:[NSString stringWithFormat:@"bytes=%lld-%lld", start, end]
       forHTTPHeaderField:@"Range"];
        NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
        @synchronized (delegate) {
            NSNumber *key = @(task.taskIdentifier);
            delegate.offsets[key] = @(start);
            delegate.expected[key] = @(end - start + 1);
            delegate.written[key] = @0;
            [delegate.slotHeld addObject:key];
        }
        created++;
        [task resume];
    }
    if (created < chunks) [delegate abortUncreated:chunks - created];
    BOOL timedOut = dispatch_semaphore_wait(delegate.done,
        dispatch_time(DISPATCH_TIME_NOW, 3660LL * NSEC_PER_SEC)) != 0;
    if (timedOut) [session invalidateAndCancel];
    else [session finishTasksAndInvalidate];
    @synchronized (delegate) { delegate.closed = YES; }
    NSFileManager *files = NSFileManager.defaultManager;
    if (timedOut) {
        close(fd);
        [files removeItemAtURL:ipa error:nil];
        if (fallback) *fallback = NO;
        if (error) *error = LCSVError(@"下载超时，请重试。");
        return nil;
    }
    if (delegate.rangeIgnored && !delegate.problem) {
        close(fd);
        [files removeItemAtURL:ipa error:nil];
        return nil;   // fall back to single connection
    }
    // Batch547: final validation split apart -- head read
    // retries EINTR, close failure and size mismatch report
    // their own errno/byte counts instead of all collapsing
    // into 合并大小不符 with no numbers to locate from.
    unsigned char magic[4] = {0, 0, 0, 0};
    ssize_t magicRead = -1;
    int magicErrno = 0;
    do {
        magicRead = pread(fd, magic, 4, 0);
        magicErrno = magicRead < 0 ? errno : 0;
    } while (magicRead < 0 && magicErrno == EINTR);
    BOOL closeOK = close(fd) == 0;
    int closeErrno = closeOK ? 0 : errno;
    const unsigned char zip[4] = {'P', 'K', 3, 4};
    BOOL magicOK = magicRead == 4 && memcmp(magic, zip, 4) == 0;
    if (delegate.problem || delegate.totalWritten != total ||
        !closeOK || !magicOK) {
        [files removeItemAtURL:ipa error:nil];
        if (fallback) *fallback = !delegate.writeFailed;
        if (error) {
            if (delegate.writeFailed)
                *error = LCSVError([NSString stringWithFormat:
                    @"无法保存 IPA（写入错误 %d，已写 %lld/%lld 字节）。",
                    delegate.writeErrno, delegate.totalWritten, total]);
            else if (delegate.problem)
                *error = delegate.problem;
            else if (!closeOK)
                *error = LCSVError([NSString stringWithFormat:
                    @"保存 IPA 失败（关闭错误 %d，已写 %lld/%lld 字节），请重试。",
                    closeErrno, delegate.totalWritten, total]);
            else if (delegate.totalWritten != total)
                *error = LCSVError([NSString stringWithFormat:
                    @"下载合并大小不符（已写 %lld/%lld 字节），请重试。",
                    delegate.totalWritten, total]);
            else if (magicRead != 4)
                *error = LCSVError([NSString stringWithFormat:
                    @"读取下载文件头失败（错误 %d，已写 %lld/%lld 字节），请重试。",
                    magicErrno, delegate.totalWritten, total]);
            else
                *error = LCSVError(@"下载内容不是 IPA，请重试。");
        }
        return nil;
    }
    if (progress) progress(1);
    return ipa;
}

static NSURL *FetchIPA(NSURL *url, NSURL *temp, void (^progress)(double), NSError **error) {
    if (url.isFileURL) { if (progress) progress(1); return url; }
    NSURL *ipa = [temp URLByAppendingPathComponent:@"download.ipa"];
    NSError *chunkError = nil;
    BOOL fallback = YES;
    NSURL *result = FetchChunked(url, temp, ipa, progress, &chunkError, &fallback);
    if (result) return result;
    // Batch547: chunked download failed (not local disk/timeout)
    // -- one single-connection retry instead of handing the
    // failure straight to the row, where manual retry would
    // walk the same chunked path again.
    if (chunkError && !fallback) { if (error) *error = chunkError; return nil; }
    [NSFileManager.defaultManager removeItemAtURL:ipa error:nil];
    if (chunkError && progress) progress(0);
    NSError *singleError = nil;
    result = FetchSingle(url, ipa, progress, &singleError);
    if (!result) {
        if (error) *error = singleError ?: chunkError;
        return nil;
    }
    // Same ZIP-head check the chunked path applies; a fallback
    // that landed an error page must not reach extraction.
    int fd = open(ipa.path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    unsigned char magic[4] = {0, 0, 0, 0};
    ssize_t magicRead = fd >= 0 ? pread(fd, magic, 4, 0) : -1;
    if (fd >= 0) close(fd);
    const unsigned char zip[4] = {'P', 'K', 3, 4};
    if (magicRead != 4 || memcmp(magic, zip, 4) != 0) {
        [NSFileManager.defaultManager removeItemAtURL:ipa error:nil];
        if (error) *error = chunkError ?: LCSVError(@"下载内容不是 IPA，请重试。");
        return nil;
    }
    if (progress) progress(1);
    return ipa;
}

@interface LCSVAppUpdater ()
@property(nonatomic) BOOL busy, signerUnavailable;
@property(nonatomic,copy) NSString *status;
@property(nonatomic,strong) NSMutableSet<NSURL *> *prepared;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSString *> *failureByID;
// Batch421: unified job queue (update / new install / history).
// Downloads run up to 3 at a time (serial was why it felt so
// slow); signing+covering stays serial. Progress is per app.
@property(nonatomic,strong) NSMutableArray<NSMutableDictionary *> *jobs;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSDictionary *> *progressByID;
@property(nonatomic,strong) NSMutableDictionary<NSString *, NSArray *> *progressThrottle;
@property(nonatomic,strong) dispatch_semaphore_t downloadSlots, extractSlots, jobReady;
@property(nonatomic,strong) dispatch_queue_t handoffQueue;
@property(nonatomic,strong) NSOperationQueue *jobQueue;
@property(nonatomic) BOOL activationPending;
@property(nonatomic,strong) NSMutableArray<void (^)(void)> *deferredActions;
@property(nonatomic) UIBackgroundTaskIdentifier bgTask;
@property(nonatomic) BOOL working;
@property(nonatomic) NSTimeInterval lastAnnounce;   // main-queue only
@property(nonatomic) BOOL announcePending;          // main-queue only
@property(nonatomic) NSUInteger jobsTotal, jobsDone, coveredCount, pendingCount, handedCount;
@property(nonatomic,strong) NSMutableArray<NSString *> *failures;
@end

@implementation LCSVAppUpdater
+ (instancetype)shared {
    static LCSVAppUpdater *updater;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        updater = [self new];
        updater.prepared = [NSMutableSet new];
        updater.failureByID = [NSMutableDictionary new];
        updater.jobs = [NSMutableArray new];
        updater.progressByID = [NSMutableDictionary new];
        updater.progressThrottle = [NSMutableDictionary new];
        updater.downloadSlots = dispatch_semaphore_create(3);
        updater.extractSlots = dispatch_semaphore_create(1);   // Batch485: pipeline download(3) -> extract(1) -> sign(1), less IO contention
        updater.jobReady = dispatch_semaphore_create(0);
        updater.handoffQueue = dispatch_queue_create("LCSourceView.handoff", DISPATCH_QUEUE_SERIAL);
        // Bounded job operations: a 全部更新 batch queues here
        // instead of spawning one blocked global-pool thread per
        // job waiting on download/extract semaphores. 4 keeps the
        // download(3) -> extract(1) pipeline full.
        updater.jobQueue = [NSOperationQueue new];
        updater.jobQueue.maxConcurrentOperationCount = 4;
        updater.jobQueue.qualityOfService = NSQualityOfServiceUserInitiated;
        updater.deferredActions = [NSMutableArray new];
        updater.bgTask = UIBackgroundTaskInvalid;
        updater.failures = [NSMutableArray new];
    });
    return updater;
}
+ (void)activateAtHostStartup {
    if (!PrimaryHost()) return;
    LCSVAppUpdater *updater = LCSVAppUpdater.shared;
    @synchronized (updater) {
        if (updater.activationPending) return;
        updater.activationPending = YES;
    }
    // Off the host-startup synchronous path: hop past the first
    // runloop turn (first frame), then activate on a utility
    // queue. Race gate: start:/installApp: arriving while
    // activation is pending are deferred and replayed after it,
    // so no update/install can race the pending-cover swap --
    // the same ordering the old synchronous activation gave.
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                NSFileManager *files = NSFileManager.defaultManager;
                NSMutableArray *failed = [NSMutableArray new];
                NSUInteger updated = 0;
                for (NSURL *dir in LCSVInstalledDirectories()) {
                    NSURL *root = LCSVUpdateWorkspace(dir);
                    for (NSURL *work in [files contentsOfDirectoryAtURL:root includingPropertiesForKeys:nil options:0 error:nil]) {
                        if (![[NSUUID alloc] initWithUUIDString:work.lastPathComponent]) continue;
                        NSDictionary *receipt = LCSVReadUpdatePlist([work URLByAppendingPathComponent:@"Ready.plist"]);
                        if (receipt) {
                            NSString *reason = nil;
                            if (LCSVActivateUpdateWithReason(work, dir, receipt, &reason)) updated++;
                            else {
                                NSDictionary *original = receipt[@"original"];
                                id name = [original isKindOfClass:NSDictionary.class] ? original[@"name"] : nil;
                                [failed addObject:[NSString stringWithFormat:@"%@（%@）",
                                    [name isKindOfClass:NSString.class] ? name : @"未知应用",
                                    reason ?: @"原因未知"]];
                            }
                        }
                        RemoveAsync(work);
                    }
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSArray<void (^)(void)> *deferred = nil;
                    @synchronized (updater) {
                        updater.activationPending = NO;
                        deferred = updater.deferredActions.copy;
                        [updater.deferredActions removeAllObjects];
                    }
                    if (updated || failed.count) {
                        NSString *details = failed.count ? [@"。请重新更新：" stringByAppendingString:[failed componentsJoinedByString:@"、"]] : @"";
                        updater.status = [NSString stringWithFormat:@"已覆盖 %lu 个安装%@", (unsigned long)updated, details];
                        [updater announce];
                    }
                    if (updated) {
                        // Replay only after the refreshed installed
                        // snapshot is published, or a just-covered
                        // app still looks updatable and re-downloads.
                        [LCSVStore.shared refreshInstalledAppsWithCompletion:
                            ^(NSDictionary *installed) {
                                for (void (^action)(void) in deferred) action();
                            }];
                    } else {
                        for (void (^action)(void) in deferred) action();
                    }
                });
            });
        });
    });
}
// Returns YES when the action was deferred until startup
// activation finishes (caller must not proceed now).
- (BOOL)deferUntilActivated:(void (^)(void))action {
    @synchronized (self) {
        if (!self.activationPending) return NO;
        [self.deferredActions addObject:[action copy]];
        return YES;
    }
}
- (NSArray<LCSVInstalledVersion *> *)targets:(LCSVApp *)app {
    NSMutableArray *targets = [NSMutableArray new];
    if (LCSVIsSuppressedUpdateClaim(app)) return targets;
    for (LCSVInstalledVersion *target in LCSVStore.shared.installed[app.bundleID]) {
        BOOL isUpdate = [app isUpdateForVersion:target.version build:target.build];
        @synchronized (self) {
            // Batch424: prepared entries are pruned once the
            // installed copy reaches the feed version (covered
            // or host-restart applied), not kept forever.
            if (!isUpdate) [self.prepared removeObject:target.bundleURL];
            if (isUpdate && ![self.prepared containsObject:target.bundleURL])
                [targets addObject:target];
        }
    }
    return targets;
}
- (NSArray<LCSVApp *> *)allCatalogApps {
    NSMutableArray *apps = [NSMutableArray new];
    for (NSString *address in LCSVStore.shared.addresses) {
        LCSVCatalog *catalog = [LCSVStore.shared catalogFor:address];
        if (catalog.apps.count) [apps addObjectsFromArray:catalog.apps];
    }
    return apps;
}
// Fallback candidates with the same version/build as `app`,
// author-source pool first (Installed ordering), `app` first.
// byBundle/allApps are computed once per batch by the caller:
// recomputing LCSVUpdateCandidates over every catalog for every
// app made 全部更新 O(N^2) on the main thread.
- (NSArray<LCSVApp *> *)fallbackCandidatesFor:(LCSVApp *)app
                                     byBundle:(NSDictionary *)byBundle
                                      allApps:(NSArray<LCSVApp *> *)allApps {
    NSMutableArray *result = [NSMutableArray new];
    NSMutableSet *seen = [NSMutableSet new];
    if (app) { [result addObject:app]; [seen addObject:app]; }
    for (LCSVApp *candidate in byBundle[app.bundleID] ?: @[]) {
        if ([candidate.version isEqualToString:app.version] &&
            [(candidate.build ?: @"") isEqualToString:(app.build ?: @"")] &&
            ![seen containsObject:candidate]) {
            [seen addObject:candidate];
            [result addObject:candidate];
        }
    }
    if (result.count < 2) {
        // New install: no installed copy, so update candidates
        // are empty; scan catalogs for the same bundle/version.
        for (LCSVApp *candidate in allApps) {
            if ([candidate.bundleID isEqualToString:app.bundleID] &&
                [candidate.version isEqualToString:app.version] &&
                [(candidate.build ?: @"") isEqualToString:(app.build ?: @"")] &&
                candidate.download && ![seen containsObject:candidate]) {
                [seen addObject:candidate];
                [result addObject:candidate];
            }
        }
    }
    return result;
}
- (BOOL)canPrepareUpdate:(LCSVApp *)app { return [self targets:app].count > 0; }
- (NSArray<LCSVApp *> *)availableUpdates:(NSArray<LCSVApp *> *)apps
                       targetsByBundleID:(NSMutableDictionary *)targetsByBundleID {
    NSMutableArray *result = [NSMutableArray new];
    for (LCSVApp *app in LCSVPreferredUpdates(apps, LCSVStore.shared.installed)) {
        NSArray *targets = [self targets:app];
        if (targets.count) {
            [result addObject:app];
            if (targetsByBundleID && app.bundleID) targetsByBundleID[app.bundleID] = targets;
        }
    }
    return result;
}
- (NSArray<LCSVApp *> *)availableUpdates:(NSArray<LCSVApp *> *)apps {
    return [self availableUpdates:apps targetsByBundleID:nil];
}
- (void)announce {
    // Global 4Hz coalescing with a trailing post: progress from
    // several jobs (plus signing callbacks) must not reconfigure
    // rows unboundedly. Nothing is lost -- the trailing announce
    // reads the latest progress/status when it fires.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self announce]; });
        return;
    }
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval elapsed = now - self.lastAnnounce;
    if (elapsed >= 0.25) {
        self.lastAnnounce = now;
        [NSNotificationCenter.defaultCenter postNotificationName:LCSVAppUpdateChanged object:self];
        return;
    }
    if (self.announcePending) return;
    self.announcePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)((0.25 - elapsed) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        self.announcePending = NO;
        self.lastAnnounce = NSDate.date.timeIntervalSince1970;
        [NSNotificationCenter.defaultCenter postNotificationName:LCSVAppUpdateChanged object:self];
    });
}
- (NSDictionary *)progressForBundleID:(NSString *)bundleID {
    if (!bundleID) return nil;
    @synchronized (self) { return self.progressByID[bundleID]; }
}
- (NSString *)failureForBundleID:(NSString *)bundleID {
    if (!bundleID) return nil;
    @synchronized (self) { return self.failureByID[bundleID]; }
}
- (void)recordFailure:(NSString *)reason forJob:(NSMutableDictionary *)job {
    LCSVApp *app = job[@"app"];
    NSString *bundleID = app.bundleID ?: app.name;
    @synchronized (self) { self.failureByID[bundleID] = reason; }
}
- (void)setProgress:(double)fraction stage:(NSString *)stage forJob:(NSMutableDictionary *)job {
    LCSVApp *app = job[@"app"];
    NSString *bundleID = app.bundleID ?: app.name;
    NSString *label = job[@"label"] ?: app.name;
    // Central coalescing: signing/unknown-progress callbacks can
    // fire unboundedly. Same stage + same integer percent (or
    // repeated indeterminate) never re-announces; same-stage
    // determinate ticks are capped at 4Hz. Stage changes and
    // 0%/100% always pass, so no transition is lost.
    long percent = fraction >= 0 ? lround(MIN(1, fraction) * 100) : -1;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    @synchronized (self) {
        NSArray *last = bundleID ? self.progressThrottle[bundleID] : nil;
        BOOL sameStage = [last[0] isEqualToString:stage ?: @""];
        if (sameStage && [last[1] longValue] == percent) return;
        if (sameStage && percent > 0 && percent < 100 &&
            now - [last[2] doubleValue] < 0.25) return;
        if (bundleID) self.progressThrottle[bundleID] = @[stage ?: @"", @(percent), @(now)];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (self) {
            self.progressByID[bundleID] = @{@"fraction": @(fraction), @"stage": stage ?: @""};
        }
        NSString *percentText = fraction >= 0
            ? [NSString stringWithFormat:@" %ld%%", (long)lround(MIN(1, fraction) * 100)] : @"";
        self.status = [NSString stringWithFormat:@"%@ %lu/%lu · %@ · %@%@",
            [job[@"type"] isEqual:@"install"] ? @"正在下载" : @"正在更新",
            (unsigned long)MIN(self.jobsDone + 1, MAX(self.jobsTotal, 1)),
            (unsigned long)MAX(self.jobsTotal, 1), label, stage ?: @"", percentText];
        [self announce];
    });
}
- (void)clearProgressForJob:(NSMutableDictionary *)job {
    LCSVApp *app = job[@"app"];
    NSString *bundleID = app.bundleID ?: app.name;
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (self) { [self.progressByID removeObjectForKey:bundleID]; }
        [self announce];
    });
}
- (BOOL)hasJobForBundleID:(NSString *)bundleID {
    @synchronized (self) {
        for (NSMutableDictionary *job in self.jobs)
            if ([((LCSVApp *)job[@"app"]).bundleID isEqual:bundleID]) return YES;
    }
    return NO;
}
// Batch424 background protection: one background task spans
// the whole active batch (download/extract/sign/handoff
// polling). On expiration it is renewed while jobs remain;
// it is always ended when the queue empties. (A background
// NSURLSession needs host app-delegate event handling we do
// not own, so background-task protection is the guarantee.)
- (void)beginBackgroundProtection {
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (self) { if (self.bgTask != UIBackgroundTaskInvalid) return; }
        __weak LCSVAppUpdater *weakSelf = self;
        UIBackgroundTaskIdentifier task = [UIApplication.sharedApplication
            beginBackgroundTaskWithName:@"SimpleAppUpdate" expirationHandler:^{
                LCSVAppUpdater *strongSelf = weakSelf;
                UIBackgroundTaskIdentifier old;
                @synchronized (strongSelf) { old = strongSelf.bgTask; strongSelf.bgTask = UIBackgroundTaskInvalid; }
                if (old != UIBackgroundTaskInvalid)
                    [UIApplication.sharedApplication endBackgroundTask:old];
                BOOL active;
                @synchronized (strongSelf) { active = strongSelf.jobs.count > 0; }
                if (active) [strongSelf beginBackgroundProtection];
            }];
        @synchronized (self) {
            if (self.jobs.count) self.bgTask = task;
            else [UIApplication.sharedApplication endBackgroundTask:task];
        }
    });
}
- (void)endBackgroundProtection {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIBackgroundTaskIdentifier task;
        @synchronized (self) { task = self.bgTask; self.bgTask = UIBackgroundTaskInvalid; }
        if (task != UIBackgroundTaskInvalid)
            [UIApplication.sharedApplication endBackgroundTask:task];
    });
}
- (void)maybeFinalize {
    NSMutableArray *lines = nil;
    BOOL coveredAny = NO;
    @synchronized (self) {
        if (self.jobs.count || self.working) return;
        coveredAny = self.coveredCount > 0;
        lines = [NSMutableArray new];
        if (self.coveredCount)
            [lines addObject:[NSString stringWithFormat:@"已更新 %lu 个。", (unsigned long)self.coveredCount]];
        if (self.pendingCount)
            [lines addObject:[NSString stringWithFormat:@"%lu 个待重启生效。", (unsigned long)self.pendingCount]];
        if (self.handedCount)
            [lines addObject:[NSString stringWithFormat:@"已交宿主安装 %lu 个，在 App 页查看。", (unsigned long)self.handedCount]];
        [lines addObjectsFromArray:self.failures];
        [self.failures removeAllObjects];
        self.coveredCount = 0; self.pendingCount = 0; self.handedCount = 0;
        self.jobsTotal = 0; self.jobsDone = 0;
        self.busy = NO;
    }
    [self endBackgroundProtection];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.status = [lines componentsJoinedByString:@"\n"];
        // Direct covers changed the installed bundles: refresh
        // the installed list once for the whole batch (same as
        // new-install completion). 待重启 covers nothing yet.
        if (coveredAny) [LCSVStore.shared refreshInstalledApps];
        [self announce];
    });
}
- (void)finishJob:(NSMutableDictionary *)job {
    RemoveAsync(job[@"temp"]);   // Batch485: IPA + extracted tree unlink off the worker
    [self clearProgressForJob:job];
    @synchronized (self) {
        [self.jobs removeObject:job];
        LCSVApp *jobApp = job[@"app"];
        [self.progressThrottle removeObjectForKey:jobApp.bundleID ?: jobApp.name ?: @""];
        self.jobsDone++;
    }
    [self maybeFinalize];
}

// Start the download as soon as the job is queued (max 3 at
// once); extraction no longer holds a download slot, and the
// serial worker takes whichever job is ready first instead of
// head-of-line blocking on the first queued download.
- (void)enqueueJob:(NSMutableDictionary *)job {
    @synchronized (self) {
        [self.jobs addObject:job];
        self.jobsTotal++;
        LCSVApp *jobApp = job[@"app"];
        [self.failureByID removeObjectForKey:jobApp.bundleID ?: jobApp.name];
    }
    self.busy = YES;
    [self beginBackgroundProtection];
    [self setProgress:0 stage:@"等待下载" forJob:job];
    [self.jobQueue addOperationWithBlock:^{
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *temp = [files.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        job[@"temp"] = temp;
        NSError *error = nil;
        NSURL *source = nil;
        BOOL isInstall = [job[@"type"] isEqual:@"install"];
        // Candidate URLs: primary first, then same-version
        // fallbacks from other sources (404 / bad IPA retries
        // the next source instead of failing the row).
        NSArray *candidates = job[@"candidates"] ?: @[];
        NSMutableArray *attempts = [NSMutableArray new];
        if (job[@"url"]) [attempts addObject:@{@"url": job[@"url"], @"app": job[@"app"]}];
        for (LCSVApp *candidate in candidates) {
            if (candidate.download && ![candidate.download isEqual:job[@"url"]])
                [attempts addObject:@{@"url": candidate.download, @"app": candidate}];
        }
        NSMutableArray *attemptNotes = [NSMutableArray new];
        if ([files createDirectoryAtURL:temp withIntermediateDirectories:NO attributes:nil error:&error]) {
            for (NSDictionary *attempt in attempts) {
                NSURL *attemptDir = [temp URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
                [files createDirectoryAtURL:attemptDir withIntermediateDirectories:NO attributes:nil error:nil];
                dispatch_semaphore_wait(self.downloadSlots, DISPATCH_TIME_FOREVER);
                NSError *attemptError = nil;
                NSURL *ipa = FetchIPA(attempt[@"url"], attemptDir, ^(double fraction) {
                    [self setProgress:(isInstall ? (fraction < 0 ? -1 : fraction * 0.95)
                                                  : (fraction < 0 ? -1 : fraction * 0.5))
                                stage:@"下载" forJob:job];
                }, &attemptError);
                dispatch_semaphore_signal(self.downloadSlots);
                LCSVApp *attemptAppEarly = attempt[@"app"];
                if (!ipa && ([attemptError.localizedDescription isEqual:@"HTTP 404"] ||
                             [attemptError.localizedDescription isEqual:@"HTTP 410"]))
                    LCSVSuppressUpdateClaim(attemptAppEarly);   // dead link: stop re-prompting
                if (ipa && isInstall) {
                    // Batch425: compare the feed claim with the IPA
                    // actually downloaded. If the claim is higher
                    // than what is inside, installing it would
                    // instantly re-prompt an impossible update;
                    // remember the claim once the host installs.
                    if ([attempt[@"url"] isEqual:attemptAppEarly.download]) {
                        NSString *actualID, *actualVersion, *actualBuild;
                        if (LCSVPeekIPAIdentity(ipa, &actualID, &actualVersion, &actualBuild) &&
                            [actualID isEqual:attemptAppEarly.bundleID] &&
                            [attemptAppEarly isUpdateForVersion:actualVersion build:actualBuild])
                            job[@"suppressApps"] = @[attemptAppEarly, job[@"app"]];
                    }
                    source = ipa; error = nil; break;
                }
                if (ipa) {
                    [self setProgress:-1 stage:@"解压" forJob:job];
                    // Newest installed copy being updated: the IPA
                    // must beat it, not equal the feed claim.
                    NSString *installedVersion = nil, *installedBuild = nil;
                    for (LCSVInstalledVersion *target in job[@"targets"] ?: @[]) {
                        NSComparisonResult order;
                        if (!installedVersion ||
                            (LCSVCompareVersions(target.version, installedVersion, &order) &&
                             order == NSOrderedDescending) ||
                            ([target.version isEqual:installedVersion] &&
                             LCSVCompareVersions(target.build, installedBuild, &order) &&
                             order == NSOrderedDescending)) {
                            installedVersion = target.version;
                            installedBuild = target.build;
                        }
                    }
                    dispatch_semaphore_wait(self.extractSlots, DISPATCH_TIME_FOREVER);
                    source = LCSVExtractUpdate(ipa, attemptDir, attempt[@"app"],
                                               installedVersion, installedBuild,
                                               ^(double fraction) {
                        [self setProgress:(fraction < 0 ? -1 : 0.5 + fraction * 0.2)
                                    stage:@"解压" forJob:job];
                    }, &attemptError);
                    // Extracted: the IPA itself is
                    // dead weight on disk from here on.
                    if (source) [files removeItemAtURL:ipa error:nil];
                    dispatch_semaphore_signal(self.extractSlots);
                    if (source) {
                        // Actual inside vs feed claim: if the claim
                        // is still higher after this update, record
                        // it on success so it does not re-prompt.
                        NSDictionary *info = LCSVReadUpdatePlist(
                            [source URLByAppendingPathComponent:@"Info.plist"]);
                        NSString *actualVersion = [info[@"CFBundleShortVersionString"] description];
                        NSString *actualBuild = [info[@"CFBundleVersion"] description];
                        if ([attemptAppEarly isUpdateForVersion:actualVersion
                                                          build:actualBuild])
                            job[@"suppressApps"] = @[attemptAppEarly, job[@"app"]];
                        if (attemptNotes.count)
                            job[@"fallbackNote"] = [attemptNotes componentsJoinedByString:@"；"];
                        error = nil;
                        break;
                    }
                }
                error = attemptError ?: LCSVError(@"无法读取 IPA");
                LCSVApp *attemptApp = attempt[@"app"];
                [attemptNotes addObject:[NSString stringWithFormat:@"%@：%@",
                    attemptApp.sourceName ?: @"源", error.localizedDescription]];
            }
        }
        if (!source && attemptNotes.count > 1)
            error = LCSVError([attemptNotes componentsJoinedByString:@"；"]);
        job[@"source"] = source ?: NSNull.null;
        job[@"error"] = error ?: NSNull.null;
        @synchronized (self) { job[@"downloadedFlag"] = @YES; }
        dispatch_semaphore_signal(self.jobReady);
        [self drainJobs];
    }];
    [self drainJobs];
}
- (void)drainJobs {
    @synchronized (self) {
        if (self.working) return;
        self.working = YES;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        while (YES) { @autoreleasepool {
            NSMutableDictionary *job = nil;
            BOOL anyJobs = NO;
            @synchronized (self) {
                anyJobs = self.jobs.count > 0;
                for (NSMutableDictionary *candidate in self.jobs) {
                    if ([candidate[@"downloadedFlag"] boolValue] &&
                        ![candidate[@"handing"] boolValue] &&
                        ![candidate[@"processing"] boolValue]) { job = candidate; break; }
                }
                if (job) job[@"processing"] = @YES;
            }
            if (!anyJobs) break;
            if (!job) {
                // Wait for the next download to land (bounded
                // re-check so a missed signal cannot wedge us).
                dispatch_semaphore_wait(self.jobReady,
                    dispatch_time(DISPATCH_TIME_NOW, 5LL * NSEC_PER_SEC));
                continue;
            }
            LCSVApp *app = job[@"app"];
            NSError *error = nil;
            NSURL *source = nil;
            @synchronized (self) {
                error = job[@"error"] == NSNull.null ? nil : job[@"error"];
                source = job[@"source"] == NSNull.null ? nil : job[@"source"];
            }
            if (!source) {
                [self recordFailure:error.localizedDescription ?: @"无法读取 IPA" forJob:job];
                @synchronized (self) {
                    [self.failures addObject:[NSString stringWithFormat:@"%@：%@",
                        job[@"label"] ?: app.name,
                        error.localizedDescription ?: @"无法读取 IPA"]];
                }
                [self finishJob:job];
                continue;
            }
            if ([job[@"type"] isEqual:@"install"]) {
                // Batch424: handoff polling runs on its own
                // serial queue (host takes one at a time) and
                // no longer blocks the download/update worker
                // for up to 30 minutes.
                @synchronized (self) { job[@"handing"] = @YES; }
                dispatch_async(self.handoffQueue, ^{
                    [self setProgress:0.97 stage:@"安装" forJob:job];
                    NSError *handError = [self handToHostInstaller:source app:app];
                    if (!handError) {
                        @synchronized (self) { self.handedCount++; }
                        for (LCSVApp *claim in job[@"suppressApps"] ?: @[])
                            LCSVSuppressUpdateClaim(claim);
                    }
                    if (handError) {
                        [self recordFailure:handError.localizedDescription forJob:job];
                        @synchronized (self) {
                            [self.failures addObject:[NSString stringWithFormat:@"%@：%@",
                                job[@"label"] ?: app.name, handError.localizedDescription]];
                        }
                    }
                    [self finishJob:job];
                });
                continue;
            }
            BOOL signerTimedOut = NO;
            NSArray *targets = job[@"targets"];
            for (NSUInteger targetIndex = 0; targetIndex < targets.count; targetIndex++) {
                LCSVInstalledVersion *target = targets[targetIndex];
                BOOL covered = NO;
                // Last (usually only) target stages by rename
                // instead of copying the whole bundle again.
                error = PrepareCopy(source, app, target,
                                    targetIndex + 1 == targets.count,
                                    ^(double fraction) {
                    [self setProgress:(fraction < 0 ? -1 : 0.7 + fraction * 0.25)
                                stage:@"签名" forJob:job];
                }, &covered);
                if (error) {
                    // Encrypted appex: the host can never patch
                    // this package; stop re-prompting this claim.
                    if ([error.localizedDescription containsString:@"decrypted"])
                        LCSVSuppressUpdateClaim(app);
                    [self recordFailure:error.localizedDescription forJob:job];
                    @synchronized (self) {
                        [self.prepared removeObject:target.bundleURL];
                        [self.failures addObject:[NSString stringWithFormat:@"%@：%@",
                            target.bundleURL.lastPathComponent, error.localizedDescription]];
                    }
                } else {
                    for (LCSVApp *claim in job[@"suppressApps"] ?: @[])
                        LCSVSuppressUpdateClaim(claim);
                    @synchronized (self) {
                        // Only 待重启 stays in prepared; a direct
                        // cover is done and must not block the
                        // next update forever.
                        if (covered) { [self.prepared removeObject:target.bundleURL]; self.coveredCount++; }
                        else { [self.prepared addObject:target.bundleURL]; self.pendingCount++; }
                    }
                    [self setProgress:1 stage:(covered ? @"已更新" : @"待重启") forJob:job];
                }
                if ([error.domain isEqual:SignTimeout]) { signerTimedOut = YES; break; }
            }
            [self finishJob:job];
            if (signerTimedOut) {
                // Batch424: signer timeout is a cooldown, not a
                // permanent disable. Queued updates in this
                // batch are dropped with a row reason; the next
                // manual tap retries (start: clears the flag),
                // and the flag also auto-clears after 30s so
                // the buttons come back on their own.
                NSMutableArray *dropped = [NSMutableArray new];
                @synchronized (self) {
                    self.signerUnavailable = YES;
                    for (NSMutableDictionary *queued in self.jobs.copy)
                        if (![queued[@"type"] isEqual:@"install"] &&
                            ![queued[@"processing"] boolValue]) {
                            [dropped addObject:queued];
                        }
                }
                for (NSMutableDictionary *queued in dropped) {
                    [self recordFailure:@"宿主签名超时，已取消，可重试。" forJob:queued];
                    @synchronized (self) {
                        [self.failures addObject:[NSString stringWithFormat:@"%@：宿主签名超时，已取消，可重试。",
                            queued[@"label"] ?: ((LCSVApp *)queued[@"app"]).name]];
                    }
                    [self finishJob:queued];
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30LL * NSEC_PER_SEC),
                               dispatch_get_main_queue(), ^{
                    @synchronized (self) { self.signerUnavailable = NO; }
                    [self announce];
                });
                [self announce];
            }
        }}
        @synchronized (self) { self.working = NO; }
        [self maybeFinalize];
        // Jobs may have arrived while the worker wound down.
        BOOL restart = NO;
        @synchronized (self) { restart = self.jobs.count > 0; }
        if (restart) [self drainJobs];
    });
}
// Batch423 (user: 全部修/解决方案换目录): Inbox is a system
// folder -- creating Documents/Inbox failed on device with
// no permission, so the handoff died before the notification
// and the download vanished. Hand the IPA from our own
// Documents/SimpleInstalls folder instead: the host installs
// any readable local IPA file. It only auto-deletes Inbox
// files, so completion is judged by polling the installed
// list for this bundleID, and we delete the package
// ourselves once installed (or on timeout). Installs are
// handed over strictly one at a time -- the host drops
// install requests while busy, with no error.
- (NSDictionary *)installedSnapshotFor:(NSString *)bundleID
                        from:(NSDictionary *)installed {
    // Baseline entries carry version/build plus bundle inode
    // and Info.plist mtime, so a same-version reinstall (set of
    // versions unchanged) is still detected as completion.
    NSMutableDictionary *snapshot = [NSMutableDictionary new];
    for (LCSVInstalledVersion *v in installed[bundleID] ?: @[]) {
        struct stat bundleStat, infoStat;
        long long inode = 0;
        double mtime = 0;
        if (stat(v.bundleURL.path.fileSystemRepresentation, &bundleStat) == 0)
            inode = (long long)bundleStat.st_ino;
        NSString *infoPath = [v.bundleURL.path stringByAppendingPathComponent:@"Info.plist"];
        if (stat(infoPath.fileSystemRepresentation, &infoStat) == 0)
            mtime = infoStat.st_mtimespec.tv_sec + infoStat.st_mtimespec.tv_nsec / 1e9;
        snapshot[v.bundleURL.path] = [NSString stringWithFormat:@"%@|%@|%lld|%.3f",
                                      v.version ?: @"", v.build ?: @"", inode, mtime];
    }
    return snapshot;
}
- (NSDictionary *)scanInstalledAndWait {
    // Wait for the scan to actually finish and publish; reading
    // `installed` immediately after refreshInstalledApps used
    // the pre-scan snapshot and could misjudge completion.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSDictionary *result = nil;
    [LCSVStore.shared refreshInstalledAppsWithCompletion:^(NSDictionary *installed) {
        result = installed;
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60LL * NSEC_PER_SEC)) != 0)
        return LCSVStore.shared.installed;
    return result ?: @{};
}
// Cheap change signature: stat the installed directories and
// the target's existing bundles only. A host install/reinstall
// changes a directory entry or a bundle/Info.plist stamp; when
// the signature is unchanged a full installed-apps scan (every
// bundle's plists) cannot find anything new for this target.
- (NSString *)installedSignatureFor:(NSDictionary *)before {
    NSMutableString *signature = [NSMutableString new];
    for (NSURL *dir in LCSVInstalledDirectories()) {
        struct stat st;
        if (stat(dir.path.fileSystemRepresentation, &st) == 0)
            [signature appendFormat:@"%@|%lld|%lld.%09ld;", dir.path,
             (long long)st.st_ino, (long long)st.st_mtimespec.tv_sec,
             (long)st.st_mtimespec.tv_nsec];
        else [signature appendFormat:@"%@|none;", dir.path];
    }
    for (NSString *path in [before.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        struct stat bundleStat, infoStat;
        long long inode = 0; double mtime = 0;
        if (stat(path.fileSystemRepresentation, &bundleStat) == 0)
            inode = (long long)bundleStat.st_ino;
        NSString *infoPath = [path stringByAppendingPathComponent:@"Info.plist"];
        if (stat(infoPath.fileSystemRepresentation, &infoStat) == 0)
            mtime = infoStat.st_mtimespec.tv_sec + infoStat.st_mtimespec.tv_nsec / 1e9;
        [signature appendFormat:@"%@|%lld|%.3f;", path, inode, mtime];
    }
    return signature;
}
- (NSError *)handToHostInstaller:(NSURL *)ipa app:(LCSVApp *)app {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *documents = [files URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if (!documents) return LCSVError(@"无法访问文档目录。");
    NSURL *folder = [documents URLByAppendingPathComponent:@"SimpleInstalls" isDirectory:YES];
    NSError *error = nil;
    [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error];
    if (error) return error;
    // Clean our own stale handoffs from earlier runs.
    for (NSURL *old in [files contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:0 error:nil]) {
        NSDate *modified = nil;
        [old getResourceValue:&modified forKey:NSURLContentModificationDateKey error:nil];
        if (modified && [modified timeIntervalSinceNow] < -86400)
            [files removeItemAtURL:old error:nil];
    }
    NSURL *destination = [folder URLByAppendingPathComponent:
        [NSString stringWithFormat:@"Simple-%@.ipa", NSUUID.UUID.UUIDString]];
    // Space precheck only when staging will really copy (a
    // same-volume rename needs no extra space).
    {
        struct stat ipaStat;
        id sourceVolume = nil, folderVolume = nil;
        [ipa getResourceValue:&sourceVolume forKey:NSURLVolumeIdentifierKey error:nil];
        [folder getResourceValue:&folderVolume forKey:NSURLVolumeIdentifierKey error:nil];
        BOOL renameOnly = InTemporaryDirectory(ipa) && sourceVolume &&
                          [sourceVolume isEqual:folderVolume];
        if (!renameOnly && stat(ipa.path.fileSystemRepresentation, &ipaStat) == 0 &&
            !HasFreeSpace(folder, (int64_t)ipaStat.st_size))
            return LCSVError(@"磁盘空间不足，无法交宿主安装。");
    }
    if (!StageItem(ipa, destination, InTemporaryDirectory(ipa), &error)) return error;
    void (^post)(void) = ^{
        dispatch_sync(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:@"InstallAppNotification"
                                                              object:@{@"url": destination}];
        });
    };
    // Baseline AFTER a completed scan (see scanInstalledAndWait).
    NSDictionary *before = [self installedSnapshotFor:app.bundleID
                                                 from:[self scanInstalledAndWait]];
    NSString *signature = [self installedSignatureFor:before];
    NSDate *started = NSDate.date;
    // Host posts this on every install/uninstall: wake on the
    // notification instead of full-scanning every 2s for up to
    // 30 minutes (900 scans). Fallback wakes back off 2s -> 10s
    // and only stat directories/target bundles; a full scan runs
    // only when the signature moved or the host notified.
    dispatch_semaphore_t changed = dispatch_semaphore_create(0);
    id observer = [NSNotificationCenter.defaultCenter
        addObserverForName:@"LCUIAppListDidChangeNotification" object:nil queue:nil
                usingBlock:^(NSNotification *note) {
                    dispatch_semaphore_signal(changed);
                }];
    post();
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30 * 60];
    NSTimeInterval nextPost = 20;
    NSTimeInterval waitInterval = 2;
    NSError *result = nil;
    while (YES) {
        BOOL notified = dispatch_semaphore_wait(changed,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitInterval * NSEC_PER_SEC))) == 0;
        waitInterval = MIN(waitInterval * 1.5, 10);
        NSString *nowSignature = [self installedSignatureFor:before];
        if (notified || ![nowSignature isEqualToString:signature]) {
            signature = nowSignature;
            NSDictionary *now = [self installedSnapshotFor:app.bundleID
                                                      from:[self scanInstalledAndWait]];
            if (now.count && ![now isEqualToDictionary:before]) break;
            signature = [self installedSignatureFor:before];
        }
        if ([NSDate.date compare:deadline] != NSOrderedAscending) {
            // Batch424: timeout does NOT delete the package --
            // the host may still be installing it. It stays in
            // SimpleInstalls (stale-cleaned after a day) and
            // the row says so.
            result = LCSVError(@"宿主长时间未完成安装，安装包已保留，可稍后重试。");
            break;
        }
        if (-[started timeIntervalSinceNow] >= nextPost) {
            nextPost += 60;
            post();
        }
    }
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    if (result) return result;
    // Installed: clean the package ourselves, refresh rows.
    [files removeItemAtURL:destination error:nil];
    dispatch_async(dispatch_get_main_queue(), ^{
        [LCSVStore.shared refreshInstalledApps];
    });
    return nil;
}
- (void)installApp:(LCSVApp *)app downloadURL:(NSURL *)url label:(NSString *)label {
    if (!app || !url) return;
    if ([self deferUntilActivated:^{ [self installApp:app downloadURL:url label:label]; }])
        return;
    if (!PrimaryHost()) {
        self.status = @"请在主 LiveContainer 中安装应用。";
        [self announce];
        return;
    }
    if ([self hasJobForBundleID:app.bundleID]) return;
    // Same-version fallback sources only for a plain new
    // install (history installs target an older version whose
    // identity is the chosen URL; never substitute latest).
    NSArray *candidates = @[];
    if ([url isEqual:app.download]) {
        NSArray *allApps = [self allCatalogApps];
        NSDictionary *byBundle = LCSVUpdateCandidates(allApps, LCSVStore.shared.installed);
        candidates = [self fallbackCandidatesFor:app byBundle:byBundle allApps:allApps];
    }
    [self enqueueJob:[@{
        @"type": @"install", @"app": app, @"url": url,
        @"label": label ?: app.name,
        @"candidates": candidates,
    } mutableCopy]];
}
- (void)start:(NSArray<LCSVApp *> *)apps {
    if (!apps.count) return;
    if ([self deferUntilActivated:^{ [self start:apps]; }]) return;
    // Manual retry after a signer timeout: clear the cooldown.
    @synchronized (self) { self.signerUnavailable = NO; }
    if (!PrimaryHost()) {
        self.status = @"请在主 LiveContainer 中更新应用。"; [self announce];
        return;
    }
    // Whole batch computed once: targets per app, catalog list
    // and fallback candidates are shared, not rebuilt per app.
    NSMutableDictionary *targetsByBundleID = [NSMutableDictionary new];
    NSArray<LCSVApp *> *available = [self availableUpdates:apps
                                        targetsByBundleID:targetsByBundleID];
    if (!available.count) return;
    NSArray *allApps = [self allCatalogApps];
    NSDictionary *byBundle = LCSVUpdateCandidates(allApps, LCSVStore.shared.installed);
    NSMutableSet<NSString *> *jobBundleIDs = [NSMutableSet new];
    @synchronized (self) {
        for (NSMutableDictionary *job in self.jobs) {
            NSString *bundleID = ((LCSVApp *)job[@"app"]).bundleID;
            if (bundleID) [jobBundleIDs addObject:bundleID];
        }
    }
    for (LCSVApp *app in available) {
        if (app.bundleID && [jobBundleIDs containsObject:app.bundleID]) continue;
        [self enqueueJob:[@{
            @"type": @"update", @"app": app, @"url": app.download,
            @"targets": targetsByBundleID[app.bundleID] ?: @[],
            @"label": app.name,
            @"candidates": [self fallbackCandidatesFor:app byBundle:byBundle allApps:allApps],
        } mutableCopy]];
    }
}
@end
