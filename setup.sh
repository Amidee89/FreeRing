#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:$PATH"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "==> Generating Xcode project with xcodegen..."
xcodegen generate

echo "==> Done! Open FreeRing.xcodeproj in Xcode (or open Package.swift for SwiftPM library development)."
