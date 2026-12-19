#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/check"; rmdir "$tmp"' EXIT
xcrun swiftc EmbodiedTeleop/{QuatMath,ImuControl,SpatialControl,TeleopModels,JoystickMapping,ActionEngine,SmartControl,TeleopHaptics}.swift Tests/main.swift -o "$tmp/check"
"$tmp/check" "$@"
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun swiftc -swift-version 5 -typecheck -parse-as-library -sdk "$sdk" \
    -target "$(uname -m)-apple-ios16.0-simulator" EmbodiedTeleop/*.swift
echo "iOS type check passed"
