from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime, timezone
import subprocess, json, hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0], 'work/run_core_tests.py', 'exec'), scope, scope)
product=scope['product']; scratch=Path('work/perplexity-http-check').resolve(); scratch.mkdir(exist_ok=True)
app=product/'App/Services/PhonePerplexitySearchTransport.swift'
sources=[app]+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(app,scratch/'Sources/PerplexityHTTPHarness'/app.name)]
copies += [(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[1:]]
fixture=Path('work/perplexity-http-harness/Tests.swift')
copies += [(fixture,scratch/'Tests/PerplexityHTTPTests/Tests.swift')]
for a,b in copies: b.parent.mkdir(parents=True,exist_ok=True); copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"PerplexityHTTPCheck",targets:[.target(name:"TanosiCore"),
.target(name:"PerplexityHTTPHarness",dependencies:["TanosiCore"]),
.testTarget(name:"PerplexityHTTPTests",dependencies:["PerplexityHTTPHarness","TanosiCore"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/perplexity-http-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw); destination.flush(); line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']): print(line,flush=True)
result=process.wait(); log=logpath.read_text(encoding='utf-8',errors='replace')
if result: raise SystemExit(result)
assert 'Executed 13 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/perplexity-http-harness'; folder.mkdir(exist_ok=True)
copy_if_changed(fixture,folder/'Tests.swift')
files=sources+[folder/'Tests.swift']
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=13,failures=0,nativeRuntimeVerified=False,liveHTTPVerified=False,
    scope='Exact PhonePerplexitySearchTransport and full Core on Windows FoundationNetworking, URLProtocol fixtures only. Tests fixed endpoint and request body, short-lived lease round trips, typed failure receipt bodies, status/MIME/URL/stream limits, no automatic paid retry, redirect refusal, physical cancellation and13-second total deadline. No live provider, Apple SDK, entitlements or network success claim',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/perplexity-http-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
