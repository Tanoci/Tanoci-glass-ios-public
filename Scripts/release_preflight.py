"""Read-only release configuration audit, not an Apple build or acceptance test."""
from pathlib import Path
import argparse
from datetime import datetime, timezone
import json
import platform
import plistlib
import re
import shutil
import struct
import subprocess


def settings(root):
    values = {}
    for name in ('Base.xcconfig', 'Local.xcconfig'):
        path = root / 'Config' / name
        if not path.is_file():
            continue
        for line in path.read_text(encoding='utf-8').splitlines():
            match = re.fullmatch(r'\s*([A-Z_]+)\s*=\s*([^\r\n]*?)\s*', line.split('//', 1)[0])
            if match:
                values[match[1]] = match[2].strip().strip('"')
    return values


def audit(root, require_macos=False):
    checks = []
    warnings = []

    def check(name, passed, detail):
        checks.append(dict(name=name, passed=bool(passed), detail=detail))

    cfg = settings(root)
    bundle = cfg.get('TANOSI_APP_BUNDLE_IDENTIFIER', '')
    team = cfg.get('DEVELOPMENT_TEAM', '')
    check('bundle_identifier', re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', bundle)
          and not any(s in bundle.lower() for s in ('example', 'replace', 'placeholder')),
          'A registered Bundle ID is required; com.example.* identifiers are not suitable for distribution.')
    check('development_team', re.fullmatch(r'[A-Z0-9]{10}', team),
          'Set the actual 10-character Apple Team ID in Config/Local.xcconfig.')
    check('version', re.fullmatch(r'\d+\.\d+(?:\.\d+)?', cfg.get('MARKETING_VERSION', '')),
          'The native iOS version must be numeric; Android play36 remains the comparison baseline.')
    check('build_number', re.fullmatch(r'[1-9]\d*', cfg.get('CURRENT_PROJECT_VERSION', '')),
          'Use an unused, increasing build number; local checks cannot inspect App Store Connect history.')
    try:
        info = plistlib.loads((root/'App/Info.plist').read_bytes())
        all_orientations = {'UIInterfaceOrientationPortrait', 'UIInterfaceOrientationPortraitUpsideDown',
                            'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight'}
        ipad_ok = '2' not in cfg.get('TARGETED_DEVICE_FAMILY', '').split(',') or set(info.get('UISupportedInterfaceOrientations~ipad', info.get('UISupportedInterfaceOrientations', []))) == all_orientations
    except (OSError, ValueError, TypeError, plistlib.InvalidFileException):
        ipad_ok = False
    check('ipad_orientations', ipad_ok, 'This iPad-enabled app declares all four iPad interface orientations; native adaptive layout still requires testing.')

    icon_name = cfg.get('ASSETCATALOG_COMPILER_APPICON_NAME', '')
    icon_ok = False
    # A catalog name is a single path component, never an arbitrary filesystem path.
    if re.fullmatch(r'[A-Za-z0-9_-]+', icon_name):
        catalog = root / 'App/Assets.xcassets' / (icon_name + '.appiconset')
        try:
            for item in json.loads((catalog/'Contents.json').read_text(encoding='utf-8'))['images']:
                filename = item.get('filename', '')
                if not filename or Path(filename).name != filename or '\\' in filename:
                    continue
                header = (catalog/filename).read_bytes()[:33]
                if item.get('size') == '1024x1024' and header[:8] == b'\x89PNG\r\n\x1a\n' and len(header) == 33:
                    icon_ok |= struct.unpack('>II', header[16:24]) == (1024, 1024)
        except (OSError, ValueError, KeyError, TypeError):
            pass
    check('app_icon', icon_ok, 'A real 1024x1024 PNG and selected AppIcon catalog are required. Xcode must also validate opacity/color format.')

    try:
        manifest = plistlib.loads((root/'App/PrivacyInfo.xcprivacy').read_bytes())
        reasons = {x['NSPrivacyAccessedAPIType']: set(x['NSPrivacyAccessedAPITypeReasons'])
                   for x in manifest['NSPrivacyAccessedAPITypes']}
        required = {'UserDefaults': {'CA92.1'}, 'SystemBootTime': {'35F9.1', '8FFB.1'},
                    'FileTimestamp': {'C617.1'}, 'DiskSpace': {'E174.1'}}
        privacy_ok = all(value <= reasons.get('NSPrivacyAccessedAPICategory'+key, set()) for key, value in required.items())
    except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException):
        privacy_ok = False
    check('first_party_required_reasons', privacy_ok,
          'Checks the app-owned required-reason entries only; SDK privacy and data collection need separate review.')
    vendor_names = ('CRPSmartGlasses', 'JL_OTALib', 'JL_HashPair', 'JLLogHelper', 'SpeexKit', 'MZEncryptSDK', 'openssl')
    missing = [name for name in vendor_names if not (root/'Vendor/Frameworks'/f'{name}.framework'/name).is_file()]
    check('vendor_binaries', not missing, 'Missing framework binaries: ' + (', '.join(missing) or 'none'))
    crp_manifest = root/'Vendor/Frameworks/CRPSmartGlasses.framework/PrivacyInfo.xcprivacy'
    crp_manifest_source = root/'Vendor/PrivacyManifests/CRPSmartGlasses/PrivacyInfo.xcprivacy'
    try:
        crp_manifest_bytes = crp_manifest.read_bytes()
        crp_privacy = plistlib.loads(crp_manifest_bytes)
        crp_manifest_ok = crp_manifest_bytes == crp_manifest_source.read_bytes() and all(
            key in crp_privacy for key in ('NSPrivacyTracking', 'NSPrivacyTrackingDomains',
                                           'NSPrivacyCollectedDataTypes', 'NSPrivacyAccessedAPITypes'))
    except (OSError, ValueError, TypeError, plistlib.InvalidFileException):
        crp_manifest_ok = False
    check('crpsmartglasses_privacy_manifest', crp_manifest_ok,
          'BoringSSL manifest must be present inside the embedded CRPSmartGlasses.framework bundle.')
    warnings.append('Vendor SDK privacy/signatures, encryption classification and service data practices are not certified by this script.')
    warnings.append('No iPhone/SDK behavior, rendered Android parity, server connection, provisioning or App Store acceptance is tested here.')
    if cfg.get('TANOSI_IOS_BROKER_APPROVED') != 'YES' or cfg.get('TANOSI_IOS_BROKER_VERSION', '0') == '0':
        warnings.append('AI broker is disabled/unmapped. An internal UI test build will not provide a working live AI conversation.')

    if require_macos:
        is_mac = platform.system() == 'Darwin'
        check('macos', is_mac, 'A Mac with full Xcode is needed to create an iOS archive.')
        xcode_ok = sdk_ok = False
        if is_mac and shutil.which('xcodebuild') and shutil.which('xcrun'):
            try:
                version = subprocess.run(['xcodebuild', '-version'], capture_output=True, text=True, timeout=30)
                sdk = subprocess.run(['xcrun', '--sdk', 'iphoneos', '--show-sdk-version'], capture_output=True, text=True, timeout=30)
                match = re.search(r'Xcode (\d+)', version.stdout)
                xcode_ok = version.returncode == 0 and bool(match) and int(match[1]) >= 26
                sdk_ok = sdk.returncode == 0 and int(sdk.stdout.strip().split('.')[0]) >= 26
            except (OSError, ValueError, subprocess.TimeoutExpired):
                pass
        check('xcode_26_or_later', xcode_ok, 'Xcode 26+ is required for the current App Store upload rules.')
        check('ios_sdk_26_or_later', sdk_ok, 'The project clock extension also requires the iOS 26+ SDK.')
        check('cocoapods_workspace', (root/'Tanosi.xcworkspace/contents.xcworkspacedata').is_file()
              and (root/'Pods/Manifest.lock').is_file(), 'Run bundle install and bundle exec pod install before using TanosiDevice.')
        af_manifest = root/'Vendor/PrivacyManifests/AFNetworking/PrivacyInfo.xcprivacy'
        pods_project = root/'Pods/Pods.xcodeproj/project.pbxproj'
        try:
            resource_check = subprocess.run(
                ['ruby', '-e', 'require "xcodeproj"; p=Xcodeproj::Project.open(ARGV[0]); t=p.targets.find { |x| x.name == "AFNetworking" }; puts(t && t.resources_build_phase.files_references.any? { |f| f.real_path.to_s == File.expand_path(ARGV[1]) })', str(pods_project.parent), str(af_manifest)],
                capture_output=True, text=True, timeout=30)
            af_manifest_bundled = af_manifest.is_file() and resource_check.returncode == 0 and resource_check.stdout.strip() == 'true'
        except (OSError, subprocess.TimeoutExpired):
            af_manifest_bundled = False
        check('afnetworking_privacy_manifest', af_manifest_bundled,
              'AFNetworking requires its own privacy manifest; run pod install and confirm the manifest is added to the AFNetworking framework resources.')

    return dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(), scope='Configuration audit only; not a build or release approval',
                checks=checks, configurationPassed=all(x['passed'] for x in checks), warnings=warnings)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--require-macos', action='store_true')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    result = audit(Path(__file__).resolve().parents[1], args.require_macos)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
    for row in result['checks']:
        print(('PASS ' if row['passed'] else 'BLOCKED ') + row['name'] + ': ' + row['detail'])
    for warning in result['warnings']:
        print('REVIEW ' + warning)
    raise SystemExit(0 if result['configurationPassed'] else 1)
