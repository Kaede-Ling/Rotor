#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=../../drafts/Rotor/build
mkdir -p "$out"
if [[ $1 == Checks ]]; then
    clang -Wall -Wextra -O2 Tests/ClientIdentity.c -framework Security -framework CoreFoundation -o "$out/ClientIdentity"
    codesign --force --options runtime --sign - --identifier local.kaede.Rotor.Check "$out/ClientIdentity"
    "$out/ClientIdentity" "$(codesign -dv --verbose=4 "$out/ClientIdentity" 2>&1 | awk -F= '/^CDHash=/{print $2}')"
    clang -Wall -Wextra -O2 Tests/FanPolicy.c -o "$out/FanPolicy"
    "$out/FanPolicy"
fi
clang -target arm64-apple-macos26.0 -O2 -Wall -Wextra -c Sources/Hardware.c -o "$out/Reader.o"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -import-objc-header Sources/Hardware.h Sources/{FanControl,FanInstaller,Telemetry,Topology,Motion}.swift "Tests/$1.swift" "$out/Reader.o" -framework IOKit -framework CoreFoundation -o "$out/$1"
"$out/$1"
