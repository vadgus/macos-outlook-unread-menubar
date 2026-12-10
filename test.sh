#!/bin/zsh
# Build and run the tests of Sources/Core.swift. Needs only the Command Line Tools.
set -euo pipefail

HERE="${0:A:h}"
BUILD="$HERE/.build"
mkdir -p "$BUILD"
swiftc -swift-version 5 -o "$BUILD/tests" "$HERE/Sources/Core.swift" "$HERE/Tests/main.swift"
"$BUILD/tests"
