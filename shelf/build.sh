#!/bin/zsh
# Builds Shelf.app from main.swift and installs it to ~/Applications.
# It is assembled and signed outside ~/Documents because files there pick up
# extended attributes that codesign rejects.
set -euo pipefail
cd "$(dirname "$0")"
WORK="$(mktemp -d)"
APP="$WORK/Shelf.app"
DEST="$HOME/Applications/Shelf.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library main.swift -o "$APP/Contents/MacOS/Shelf"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>Shelf</string>
	<key>CFBundleIdentifier</key><string>com.prabhuasokan.shelf</string>
	<key>CFBundleName</key><string>Shelf</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>LSUIElement</key><true/>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSDesktopFolderUsageDescription</key><string>Shelf shows your recent screenshots.</string>
</dict>
</plist>
PLIST
xattr -cr "$APP"
codesign --force --sign - "$APP"
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
rm -rf "$WORK"
echo "Installed $DEST"
