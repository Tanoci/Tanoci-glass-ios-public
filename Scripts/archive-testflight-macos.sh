#!/bin/bash
# Creates a signed local archive only. Never uploads or invites testers.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "A Mac with Xcode is required. No archive was created." >&2
  exit 1
fi
command -v python3 >/dev/null || { echo "Install Python 3 for the configuration check." >&2; exit 1; }
run_dir=".build/TestFlight/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$run_dir"
python3 Scripts/release_preflight.py --require-macos --output "$run_dir/preflight.json"
xcodebuild -version > "$run_dir/xcode-version.txt"
xcodebuild -workspace Tanosi.xcworkspace -scheme TanosiDevice -configuration Release \
  -destination 'generic/platform=iOS' -resolvePackageDependencies \
  2>&1 | tee "$run_dir/dependencies.log"
# Xcode account/signing must already be configured on this Mac. This command
# does not request automatic provisioning changes or bypass signing failures.
xcodebuild -workspace Tanosi.xcworkspace -scheme TanosiDevice -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$run_dir/Tanosi.xcarchive" \
  -derivedDataPath "$run_dir/DerivedData" archive \
  2>&1 | tee "$run_dir/archive.log"
test -d "$run_dir/Tanosi.xcarchive/Products/Applications/TanosiDevice.app"
echo "Created local archive: $run_dir/Tanosi.xcarchive"
echo "Open this archive in Xcode Organizer, validate, then distribute to TestFlight Internal Only."
echo "No IPA was exported and no upload occurred. See Docs/TESTFLIGHT-INTERNAL-KO.md."
