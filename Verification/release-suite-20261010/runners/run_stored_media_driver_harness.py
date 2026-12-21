from harness_copy import copy_if_changed
from pathlib import Path
import subprocess, shutil, json, hashlib
from datetime import datetime, timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product']; scratch=Path('work/stored-media-driver-check').resolve(); scratch.mkdir(exist_ok=True)
app=[product/name for name in ['App/VendorGlassesDriver.swift','App/Platform/VendorPCMRelay.swift','App/Platform/VendorCaptureRelay.swift','App/Platform/VendorVisualPhotoRelay.swift','App/Services/M08LiveEndpoint.swift']]
sources=app+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(p,scratch/'Sources/StoredMediaDriverHarness'/p.name) for p in app]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[len(app):]]
fixtures=[(Path('work/stored-media-driver-harness/CoreBluetooth.swift'),'Sources/CoreBluetooth/CoreBluetooth.swift'),
          (Path('work/stored-media-driver-harness/CRPSmartGlasses.swift'),'Sources/CRPSmartGlasses/CRPSmartGlasses.swift'),
          (Path('work/stored-media-driver-harness/Tests.swift'),'Tests/StoredMediaDriverTests/Tests.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies: b.parent.mkdir(parents=True,exist_ok=True); copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"StoredMediaDriverCheck",targets:[.target(name:"TanosiCore"),.target(name:"CoreBluetooth"),
.target(name:"CRPSmartGlasses",dependencies:["CoreBluetooth"]),
.target(name:"StoredMediaDriverHarness",dependencies:["TanosiCore","CoreBluetooth","CRPSmartGlasses"],swiftSettings:[.define("TANOSI_VENDOR_SDK")]),
.testTarget(name:"StoredMediaDriverTests",dependencies:["StoredMediaDriverHarness","TanosiCore","CoreBluetooth","CRPSmartGlasses"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],cwd=scratch,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/stored-media-driver-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']): print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 41 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/stored-media-driver-harness';folder.mkdir(exist_ok=True)
files=list(sources)
for path,_ in fixtures:
    target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=41,failures=0,nativeRuntimeVerified=False,
    scope='Exact product VendorGlassesDriver and PCM, capture, visual-photo relay sources with TANOSI_VENDOR_SDK enabled on Windows. CoreBluetooth and CRPSmartGlasses are explicit mocks; sandbox-local injected SDK scratch directory. Tests cover command arguments, readback before start, media ownership, cancellation, late callbacks, connection generations and privacy lock. Sixteen added AI-photo cases cover AI mode, borrowed-byte copy, callback lifetime/ownership, duplicate suppression, post-image idle retirement, cancellation, reconnect quarantine, and other SDK owners. Existing cases also assert the main-conversation resume availability projection stays false while photo/video/capture owners or quarantines exist and becomes true after observed retirement. Not Apple SDK type checking, real BLE, firmware, audio, stored files or physical recording acceptance.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/stored-media-driver-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
copy_if_changed(logpath,product/'Verification/stored-media-driver-harness.txt')
