#!/bin/sh
# Regenerates the Windows app's mascot sprites from the Mac drawing code. Run on a Mac, from anywhere:
#   ./windows/tools/export-sprites.sh
set -e
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# main.swift without the lines that start the Mac app, so its types can be used here.
sed '/^let app = NSApplication.shared/,$d' Sources/main.swift > "$T/AppCode.swift"
cp windows/tools/ExportSprites.swift "$T/main.swift"
others=$(ls Sources/*.swift | grep -v '/main.swift$')
swiftc -O -o "$T/export" "$T/main.swift" "$T/AppCode.swift" $others -framework Cocoa
mkdir -p windows/ClaudeViernes/Assets/sprites
"$T/export" windows/ClaudeViernes/Assets/sprites assets/icon_1024.png
