from harness_copy import copy_if_changed
from pathlib import Path
import subprocess,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/inspect-view-check').resolve();scratch.mkdir(exist_ok=True)
sources=[product/'App/Services/PhoneInspectView.swift']+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(sources[0],scratch/'Sources/InspectViewHarness/PhoneInspectView.swift')]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[1:]]
fixture=Path('work/inspect-view-harness/Tests.swift');copies.append((fixture,scratch/'Tests/InspectViewTests/Tests.swift'))
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"InspectViewCheck",targets:[.target(name:"TanosiCore"),
.target(name:"InspectViewHarness",dependencies:["TanosiCore"]),
.testTarget(name:"InspectViewTests",dependencies:["InspectViewHarness","TanosiCore"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/inspect-view-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 14 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/inspect-view-harness';folder.mkdir(exist_ok=True)
target=folder/'Tests.swift';copy_if_changed(fixture,target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=14,failures=0,nativeRuntimeVerified=False,customerVisualSourceConnected=True,
 scope='Actual PhoneInspectView source compiled on Windows with injected capture, normalization and analysis. Fourteen tests cover fresh-only sequencing, exact connection, foreground/privacy revocation at async boundaries and per-send permission, cancellation, reset, physical retirement, no automatic retry or stored-photo fallback. Does not verify Apple ImageIO, real BLE, broker, provider, voice playback or SwiftUI composition.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in sources+[target]])
(product/'Verification/inspect-view-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
copy_if_changed(logpath,product/'Verification/inspect-view-harness.txt')
