#!/bin/sh
# Builds "Disk Speed Test.app" into build/, and a zip of it to hand out.
set -eu
cd "$(dirname "$0")"
app="build/Disk Speed Test.app"
version=$(sed -n 's/^ *version: "\(.*\)"/\1/p' package.blood)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp AppIcon.icns "$app/Contents/Resources/"
[ -d .blood ] || blood pkg fetch
blood build -o "$app/Contents/MacOS/diskspeed"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Disk Speed Test</string>
<key>CFBundleIdentifier</key><string>local.diskspeed</string>
<key>CFBundleExecutable</key><string>diskspeed</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>Measures the speed of the drive you pick.</string>
<key>NSNetworkVolumesUsageDescription</key><string>Measures the speed of the drive you pick.</string>
</dict></plist>
P
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" build/disk-speed-test-mac-arm64.zip
echo "$app"
