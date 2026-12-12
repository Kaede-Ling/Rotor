#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=../../drafts/Rotor/build
mkdir -p "$out"
if [[ $1 == Checks ]]; then
    clang -Wall -Wextra -O2 Tests/FanPolicy.c -o "$out/FanPolicy"
    "$out/FanPolicy"
fi
clang -target arm64-apple-macos26.0 -O2 -Wall -Wextra -c Sources/Hardware.c -o "$out/Reader.o"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -import-objc-header Sources/Hardware.h Sources/{FanControl,Telemetry,Topology,Motion}.swift "Tests/$1.swift" "$out/Reader.o" -framework IOKit -framework CoreFoundation -o "$out/$1"
"$out/$1"
