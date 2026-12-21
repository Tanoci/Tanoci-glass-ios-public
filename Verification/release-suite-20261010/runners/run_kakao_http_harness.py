from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime, timezone
import subprocess, json, hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0], 'work/run_core_tests.py', 'exec'), scope, scope)
product=scope['product']; scratch=Path('work/kakao-http-check').resolve(); scratch.mkdir(exist_ok=True)
app=product/'App/Services/PhoneKakaoEvidenceTransport.swift'
sources=[app]+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(app,scratch/'Sources/KakaoHTTPHarness'/app.name)]
copies += [(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[1:]]
fixture=Path('work/kakao-http-harness/Tests.swift')
copies += [(fixture,scratch/'Tests/KakaoHTTPTests/Tests.swift')]
for a,b in copies: b.parent.mkdir(parents=True,exist_ok=True); copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"KakaoHTTPCheck",targets:[.target(name:"TanosiCore"),
.target(name:"KakaoHTTPHarness",dependencies:["TanosiCore"]),
.testTarget(name:"KakaoHTTPTests",dependencies:["KakaoHTTPHarness","TanosiCore"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/kakao-http-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw); destination.flush(); line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']): print(line,flush=True)
result=process.wait(); log=logpath.read_text(encoding='utf-8',errors='replace')
if result: raise SystemExit(result)
assert 'Executed 19 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/kakao-http-harness'; folder.mkdir(exist_ok=True)
copy_if_changed(fixture,folder/'Tests.swift')
files=sources+[folder/'Tests.swift']
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=19,failures=0,nativeRuntimeVerified=False,liveHTTPVerified=False,
    scope='Exact broker-only Kakao HTTP adapter and Core web/local evidence clients on Windows FoundationNetworking URLProtocol fixtures. Covers fixed POST schema/headers, separate search/coordinate grants and stale grant rejection, response limits/MIME/URL/status, redirect refusal, physical cancellation/total deadline, typed web/local round trips and turn-bound place store, two-stage named-anchor lookup and coordinate-denied second stage, fifteen-result restaurant request/admission/shortlist round trip, actual web-client evidence to matched-branch literal menu extraction, and grouped restaurant food enrichment through both web/blog requests without coordinates, plus actual restaurant lookup primary/fallback/ranking/enrichment/publication and missing-connection stop; generic named-anchor continuation with same-anchor preference fallback, ticket publication and coordinate-denied physical second-stage prevention. No live broker/Kakao/Apple SDK, UI grant composition or legacy direct REST key flow. URLSession uses bounded request interval and explicit total deadline; Android separate connect timeout equivalence remains unverified',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/kakao-http-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
