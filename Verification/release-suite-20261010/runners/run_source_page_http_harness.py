from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime, timezone
import subprocess, json, hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/source-page-http-check').resolve();scratch.mkdir(exist_ok=True)
app=product/'App/Services/PhonePublicSourcePageTransport.swift'
sources=[app]+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(app,scratch/'Sources/SourcePageHTTPHarness'/app.name)]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[1:]]
fixture=Path('work/source-page-http-harness/Tests.swift');copies.append((fixture,scratch/'Tests/SourcePageHTTPTests/Tests.swift'))
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"SourcePageHTTPCheck",targets:[.target(name:"TanosiCore"),.target(name:"SourcePageHTTPHarness",dependencies:["TanosiCore"]),.testTarget(name:"SourcePageHTTPTests",dependencies:["SourcePageHTTPHarness","TanosiCore"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/source-page-http-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 19 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/source-page-http-harness';folder.mkdir(exist_ok=True);copy_if_changed(fixture,folder/'Tests.swift')
files=sources+[folder/'Tests.swift']
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=19,failures=0,nativeRuntimeVerified=False,liveHTTPVerified=False,
 scope='Actual portable operation state machine in PhonePublicSourcePageTransport with real Core on Windows.19 synthetic DNS/socket lifecycle cases cover numeric pinning, DNS admission, request identity, incremental text, redirect/compression/size rejection, TLS/send failure, cancellation in each phase, late/duplicate callbacks and physical cancellation at the fixed2.5-second deadline. Apple Network/Security/dnssd factory branch is not compiled or executed. No actual DNS, TLS, certificate, Apple SDK or network success claim.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/source-page-http-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
