#!/bin/zsh
# Build the plain Swift tests and exercise the shell scripts in isolated homes.
set -euo pipefail

HERE="${0:A:h}"
BUILD="$HERE/.build"
mkdir -p "$BUILD"
swiftc -swift-version 6 -warnings-as-errors -o "$BUILD/tests" "$HERE/Sources/Core.swift" "$HERE/Tests/main.swift"
"$BUILD/tests"
zsh "$HERE/Tests/uninstaller.sh"
zsh "$HERE/Tests/installer.sh"
