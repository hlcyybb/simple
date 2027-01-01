#import "Catalog.h"

// The caller owns an empty temporary directory and removes it on failure.
// installedVersion/build: the newest copy being updated (nil for
// none). The IPA must be newer than that -- but it no longer has
// to equal the feed's claimed version/build exactly (Batch425:
// feeds routinely claim a version the IPA inside does not have;
// strict equality made every such update fail and re-prompt).
// Batch485: progress (0-1 of uncompressed payload bytes, or
// -1 when the ZIP directory cannot be read) so extraction of
// a large package no longer looks stuck after download.
NSURL *LCSVExtractUpdate(NSURL *ipa, NSURL *directory, LCSVApp *app,
                         NSString *installedVersion, NSString *installedBuild,
                         void (^progress)(double), NSError **error);
// Batch425: read only Payload/*.app/Info.plist from the IPA so a
// fresh install can compare the feed claim with what was really
// installed, without extracting the whole package.
BOOL LCSVPeekIPAIdentity(NSURL *ipa, NSString **bundleID,
                         NSString **version, NSString **build);
