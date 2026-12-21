from pathlib import Path
from datetime import datetime, timezone
import hashlib, importlib.util, json, plistlib, shutil, struct, subprocess, sys, tempfile, zlib

base = Path(__file__).resolve().parents[1]
root = base/'outputs/TanosiIOS'
spec = importlib.util.spec_from_file_location('preflight', root/'Scripts/release_preflight.py')
module = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(module)
sys.path.insert(0, str(base/'work/qa-deps-20261009'))
from openstep_parser import OpenStepDecoder
checks = []
def check(name, value):
    checks.append(dict(name=name, passed=bool(value)))
    assert value, name
def rows(folder):
    return {r['name']: r['passed'] for r in module.audit(folder)['checks']}

actual = rows(root)
check('Current placeholder, absent team and icon rejected', not actual['bundle_identifier'] and not actual['development_team'] and not actual['app_icon'])
check('First-party privacy plist parses with expected reasons', actual['first_party_required_reasons'])
check('iPad orientations declared without changing iPhone orientations', actual['ipad_orientations'] and len(plistlib.loads((root/'App/Info.plist').read_bytes())['UISupportedInterfaceOrientations'])==3)
with tempfile.TemporaryDirectory(prefix='tanosi-preflight-') as temp:
    fixture = Path(temp)
    (fixture/'Config').mkdir()
    (fixture/'App').mkdir()
    shutil.copyfile(root/'Config/Base.xcconfig', fixture/'Config/Base.xcconfig')
    shutil.copyfile(root/'App/PrivacyInfo.xcprivacy', fixture/'App/PrivacyInfo.xcprivacy')
    local = fixture/'Config/Local.xcconfig'
    # Synthetic settings below are never written to the product or used to sign.
    local.write_text('TANOSI_APP_BUNDLE_IDENTIFIER = org.testfixture.tanosi\nDEVELOPMENT_TEAM = ABCDE12345\nASSETCATALOG_COMPILER_APPICON_NAME = AppIcon\n', encoding='utf-8')
    value = rows(fixture)
    check('Local configuration overrides loaded', value['bundle_identifier'] and value['development_team'])
    check('Missing binaries and icon still rejected with valid settings', not value['vendor_binaries'] and not value['app_icon'])
    check('Missing iPad orientations rejected', not value['ipad_orientations'])
    shutil.copyfile(root/'App/Info.plist', fixture/'App/Info.plist')
    check('All iPad orientations accepted', rows(fixture)['ipad_orientations'])
    catalog = fixture/'App/Assets.xcassets/AppIcon.appiconset'
    catalog.mkdir(parents=True)
    def png(size):
        def chunk(kind, data): return struct.pack('>I', len(data))+kind+data+struct.pack('>I', zlib.crc32(kind+data))
        return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',size,size,8,2,0,0,0))+chunk(b'IDAT',zlib.compress((b'\0'+b'\0'*(size*3))*size))+chunk(b'IEND',b'')
    (catalog/'Contents.json').write_text(json.dumps({'images':[{'size':'1024x1024','filename':'fixture.png'}]}), encoding='utf-8')
    (catalog/'fixture.png').write_bytes(png(1))
    check('Mislabelled small image rejected', not rows(fixture)['app_icon'])
    (catalog/'fixture.png').write_bytes(png(1024))
    check('Real PNG dimensions recognized in disposable fixture', rows(fixture)['app_icon'])
    (catalog/'Contents.json').write_text(json.dumps({'images':[{'size':'1024x1024','filename':'../fixture.png'}]}), encoding='utf-8')
    check('Catalog filename traversal rejected', not rows(fixture)['app_icon'])
    (fixture/'App/PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({}))
    check('Empty required-reasons declaration rejected', not rows(fixture)['first_party_required_reasons'])

project = OpenStepDecoder.ParseFromFile((root/'Tanosi.xcodeproj/project.pbxproj').open(encoding='utf-8'))
objects = project['objects']
for target in ['Tanosi', 'TanosiDevice']:
    obj = next(x for x in objects.values() if x['isa']=='PBXNativeTarget' and x['name']==target)
    resources = [objects[objects[b]['fileRef']]['path'] for p in obj['buildPhases'] if objects[p]['isa']=='PBXResourcesBuildPhase' for b in objects[p]['files']]
    check(target+' bundles own privacy resource once', resources.count('PrivacyInfo.xcprivacy')==1)

bash = 'C:/Program Files/Git/bin/bash.exe'
script = root/'Scripts/archive-testflight-macos.sh'
syntax = subprocess.run([bash,'-n',str(script)], capture_output=True, text=True)
check('Archive shell syntax', syntax.returncode==0)
guard = subprocess.run([bash,str(script)], capture_output=True, text=True)
check('Windows archive fails closed before creating build output', guard.returncode==1 and 'No archive was created' in guard.stderr)

result = dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(), scope='Deployment tooling regression only; no Apple build',
              checks=checks, passed=len(checks), total=len(checks),
              sourceFiles=[dict(path=p.relative_to(root).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in
                [root/'Scripts/release_preflight.py', script,root/'Scripts/generate_project.py',root/'App/PrivacyInfo.xcprivacy',root/'App/Info.plist',root/'Tanosi.xcodeproj/project.pbxproj']],
              archiveGuardOutput=guard.stderr.strip())
(root/'Verification/release-preparation-checks.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print(json.dumps({'passed':len(checks),'total':len(checks),'archiveCreated':False}))
