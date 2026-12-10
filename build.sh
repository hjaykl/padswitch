#!/bin/bash
# Builds build/PadSwitch.app (universal, ad-hoc signed) and build/PadSwitch.zip.
# Needs only the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/PadSwitch.app
rm -rf build
mkdir -p "$APP/Contents/MacOS"

for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -parse-as-library \
        -target "$arch-apple-macos14.0" \
        Sources/*.swift -o "build/PadSwitch-$arch"
done

lipo -create build/PadSwitch-arm64 build/PadSwitch-x86_64 -output "$APP/Contents/MacOS/PadSwitch"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
ditto -c -k --keepParent "$APP" build/PadSwitch.zip

echo "built $APP"
