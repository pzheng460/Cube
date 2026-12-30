#!/bin/sh
# Repeat a covered trial above transient windows at NSStatusWindowLevel.
set -eu
cd "$(dirname "$0")/../../.."
stage=build-visible/level26
mkdir -p "$stage/current"
cp build-visible/current/proc "$stage/current/"
cp -R build-visible/alac "$stage/"
sed 's/w.level=NSStatusWindowLevel;/w.level=NSStatusWindowLevel+1;/' bench/visible/alac/place.m > "$stage/place.m"
clang -fobjc-arc -mmacosx-version-min=14.0 -Wall -Werror -O3 -dynamiclib \
    -DplaceBenchView=placeVisibleBenchView "$stage/place.m" bench/visible/alac/attach.m \
    -framework AppKit -framework CoreGraphics -o "$stage/alac/placement.dylib"
(cd "$stage/alac" && shasum -a 256 alacritty placement.dylib probe/alacritty > hashes.txt)
