#import "UpdateIPA.h"
#import "AppUpdateFiles.h"
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <limits.h>
#import <string.h>
#import <stdlib.h>
#import <time.h>
#import <errno.h>
#import <math.h>
#import <sys/mman.h>
#import <zlib.h>

// The iPhoneOS SDK ships libarchive's link stub without its public headers.
struct archive;
struct archive_entry;
extern struct archive *archive_read_new(void);
extern int archive_read_support_format_zip(struct archive *);
extern int archive_read_open_filename(struct archive *, const char *, size_t);
extern int archive_read_next_header(struct archive *, struct archive_entry **);
extern long archive_read_data(struct archive *, void *, size_t);
extern int archive_read_free(struct archive *);
extern const char *archive_entry_pathname(struct archive_entry *);
extern mode_t archive_entry_filetype(struct archive_entry *);
extern mode_t archive_entry_perm(struct archive_entry *);
extern const char *archive_entry_hardlink(struct archive_entry *);
extern const char *archive_entry_symlink(struct archive_entry *);
extern long long archive_entry_size(struct archive_entry *);

static BOOL ValidExecutable(NSURL *bundle, NSDictionary *info) {
    NSString *name = [info objectForKey:@"CFBundleExecutable"];
    if (![name isKindOfClass:NSString.class] || !name.length || ![name isEqual:name.lastPathComponent] ||
        [name isEqual:@"."] || [name isEqual:@".."]) return NO;
    NSString *path = [bundle.path stringByAppendingPathComponent:name];
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return NO;
    // A symlinked executable must resolve inside the bundle.
    char resolved[PATH_MAX], root[PATH_MAX];
    if (!realpath(path.fileSystemRepresentation, resolved) ||
        !realpath(bundle.path.fileSystemRepresentation, root)) return NO;
    size_t rootLen = strlen(root);
    return strncmp(resolved, root, rootLen) == 0 && resolved[rootLen] == '/';
}

// Batch424: Frameworks/*.framework commonly contain relative
// symlinks (Versions/Current -> A, Foo -> Versions/Current/Foo);
// rejecting every symlink failed whole legitimate IPAs. Allow
// relative links whose lexical resolution stays inside the
// extracted bundle; reject absolute or traversing links.
static BOOL SafeSymlinkTarget(NSString *linkPath, NSString *target, NSString *bundlePath) {
    if (!target.length || [target hasPrefix:@"/"]) return NO;
    NSString *dir = linkPath.stringByDeletingLastPathComponent;
    NSMutableArray *parts = [NSMutableArray arrayWithArray:dir.pathComponents];
    for (NSString *part in target.pathComponents) {
        if ([part isEqual:@"."] || [part isEqual:@"/"]) continue;
        if ([part isEqual:@".."]) {
            if (!parts.count) return NO;
            [parts removeLastObject];
        } else [parts addObject:part];
    }
    NSString *resolved = [NSString pathWithComponents:parts];
    if (![bundlePath hasPrefix:@"/"]) bundlePath = [@"/" stringByAppendingString:bundlePath];
    if (![resolved hasPrefix:@"/"]) resolved = [@"/" stringByAppendingString:resolved];
    return [resolved isEqualToString:bundlePath] ||
           [resolved hasPrefix:[bundlePath stringByAppendingString:@"/"]];
}
static BOOL EnsureParentDirectories(NSURL *item, NSURL *root) {
    // Create parents component-wise, refusing to follow a
    // symlink planted by an earlier entry.
    NSString *relative = [item.path hasPrefix:root.path]
        ? [item.path substringFromIndex:root.path.length] : nil;
    if (!relative) return NO;
    NSString *current = root.path;
    NSArray *parts = relative.pathComponents;
    for (NSUInteger i = 0; i + 1 < parts.count; i++) {
        NSString *part = parts[i];
        if ([part isEqual:@"/"] || [part isEqual:@"."]) continue;
        if ([part isEqual:@".."]) return NO;
        current = [current stringByAppendingPathComponent:part];
        struct stat st;
        if (lstat(current.fileSystemRepresentation, &st) == 0) {
            if (!S_ISDIR(st.st_mode)) return NO;   // includes symlinks
        } else if (mkdir(current.fileSystemRepresentation, 0755) != 0) return NO;
    }
    return YES;
}

static NSString *VersionString(id value) {
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

// ZIP central directory parsed in place over an mmap of the IPA:
// no per-entry NSString/pathComponents allocation (byte checks
// only), no whole-directory copy. Returns NO when the directory
// is unreadable/malformed; visit returns NO to stop early.
typedef struct {
    const unsigned char *name;
    NSUInteger nameLength;
    uint64_t plain, packed, offset;
    uint16_t method, flags;
} LCSVZipEntry;
static uint16_t ZipU16(const unsigned char *p) { return p[0] | (p[1] << 8); }
static uint32_t ZipU32(const unsigned char *p) {
    return p[0] | (p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint64_t ZipU64(const unsigned char *p) {
    return ZipU32(p) | ((uint64_t)ZipU32(p + 4) << 32);
}
static BOOL ZipParseDirectory(const unsigned char *bytes, uint64_t size,
                              BOOL (^visit)(LCSVZipEntry *entry)) {
    if (size < 22) return NO;
    uint64_t tailLength = MIN(size, 65557ULL);
    const unsigned char *tail = bytes + (size - tailLength);
    long long eocd = -1;
    for (long long i = (long long)tailLength - 22; i >= 0; i--) {
        if (ZipU32(tail + i) == 0x06054b50 &&
            i + 22 + ZipU16(tail + i + 20) == (long long)tailLength) { eocd = i; break; }
    }
    if (eocd < 0) return NO;
    uint64_t entries = ZipU16(tail + eocd + 10);
    uint64_t cdSize = ZipU32(tail + eocd + 12);
    uint64_t cdOffset = ZipU32(tail + eocd + 16);
    if (entries == 0xffff || cdSize == 0xffffffffULL || cdOffset == 0xffffffffULL) {
        uint64_t eocdOffset = size - tailLength + (uint64_t)eocd;
        if (eocdOffset < 20) return NO;
        const unsigned char *locator = bytes + eocdOffset - 20;
        if (ZipU32(locator) != 0x07064b50) return NO;
        uint64_t recordOffset = ZipU64(locator + 8);
        if (recordOffset + 56 > size) return NO;
        const unsigned char *r = bytes + recordOffset;
        if (ZipU32(r) != 0x06064b50) return NO;
        entries = ZipU64(r + 32); cdSize = ZipU64(r + 40); cdOffset = ZipU64(r + 48);
    }
    if (!entries || entries > 200000 || cdOffset > size || cdSize > size - cdOffset ||
        cdSize > 64ULL * 1024 * 1024) return NO;
    const unsigned char *cd = bytes + cdOffset;
    uint64_t at = 0;
    for (uint64_t i = 0; i < entries; i++) {
        if (at + 46 > cdSize || ZipU32(cd + at) != 0x02014b50) return NO;
        LCSVZipEntry entry;
        entry.flags = ZipU16(cd + at + 8);
        entry.method = ZipU16(cd + at + 10);
        entry.packed = ZipU32(cd + at + 20);
        entry.plain = ZipU32(cd + at + 24);
        entry.offset = ZipU32(cd + at + 42);
        NSUInteger nameLength = ZipU16(cd + at + 28);
        NSUInteger extraLength = ZipU16(cd + at + 30);
        NSUInteger commentLength = ZipU16(cd + at + 32);
        if (at + 46 + nameLength + extraLength + commentLength > cdSize) return NO;
        entry.name = cd + at + 46;
        entry.nameLength = nameLength;
        if (entry.plain == 0xffffffffULL || entry.packed == 0xffffffffULL ||
            entry.offset == 0xffffffffULL) {
            const unsigned char *extra = cd + at + 46 + nameLength;
            NSUInteger left = extraLength;
            while (left >= 4) {
                NSUInteger field = ZipU16(extra), fieldLength = ZipU16(extra + 2);
                if (4 + fieldLength > left) return NO;
                if (field == 0x0001) {
                    const unsigned char *value = extra + 4;
                    NSUInteger valueLeft = fieldLength;
                    if (entry.plain == 0xffffffffULL) {
                        if (valueLeft < 8) return NO;
                        entry.plain = ZipU64(value); value += 8; valueLeft -= 8;
                    }
                    if (entry.packed == 0xffffffffULL) {
                        if (valueLeft < 8) return NO;
                        entry.packed = ZipU64(value); value += 8; valueLeft -= 8;
                    }
                    if (entry.offset == 0xffffffffULL) {
                        if (valueLeft < 8) return NO;
                        entry.offset = ZipU64(value);
                    }
                }
                extra += 4 + fieldLength; left -= 4 + fieldLength;
            }
        }
        if (!visit(&entry)) return YES;
        at += 46 + nameLength + extraLength + commentLength;
    }
    return YES;
}
// "Payload/<name>.app" prefix by bytes; returns the index just
// past the .app component (at '/' or end), or 0 when not matching.
static NSUInteger ZipPayloadAppEnd(const unsigned char *name, NSUInteger length) {
    if (length <= 8 || memcmp(name, "Payload/", 8) != 0) return 0;
    NSUInteger end = 8;
    while (end < length && name[end] != '/') end++;
    if (end - 8 <= 4 || memcmp(name + end - 4, ".app", 4) != 0) return 0;
    return end;
}
static const unsigned char *ZipMapIPA(NSURL *ipa, uint64_t *size, int *fd) {
    *fd = open(ipa.path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (*fd < 0) return NULL;
    struct stat st;
    if (fstat(*fd, &st) != 0 || st.st_size <= 0) { close(*fd); *fd = -1; return NULL; }
    void *mapped = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, *fd, 0);
    if (mapped == MAP_FAILED) { close(*fd); *fd = -1; return NULL; }
    *size = (uint64_t)st.st_size;
    return mapped;
}

// Batch485: sum uncompressed Payload/*.app bytes from the ZIP
// central directory so extraction can report real progress.
// Returns 0 when unreadable; the caller then reports
// indeterminate progress instead of guessing.
static long long ZipPayloadBytes(NSURL *ipa) {
    uint64_t size = 0; int fd = -1;
    const unsigned char *bytes = ZipMapIPA(ipa, &size, &fd);
    if (!bytes) return 0;
    __block long long total = 0;
    BOOL ok = ZipParseDirectory(bytes, size, ^BOOL(LCSVZipEntry *entry) {
        if (ZipPayloadAppEnd(entry->name, entry->nameLength))
            total += (long long)entry->plain;
        return YES;
    });
    munmap((void *)bytes, (size_t)size);
    close(fd);
    return ok ? total : 0;
}

BOOL LCSVPeekIPAIdentity(NSURL *ipa, NSString **bundleID,
                         NSString **version, NSString **build) {
    // Central-directory direct read: locate Payload/*.app/Info.plist
    // and inflate only it, instead of libarchive scanning (and
    // skipping) every preceding entry. Any doubt (ZIP64 oddity,
    // encryption, unknown method, malformed local header) falls
    // back to the original libarchive scan below.
    uint64_t size = 0; int fd = -1;
    const unsigned char *bytes = ZipMapIPA(ipa, &size, &fd);
    if (bytes) {
        __block LCSVZipEntry foundEntry;
        __block BOOL found = NO;
        BOOL parsed = ZipParseDirectory(bytes, size, ^BOOL(LCSVZipEntry *entry) {
            NSUInteger end = ZipPayloadAppEnd(entry->name, entry->nameLength);
            if (end && entry->nameLength - end == 11 &&
                memcmp(entry->name + end, "/Info.plist", 11) == 0) {
                foundEntry = *entry; found = YES; return NO;
            }
            return YES;
        });
        NSData *data = nil;
        if (parsed && found && !(foundEntry.flags & 1) &&
            foundEntry.plain > 0 && foundEntry.plain <= 4 * 1024 * 1024 &&
            foundEntry.packed <= 16 * 1024 * 1024 &&
            foundEntry.offset + 30 <= size &&
            ZipU32(bytes + foundEntry.offset) == 0x04034b50) {
            uint64_t dataStart = foundEntry.offset + 30 +
                ZipU16(bytes + foundEntry.offset + 26) +
                ZipU16(bytes + foundEntry.offset + 28);
            if (dataStart <= size && foundEntry.packed <= size - dataStart) {
                if (foundEntry.method == 0 && foundEntry.packed == foundEntry.plain) {
                    data = [NSData dataWithBytes:bytes + dataStart
                                          length:(NSUInteger)foundEntry.plain];
                } else if (foundEntry.method == 8) {
                    NSMutableData *out = [NSMutableData dataWithLength:(NSUInteger)foundEntry.plain];
                    z_stream stream;
                    memset(&stream, 0, sizeof stream);
                    stream.next_in = (Bytef *)(bytes + dataStart);
                    stream.avail_in = (uInt)foundEntry.packed;
                    stream.next_out = out.mutableBytes;
                    stream.avail_out = (uInt)foundEntry.plain;
                    if (inflateInit2(&stream, -15) == Z_OK) {
                        int rc = inflate(&stream, Z_FINISH);
                        if ((rc == Z_STREAM_END || rc == Z_OK) &&
                            stream.total_out == foundEntry.plain) data = out;
                        inflateEnd(&stream);
                    }
                }
            }
        }
        munmap((void *)bytes, (size_t)size);
        close(fd);
        if (data) {
            id plist = [NSPropertyListSerialization propertyListWithData:data
                         options:NSPropertyListImmutable format:NULL error:NULL];
            if ([plist isKindOfClass:NSDictionary.class]) {
                if (bundleID) *bundleID = VersionString([plist objectForKey:@"CFBundleIdentifier"]);
                if (version) *version = VersionString([plist objectForKey:@"CFBundleShortVersionString"]);
                if (build) *build = VersionString([plist objectForKey:@"CFBundleVersion"]);
                return YES;
            }
        }
    }
    struct archive *reader = archive_read_new();
    BOOL ok = reader && archive_read_support_format_zip(reader) == 0 &&
              archive_read_open_filename(reader, ipa.path.fileSystemRepresentation, 65536) == 0;
    BOOL found = NO;
    struct archive_entry *entry;
    while (ok && archive_read_next_header(reader, &entry) == 0) {
        const char *raw = archive_entry_pathname(entry);
        if (!raw) continue;
        NSUInteger length = strlen(raw);
        NSUInteger end = ZipPayloadAppEnd((const unsigned char *)raw, length);
        if (!end || length - end != 11 || memcmp(raw + end, "/Info.plist", 11) != 0) continue;
        long long entrySize = archive_entry_size(entry);
        if (entrySize <= 0 || entrySize > 4 * 1024 * 1024) break;
        NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)entrySize];
        if (archive_read_data(reader, data.mutableBytes, (size_t)entrySize) != entrySize) break;
        id plist = [NSPropertyListSerialization propertyListWithData:data
                     options:NSPropertyListImmutable format:NULL error:NULL];
        if (![plist isKindOfClass:NSDictionary.class]) break;
        if (bundleID) *bundleID = VersionString([plist objectForKey:@"CFBundleIdentifier"]);
        if (version) *version = VersionString([plist objectForKey:@"CFBundleShortVersionString"]);
        if (build) *build = VersionString([plist objectForKey:@"CFBundleVersion"]);
        found = YES;
        break;
    }
    if (reader) archive_read_free(reader);
    return found;
}


NSURL *LCSVExtractUpdate(NSURL *ipa, NSURL *directory, LCSVApp *app,
                         NSString *installedVersion, NSString *installedBuild,
                         void (^progress)(double), NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    // Disk precheck: fail before writing a partial tree when the
    // uncompressed payload cannot fit (caller removes the temp
    // directory). Unknown capacity never blocks.
    long long expectedBytes = ZipPayloadBytes(ipa);
    if (expectedBytes > 0) {
        NSNumber *freeBytes = nil;
        [directory getResourceValue:&freeBytes
                             forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
        if (freeBytes && freeBytes.longLongValue < expectedBytes) {
            if (error) *error = LCSVError(@"磁盘空间不足，无法解压 IPA。");
            return nil;
        }
    }
    struct archive *reader = archive_read_new();
    BOOL valid = reader && archive_read_support_format_zip(reader) == 0 &&
                 archive_read_open_filename(reader, ipa.path.fileSystemRepresentation, 65536) == 0;
    NSURL *bundle = nil;
    NSString *bundleName = nil;
    NSError *writeError = nil;
    int status = -1;
    struct archive_entry *entry;
    long long totalBytes = 0;
    NSUInteger entryCount = 0;
    // Batch485: parent directories were re-created (component
    // walk + createDirectory) for every single file; cache the
    // ones already ensured. A cached directory cannot later be
    // replaced by a symlink entry (symlink() fails EEXIST), and
    // a symlink planted as a path component was never cached
    // as a directory, so the traversal checks still hold.
    NSMutableSet<NSString *> *ensuredParents = [NSMutableSet new];
    __block long long extractedBytes = 0;
    __block double lastFraction = -2;
    __block struct timespec lastReport = {0, 0};
    void (^reportProgress)(BOOL) = ^(BOOL force) {
        if (!progress) return;
        if (expectedBytes <= 0) { if (force) progress(-1); return; }
        double fraction = MIN(1, (double)extractedBytes / (double)expectedBytes);
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        double elapsed = (now.tv_sec - lastReport.tv_sec) +
                         (now.tv_nsec - lastReport.tv_nsec) / 1e9;
        if (!force && fraction < 1 && fabs(fraction - lastFraction) < 0.01 && elapsed < 0.25) return;
        lastFraction = fraction; lastReport = now;
        progress(fraction);
    };
    reportProgress(YES);
    unsigned char *buffer = malloc(1024 * 1024);
    if (!buffer) valid = NO;
    while (valid && (status = archive_read_next_header(reader, &entry)) == 0) {
        if (++entryCount > 200000) { valid = NO; break; }
        const char *raw = archive_entry_pathname(entry);
        if (!raw) { valid = NO; break; }
        NSUInteger rawLength = strlen(raw);
        NSUInteger appEnd = ZipPayloadAppEnd((const unsigned char *)raw, rawLength);
        if (!appEnd) continue;
        // Reject any ".." path segment by bytes (was pathComponents).
        BOOL traverses = NO;
        for (NSUInteger at = 0; at < rawLength;) {
            NSUInteger segEnd = at;
            while (segEnd < rawLength && raw[segEnd] != '/') segEnd++;
            if (segEnd - at == 2 && memcmp(raw + at, "..", 2) == 0) { traverses = YES; break; }
            at = segEnd + 1;
        }
        if (traverses) { valid = NO; break; }
        if (!bundle) {
            bundleName = [[NSString alloc] initWithBytes:raw + 8 length:appEnd - 8
                                                encoding:NSUTF8StringEncoding];
            if (!bundleName) { valid = NO; break; }
            bundle = [directory URLByAppendingPathComponent:bundleName];
        } else if (appEnd - 8 != strlen(bundleName.UTF8String) ||
                   memcmp(raw + 8, bundleName.UTF8String, appEnd - 8) != 0) {
            valid = NO; break;
        }
        NSString *relative = [[NSString alloc] initWithBytes:raw + 8 length:rawLength - 8
                                                    encoding:NSUTF8StringEncoding];
        if (!relative) { valid = NO; break; }
        NSURL *item = [directory URLByAppendingPathComponent:relative];
        mode_t type = archive_entry_filetype(entry);
        if (archive_entry_hardlink(entry)) { valid = NO; break; }
        if (type == S_IFLNK) {
            const char *rawTarget = archive_entry_symlink(entry);
            NSString *target = rawTarget ? [NSString stringWithUTF8String:rawTarget] : nil;
            NSString *linkParent = item.URLByDeletingLastPathComponent.path;
            if (!target || !SafeSymlinkTarget(item.path, target, bundle.path) ||
                (![ensuredParents containsObject:linkParent] &&
                 !EnsureParentDirectories(item, directory)) ||
                symlink(target.fileSystemRepresentation, item.path.fileSystemRepresentation) != 0) {
                valid = NO; break;
            }
            [ensuredParents addObject:linkParent];
            continue;
        }
        if (type != S_IFDIR && type != S_IFREG) { valid = NO; break; }
        if (type == S_IFREG) {
            totalBytes += archive_entry_size(entry);
            if (totalBytes > 8LL * 1024 * 1024 * 1024) { valid = NO; break; }
        }
        NSURL *parent = type == S_IFDIR ? item : item.URLByDeletingLastPathComponent;
        if (![ensuredParents containsObject:parent.path]) {
            valid = EnsureParentDirectories([parent URLByAppendingPathComponent:@"x"], directory) &&
                    [files createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:&writeError];
            if (valid) [ensuredParents addObject:parent.path];
        }
        if (valid && type == S_IFREG) {
            int fd = open(item.path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600 | (archive_entry_perm(entry) & 0755));
            valid = fd >= 0;
            long long entrySize = archive_entry_size(entry);
            long long written = 0;
            while (valid) {
                long chunk = archive_read_data(reader, buffer, 1024 * 1024);
                if (chunk == 0) break;
                if (chunk < 0) { valid = NO; break; }
                long sent = 0;
                while (sent < chunk) {
                    ssize_t wrote = write(fd, buffer + sent, (size_t)(chunk - sent));
                    if (wrote < 0 && errno == EINTR) continue;
                    if (wrote <= 0) { valid = NO; break; }
                    sent += wrote;
                }
                if (!valid) break;
                written += chunk;
                extractedBytes += chunk;
                reportProgress(NO);
            }
            if (valid && entrySize >= 0 && written != entrySize) valid = NO;
            if (fd >= 0 && close(fd) != 0) valid = NO;
        }
    }
    if (reader) archive_read_free(reader);
    free(buffer);
    if (valid && status == 1) reportProgress(YES);
    if (!valid || status != 1 /* ARCHIVE_EOF */ || !bundle) {
        if (error) *error = writeError ?: LCSVError(@"IPA 解压失败或包含不支持的文件。");
        return nil;
    }
    NSDictionary *info = LCSVReadUpdatePlist([bundle URLByAppendingPathComponent:@"Info.plist"]);
    // Batch424: split the failure reason with expected/actual
    // bundleID, version and build so a bad source entry is
    // diagnosable from the row instead of one generic message.
    NSString *actualID = [info objectForKey:@"CFBundleIdentifier"];
    NSString *actualVersion = VersionString([info objectForKey:@"CFBundleShortVersionString"]);
    NSString *actualBuild = VersionString([info objectForKey:@"CFBundleVersion"]);
    // Batch425: deterministic failures suppress this exact feed
    // claim so the row stops re-prompting an update that can
    // never succeed. A version/build merely differing from the
    // feed claim is NOT a failure any more: feeds claim versions
    // the IPA does not contain, and strict equality looped
    // (install ok -> prompt update -> validation fail -> prompt).
    // What matters is the IPA is really newer than installed.
    NSString *problem = nil;
    NSComparisonResult order;
    if (!info) problem = @"IPA 缺少 Info.plist。";
    else if (!ValidExecutable(bundle, info))
        problem = [NSString stringWithFormat:@"IPA 可执行文件缺失或无效（%@）。",
                   [info objectForKey:@"CFBundleExecutable"] ?: @"未声明"];
    else if (![actualID isEqual:app.bundleID])
        problem = [NSString stringWithFormat:@"IPA 标识不符：期望 %@，实际 %@。",
                   app.bundleID ?: @"无", actualID ?: @"无"];
    else if (!actualVersion.length)
        problem = @"IPA 缺少版本号。";
    else if (installedVersion.length &&
             LCSVCompareVersions(actualVersion, installedVersion, &order) &&
             (order == NSOrderedAscending ||
              (order == NSOrderedSame && installedBuild.length && actualBuild.length &&
               LCSVCompareVersions(actualBuild, installedBuild, &order) &&
               order != NSOrderedDescending)))
        problem = [NSString stringWithFormat:
                   @"IPA 实际版本 %@ (%@) 不高于已安装 %@ (%@)，源版本 %@ 不实。",
                   actualVersion, actualBuild.length ? actualBuild : @"无",
                   installedVersion, installedBuild.length ? installedBuild : @"无",
                   app.version ?: @"无"];
    else if ([info objectForKey:@"LCPatchRevision"] || [info objectForKey:@"LCBundleIdentifier"] ||
             [files fileExistsAtPath:[bundle.path stringByAppendingPathComponent:@"LCAppInfo.plist"]])
        problem = @"IPA 已被宿主处理过，不能作为更新包。";
    if (problem) {
        LCSVSuppressUpdateClaim(app);
        if (error) *error = LCSVError(problem);
        return nil;
    }
    NSURL *plugins = [bundle URLByAppendingPathComponent:@"PlugIns"];
    for (NSURL *ext in [files contentsOfDirectoryAtURL:plugins includingPropertiesForKeys:nil options:0 error:NULL]) {
        if ([ext.pathExtension isEqual:@"appex"] && !ValidExecutable(ext, LCSVReadUpdatePlist([ext URLByAppendingPathComponent:@"Info.plist"]))) {
            LCSVSuppressUpdateClaim(app);
            if (error) *error = LCSVError(@"IPA 的扩展不完整。");
            return nil;
        }
    }
    return bundle;
}
