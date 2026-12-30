#!/bin/sh
# Offline-only. All generated files go into build-visible/alac.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
out="$root/build-visible/alac"
mkdir -p "$out" "$out/home/config" "$out/home/cache" "$out/probe"
cd "$out"
clang -fobjc-arc -mmacosx-version-min=14.0 -Wall -Werror -O3 -c "$here/place.m" -o place.o
probe="$root/build/cadence/edge/target/release/alacritty"
sum=fe7d77eb9850029c0b6533be0dfc524a28bb643b9138031f974b80714f46f377
printf '%s  %s\n' "$sum" "$probe" | shasum -a 256 -c -
cp "$probe" probe/alacritty
clang -fobjc-arc -mmacosx-version-min=14.0 -Wall -Werror -O3 -dynamiclib \
    -DplaceBenchView=placeVisibleBenchView "$here/place.m" "$here/attach.m" \
    -framework AppKit -framework CoreGraphics -o placement.dylib
cp "$here/launch.sh" alacritty
chmod +x alacritty
shasum -a 256 alacritty placement.dylib probe/alacritty > hashes.txt
(cd "$here" && shasum -a 256 ./*.toml) >> hashes.txt
echo "$out/alacritty"
