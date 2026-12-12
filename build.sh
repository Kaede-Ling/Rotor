#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${1:-../../drafts/Rotor}"
build="$out/build"
bundle="$out/Rotor.app"
resources="$bundle/Contents/Resources"
mkdir -p "$build" "$resources" "$bundle/Contents/MacOS"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
  sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
fi
swift=(swiftc -swift-version 5 -sdk "$sdk" -target arm64-apple-macos26.0 -O)
clang -O2 -Wall -Wextra -isysroot "$sdk" -target arm64-apple-macos26.0 -c Sources/Hardware.c -o "$build/Hardware.o"
"${swift[@]}" -import-objc-header Sources/Hardware.h Sources/*.swift "$build/Hardware.o" -framework IOKit -framework CoreFoundation -o "$bundle/Contents/MacOS/Rotor"
cp Info.plist "$bundle/Contents/"
helper="$bundle/Contents/Helpers/RotorFan"
mkdir -p "$bundle/Contents/Helpers"
clang -O2 -Wall -Wextra -isysroot "$sdk" -target arm64-apple-macos26.0 -DROTOR_FAN_TOOL Sources/Hardware.c Sources/FanTool.c -framework IOKit -framework CoreFoundation -o "$helper"
codesign --force --sign - "$helper"
digest="$(shasum -a 256 "$helper" | cut -d ' ' -f 1)"
plutil -insert RotorFanDigest -string "$digest" "$bundle/Contents/Info.plist"
cp Sources/Optics.metal "$resources/"
if [[ ! -f "$resources/Rotor.icns" || Sources/Optics.metal -nt "$resources/Rotor.icns" || Sources/Motion.swift -nt "$resources/Rotor.icns" || Tests/Render.swift -nt "$resources/Rotor.icns" ]]; then
    "${swift[@]}" -parse-as-library Sources/Motion.swift Tests/Render.swift -o "$build/render"
    "$build/render" "$build/icon.png" 1024 0 0.14 0 0
    setdir="$build/Rotor.iconset"
    mkdir -p "$setdir"
    for px in 16 32 128 256 512; do
        sips -z "$px" "$px" "$build/icon.png" --out "$setdir/icon_${px}x${px}.png" >/dev/null
        sips -z "$((px*2))" "$((px*2))" "$build/icon.png" --out "$setdir/icon_${px}x${px}@2x.png" >/dev/null
    done
    iconutil -c icns "$setdir" -o "$resources/Rotor.icns"
fi
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
