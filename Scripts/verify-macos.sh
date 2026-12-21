#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This verification requires a Mac with Xcode selected by xcode-select." >&2
  exit 1
fi
mkdir -p Verification
xcodebuild -version | tee Verification/xcode-version.txt
sdk_version="$(xcrun --sdk iphonesimulator --show-sdk-version)"
echo "$sdk_version" | tee Verification/apple-sdk-version.txt
if (( ${sdk_version%%.*} < 26 )); then
  echo "The AlarmKit countdown extension requires the iOS 26 SDK or newer. Use the project's Xcode 26.4 baseline." >&2
  exit 1
fi
swift test 2>&1 | tee Verification/swift-test.log
xcodebuild -project Tanosi.xcodeproj -scheme TanosiSimulator -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/DerivedData ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build \
  2>&1 | tee Verification/ios-build.log
xcodebuild -project Tanosi.xcodeproj -scheme TanosiSimulator -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/DeveloperDerivedData ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG TANOSI_DEVELOPER_TOOLS' build \
  2>&1 | tee Verification/ios-developer-build.log
echo "Core tests and customer/developer simulator builds (including the clock extension) passed. UI/device/audio/actual alarm acceptance remains separate."
