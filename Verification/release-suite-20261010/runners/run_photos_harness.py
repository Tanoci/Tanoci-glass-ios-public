from pathlib import Path
import subprocess,shutil,hashlib,json
from datetime import datetime,timezone
runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/photos-check').resolve();scratch.mkdir(exist_ok=True)
# Keep a mock module named CryptoKit out of the shared Core build search path.
# Only this harness's tests may see the explicitly non-cryptographic adapter.
shutil.copytree(product/'Sources/TanosiCore',scratch/'Sources/TanosiCore',dirs_exist_ok=True)
package=scratch/'Package.swift'
original=b'// swift-tools-version: 5.9\nimport PackageDescription\nlet package = Package(name: "PhonePhotosCheck", targets: [\n    .target(name: "TanosiCore")\n])\n'
source=product/'App/Platform/PhonePhotoLibrary.swift'
lookup=product/'App/Platform/CapturePhotosReceiptLookup.swift'
core_files=[product/'Sources/TanosiCore'/name for name in ['PhotoExport.swift','ImportedCapture.swift','CaptureExportCoordinator.swift']]
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core_files)
fixtures=[('Photos.swift','Sources/Photos/Photos.swift'),('UIKit.swift','Sources/UIKit/UIKit.swift'),('UniformTypeIdentifiers.swift','Sources/UniformTypeIdentifiers/UT.swift'),('CryptoKit.swift','Sources/CryptoKit/CryptoKit.swift'),('Tests.swift','Tests/PhonePhotosTests/Tests.swift')]
copies=[(source,scratch/'Sources/PhonePhotosHarness/PhonePhotoLibrary.swift'),(lookup,scratch/'Sources/PhonePhotosHarness/CapturePhotosReceiptLookup.swift')]+[(Path('work/photos-harness')/a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
extra='''
        .target(name: "Photos"),
        .target(name: "UIKit"),
        .target(name: "UniformTypeIdentifiers"),
        .target(name: "CryptoKit"),
        .target(name: "PhonePhotosHarness", dependencies: ["TanosiCore", "Photos", "UIKit", "UniformTypeIdentifiers", "CryptoKit"]),
        .testTarget(name: "PhonePhotosTests", dependencies: ["TanosiCore", "PhonePhotosHarness", "Photos", "UIKit", "CryptoKit"]),'''
try:
    package.write_text(original.decode('utf-8').replace('targets: [','targets: ['+extra),encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','PhonePhotosTests','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    logpath=Path('work/photos-harness.log')
    with logpath.open('wb') as destination:
        for raw in process.stdout:
            destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
            if any(token in line for token in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
    result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
    if result:raise SystemExit(result)
    assert 'Executed 29 tests, with 0 failures' in log
    assert all(a.read_bytes()==b.read_bytes() for a,b in copies),'Inputs changed during tests'
    verification=product/'Verification/photos-harness';verification.mkdir(exist_ok=True)
    files=[source,lookup,*core_files]
    for name,_ in fixtures:
        target=verification/name;shutil.copyfile(Path('work/photos-harness')/name,target);files.append(target)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=29,failures=0,
        scope='Exact App PhonePhotoLibrary and CapturePhotosReceiptLookup compiled/executed on Windows with mock Photos, UIKit, UTType and NON-CRYPTOGRAPHIC digest adapter. Tests permission/album transactions, cancellation, receipt classification and streamed original matching. Does not verify SHA-256, Apple API typecheck, OS permissions, native Photos commits/resource bytes, named albums or device runtime.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
    (product/'Verification/photos-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:package.write_bytes(original)
