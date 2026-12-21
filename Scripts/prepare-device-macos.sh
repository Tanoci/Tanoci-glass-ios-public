#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Requires macOS and Xcode." >&2
  exit 1
fi
test -f Vendor/Frameworks/CRPSmartGlasses.framework/CRPSmartGlasses
bundle config set --local path .bundle/gems
bundle install
bundle exec pod install
mkdir -p Verification
xcodebuild -workspace Tanosi.xcworkspace -scheme TanosiDevice -configuration Debug \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath .build/DeviceDerivedData CODE_SIGNING_ALLOWED=NO build \
  2>&1 | tee Verification/device-build.log
echo "Unsigned device build passed. Select your Team and iPhone in Xcode to run."
