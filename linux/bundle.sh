#!/bin/sh
# Builds build/disk-speed-test-linux-<arch>.tar.gz. Needs the packages listed in .github/workflows/build.yml.
set -eu
cd "$(dirname "$0")/.."
name="disk-speed-test-linux-$(uname -m)"
out="build/$name"
mkdir -p "$out"
[ -d .blood ] || blood pkg fetch
BLOOD_CC="$PWD/linux/cc" blood build -o "$out/diskspeed"
cp "${WGPU_LIB:-/usr/local/lib}/libwgpu_native.so" linux/icon.png linux/install.sh linux/wgpu-native-LICENSE.txt "$out/"
tar czf "$out.tar.gz" -C build "$name"
echo "$out.tar.gz"
