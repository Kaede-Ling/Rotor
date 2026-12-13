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
cp Info.plist "$bundle/Contents/"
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
# Build the complete package before signing the app. The app binds its
# final CDHash only after the administrator has approved installation.
label=local.kaede.Rotor.Fan
stage=$(mktemp -d "$build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
umask 022
chmod 755 "$stage"
library="$stage/Library"
mkdir -p "$library/PrivilegedHelperTools" "$library/LaunchDaemons"
helper="$library/PrivilegedHelperTools/$label"
clang -O2 -Wall -Wextra -isysroot "$sdk" -target arm64-apple-macos26.0 \
    -DROTOR_FAN_TOOL Sources/Hardware.c Sources/FanTool.c \
    -framework IOKit -framework CoreFoundation -framework Security -o "$helper"
codesign --force --options runtime --sign - --identifier "$label" "$helper"
codesign --verify --strict "$helper"
plutil -lint "Installer/$label.plist"
install -m 644 "Installer/$label.plist" "$library/LaunchDaemons/$label.plist"
# Invalidate any previous pairing until the installation has succeeded.
: > "$helper.cdhash"
pkg="$resources/RotorFan.pkg"
pkgbuild --root "$stage" --ownership recommended --install-location / \
    --identifier "$label" --version "$(plutil -extract CFBundleVersion raw Info.plist)" \
    --scripts Installer/scripts "$pkg"
manifest="$build/FanInputs.sha256"
/usr/bin/shasum -a 256 < "$pkg" | /usr/bin/awk '{print $1}' | /usr/bin/xxd -r -p > "$manifest"
[[ $(wc -c < "$manifest") -eq 32 ]]
# An in-place rebuild may still contain a legacy standalone tool.
rm -f "$bundle/Contents/Helpers/RotorFan"
"${swift[@]}" -import-objc-header Sources/Hardware.h Sources/*.swift "$build/Hardware.o" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __RotorInputs -Xlinker "$manifest" \
    -framework IOKit -framework CoreFoundation -o "$bundle/Contents/MacOS/Rotor"
codesign --force --options runtime --sign - "$bundle"
codesign --verify --strict --deep "$bundle"
