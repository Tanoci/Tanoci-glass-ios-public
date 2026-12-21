"""Import only the reviewed iOS framework payloads; never execute vendor code.
Usage: python3 Scripts/import_vendor_sdk.py /path/to/M08E.zip (or nested iOS ZIP)
"""
from pathlib import Path, PurePosixPath
from zipfile import ZipFile
import hashlib
import io
import json
import sys

ROOT = Path(__file__).resolve().parents[1]
EXPECTED = '38b0e489a059655220e593a749d237dfa5e9e9bc2b0ee6bf1447170e066c0971'
NAMES = ['CRPSmartGlasses', 'JL_OTALib', 'JL_HashPair', 'JLLogHelper', 'SpeexKit', 'MZEncryptSDK', 'openssl']
data = Path(sys.argv[1]).read_bytes()
if hashlib.sha256(data).hexdigest() != EXPECTED:
    with ZipFile(io.BytesIO(data)) as outer:
        matches = [n for n in outer.namelist() if n.startswith('IOS-SDK-Glasses-1.1.5') and n.endswith('.zip')]
        if len(matches) != 1:
            raise SystemExit('Expected the reviewed M08E archive or its iOS 1.1.5 archive.')
        data = outer.read(matches[0])
if hashlib.sha256(data).hexdigest() != EXPECTED:
    raise SystemExit('SDK archive hash differs from the reviewed 1.1.5 package; review it first.')

destination = (ROOT/'Vendor/Frameworks').resolve()
destination.mkdir(parents=True, exist_ok=True)
records, omitted = [], []
with ZipFile(io.BytesIO(data)) as package:
    for name in NAMES:
        payload = package.read(f'IOS-SDK-Glasses-1.1.5/Framework/{name}.framework.zip')
        with ZipFile(io.BytesIO(payload)) as framework:
            for entry in framework.infolist():
                p = PurePosixPath(entry.filename)
                if entry.is_dir() or '__MACOSX' in p.parts or p.name.startswith('._') or p.name == '.DS_Store':
                    continue
                if p.is_absolute() or '..' in p.parts or '\\' in entry.filename or ':' in entry.filename:
                    raise SystemExit('Unsafe ZIP member path')
                if not p.parts or p.parts[0] != f'{name}.framework':
                    raise SystemExit('Unexpected framework member')
                if 'Frameworks' in p.parts or '_CodeSignature' in p.parts:
                    # Xcode embeds/re-signs the top-level dependency once; do not
                    # ship nested copies of JLLogHelper or stale vendor signatures.
                    omitted.append(entry.filename)
                    continue
                if (entry.external_attr >> 16) & 0o170000 == 0o120000:
                    raise SystemExit('Unexpected symlink: review before importing')
                target = destination.joinpath(*p.parts).resolve()
                if destination not in target.parents:
                    raise SystemExit('ZIP path escaped framework destination')
                content = framework.read(entry)
                if target.exists() and target.read_bytes() != content:
                    raise SystemExit(f'Refusing to overwrite modified vendor member: {p}')
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(content)
                records.append({'path':str(target.relative_to(ROOT)).replace('\\','/'),
                                'sha256':hashlib.sha256(content).hexdigest()})
    privacy_source = ROOT/'Vendor/PrivacyManifests/CRPSmartGlasses/PrivacyInfo.xcprivacy'
    privacy_target = destination/'CRPSmartGlasses.framework/PrivacyInfo.xcprivacy'
    privacy_bytes = privacy_source.read_bytes()
    privacy_target.write_bytes(privacy_bytes)
    records.append({'path':str(privacy_target.relative_to(ROOT)).replace('\\','/'),
                    'sha256':hashlib.sha256(privacy_bytes).hexdigest()})
    (ROOT/'Vendor/IMPORT-MANIFEST.json').write_text(json.dumps({
    'sourceArchiveSHA256':EXPECTED,'version':'1.1.5','frameworks':NAMES,
    'preservedFiles':records,'omittedNestedFrameworksAndSignatures':omitted,
    'scope':'Local development import from user-provided SDK, no device execution or redistribution-rights assertion.'
},ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print(f'Imported {len(NAMES)} frameworks / {len(records)} files; retained original file hashes.')
