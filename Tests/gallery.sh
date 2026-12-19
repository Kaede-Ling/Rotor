#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-../../drafts/Rotor}"
case "${2:-Gallery}" in
  Gallery|Variants) view=${2:-Gallery} ;;
  *) exit 2 ;;
esac
qa="$out/build/Check.app/Contents"
mkdir -p "$qa"/{MacOS,Resources}
cp Sources/Optics.metal "$qa/Resources/"
sed 's/local.kaede.Rotor/local.kaede.RotorReview/g;s/>Rotor</>Check</g' Info.plist > "$qa/Info.plist"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
clang -target arm64-apple-macos26.0 -O2 -isysroot "$sdk" -c Sources/Hardware.c -o "$out/build/Review.o"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -sdk "$sdk" -import-objc-header Sources/Hardware.h Sources/{FanControl,FanInstaller,Telemetry,Topology,Motion,Instrument,Dashboard,Scenes,Compact,MenuBar}.swift "Tests/$view.swift" "$out/build/Review.o" -framework IOKit -framework CoreFoundation -o "$qa/MacOS/Check"
"$qa/MacOS/Check" "$out/$view.png"
if [[ "$view" == Gallery ]]; then sips -Z 1300 "$out/$view.png" --out "$out/Preview.png" >/dev/null; fi
