#!/bin/sh
# Simple plugin build: dylib only; final signing is separate (sign.py).
# -adhoc_codesign reserves __LINKEDIT space for the signature
# (sign.py strips and replaces the linker's ad-hoc signature).
set -eu
cd "$(dirname "$0")"
SDK="$HOME/workspace/toolchains/downloads/iOS-SDKs/iPhoneOS27.1.sdk"
[ -d "$SDK" ] || { echo "SDK not found: $SDK" >&2; exit 1; }
mkdir -p build
# Never link stale objects: a deleted/renamed source must not
# leave its old code in the dylib via a leftover .o.
rm -f build/*.o
set --
for src in Sources/*.m; do
  obj="build/$(basename "$src" .m).o"
  # Warnings must be visible (-Wall -Wextra) but do not block
  # the build (-Werror intentionally not used).
  clang-23 -target arm64-apple-ios16.0 -isysroot "$SDK" -fobjc-arc -Oz \
    -Wall -Wextra \
    -ffunction-sections -fdata-sections -g0 \
    -Wno-deprecated-declarations -Wno-unused-parameter \
    -c "$src" -o "$obj"
  set -- "$@" "$obj"
done
ld64.lld-23 -no_function_starts -dead_strip -dead_strip_dylibs \
  -dylib -arch arm64 -platform_version ios 16.0 27.1 \
  -syslibroot "$SDK" -install_name '@rpath/Simple.dylib' \
  -exported_symbols_list /dev/null \
  -adhoc_codesign \
  "$@" \
  -framework Foundation -framework UIKit -framework CoreGraphics -framework QuartzCore -framework PhotosUI -framework Security -framework ImageIO \
  -lobjc -lSystem -lz -larchive -o Simple-unsigned.dylib
llvm-strip-23 Simple-unsigned.dylib 2>/dev/null || echo "warning: strip failed, keeping unstripped dylib" >&2
ls -l Simple-unsigned.dylib
file Simple-unsigned.dylib
shasum -a 256 Simple-unsigned.dylib
