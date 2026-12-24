#!/bin/sh
# Adds Disk Speed Test to your applications menu. It keeps running from this folder.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$apps"
cat > "$apps/diskspeed.desktop" <<D
[Desktop Entry]
Type=Application
Name=Disk Speed Test
Comment=Measure how fast a drive reads and writes
Exec="$here/diskspeed"
Icon=$here/icon.png
Categories=System;Utility;
D
echo "Installed: $apps/diskspeed.desktop"
