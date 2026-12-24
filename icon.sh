#!/bin/sh
# Redraws AppIcon.icns. Only needed after changing the dial or icon.m.
set -eu
cd "$(dirname "$0")"
set_dir=build/AppIcon.iconset
mkdir -p "$set_dir"
clang -fobjc-arc -O2 icon.m -framework Foundation -framework Metal -framework ImageIO -framework CoreGraphics -o build/icon
./build/icon stage.metal "$set_dir"
iconutil -c icns "$set_dir" -o AppIcon.icns
