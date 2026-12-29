#!/bin/bash
set -eu
# Syntax: native-link.sh NATIVE_CHECKOUT SDK CLANG OUT (all absolute)
N=$1 S=$2 C=$3 O=$4
mkdir -p "$O/obj"
for f in "$N"/ios9-native/Sources/*.m; do
 "$C" -target arm64-apple-ios9.0 -isysroot "$S" -fobjc-arc -fno-objc-exceptions -O2 -c "$f" -o "$O/obj/$(basename "$f" .m).o"
done
"$C" -target arm64-apple-ios9.0 -isysroot "$S" "$O"/obj/*.o -framework Foundation -framework UIKit -framework CoreGraphics -framework ImageIO -framework AVFoundation -framework QuartzCore -lsqlite3 -lz -o "$O/WordDrizzle"
file "$O/WordDrizzle"
