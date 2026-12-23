#!/bin/zsh
# Builds "~/Applications/Y2K Taskbar.app". Needs the Xcode command line tools. Changes no system setting by itself.
set -e
here=${0:A:h}
app="$HOME/Applications/Y2K Taskbar.app"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
nice -n 10 swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$tmp/cache" "$here/Y2KTaskbar.swift" -o "$tmp/y2k-taskbar"
mkdir -p "$app/Contents/MacOS"
cp "$tmp/y2k-taskbar" "$app/Contents/MacOS/y2k-taskbar.new"
mv "$app/Contents/MacOS/y2k-taskbar.new" "$app/Contents/MacOS/y2k-taskbar"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Y2K Taskbar</string>
<key>CFBundleIdentifier</key><string>io.github.adilcan.y2k-taskbar</string>
<key>CFBundleExecutable</key><string>y2k-taskbar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
# With a signing certificate the Accessibility permission survives a rebuild; without one macOS asks again.
id=${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/[0-9]+\)/ {print $2; exit}')}
codesign --force --sign "${id:--}" "$app"
echo "Built: $app"
