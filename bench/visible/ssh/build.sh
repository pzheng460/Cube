#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
out=build-visible/ssh
mkdir -p "$out"
pkg-config --atleast-version=0.11 libssh
clang++ -std=c++23 -O3 -DNDEBUG -fno-exceptions -fno-rtti -Wall -Wextra -Iinclude \
    bench/visible/ssh/loopback.cpp src/pty.cpp $(pkg-config --cflags --libs libssh) -o "$out/loopback.new"
mv -f "$out/loopback.new" "$out/loopback"
clang++ -std=c++23 -O3 -DNDEBUG -fno-exceptions -fno-rtti -Wall -Wextra -Iinclude \
    bench/visible/ssh/smoke.cpp src/pty.cpp src/terminal.cpp src/screen.cpp src/scan.cpp -o "$out/smoke"
