from harness_copy import copy_if_changed
from pathlib import Path
import subprocess,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/main-public-search-check').resolve();scratch.mkdir(exist_ok=True)
apps=[product/'App/Services'/n for n in ['PhoneWeatherLastLocation.swift','PhoneSearchLocation.swift','PhoneWeatherWebSearch.swift','PhoneMainPublicSearch.swift','PhoneKakaoEvidenceTransport.swift','PhoneCorpusSearchTransport.swift','PhoneGithubPublicTransport.swift']]
apps += [product/'App/Services'/n for n in ['PhonePerplexityConsent.swift','PhonePerplexitySearchTransport.swift']]
core=list((product/'Sources/TanosiCore').glob('*.swift'));sources=apps+core
copies=[(p,scratch/'Sources/MainPublicSearchHarness'/p.name) for p in apps]
copies += [(p,scratch/'Sources/TanosiCore'/p.name) for p in core]
fixtures=[(Path('work/current-location-harness/CoreLocation.swift'),'Sources/CoreLocation/CoreLocation.swift'),
 (Path('work/current-location-harness/UIKit.swift'),'Sources/UIKit/UIKit.swift'),
 (Path('work/main-public-search-harness/Tests.swift'),'Tests/MainPublicSearchTests/Tests.swift'),
 (Path('work/main-public-search-harness/NativeResearchStub.swift'),'Sources/MainPublicSearchHarness/NativeResearchStub.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
fixtureSource=product/'Tests/TanosiCoreTests/HermesPersonalizationTests.swift'
fixtureTarget=scratch/'Tests/MainPublicSearchTests/HermesFixtures.swift'
fixtureTarget.write_text(fixtureSource.read_text(encoding='utf-8').split('@MainActor final class HermesPersonalizationTests:')[0],encoding='utf-8')
combine=scratch/'Sources/Combine/Combine.swift';combine.parent.mkdir(exist_ok=True)
combine.write_text('public protocol ObservableObject: AnyObject {}\n@propertyWrapper public struct Published<Value> { public var wrappedValue: Value; public init(wrappedValue: Value) { self.wrappedValue = wrappedValue } }\n',encoding='utf-8')
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"MainPublicSearchCheck",targets:[.target(name:"TanosiCore"),.target(name:"CoreLocation"),.target(name:"UIKit"),.target(name:"Combine"),
.target(name:"MainPublicSearchHarness",dependencies:["TanosiCore","CoreLocation","UIKit","Combine"]),
.testTarget(name:"MainPublicSearchTests",dependencies:["MainPublicSearchHarness","TanosiCore","CoreLocation","UIKit"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/main-public-search-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 42 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/main-public-search-harness';folder.mkdir(exist_ok=True);files=list(sources)
copy_if_changed(fixtureTarget,folder/'HermesFixtures.swift');files += [fixtureSource,folder/'HermesFixtures.swift']
for path,_ in fixtures:
 target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=42,failures=0,nativeRuntimeVerified=False,customerSearchConnected=True,
 scope='Exact PhoneMainPublicSearch with real Core, shared Perplexity preference model and client, plus Kakao/Corpus/GitHub/Perplexity adapters on Windows.35 synthetic tests cover public search, location ownership, weather, optional-provider consent/admission/counts/cancellation, current-session domain hints, domestic/foreign market selectors, actual page-reader calls for coverage gaps, historical rereads, session/stop isolation and bounded historical wait. CoreLocation/UIKit/Combine, native research and live page-transport factories are stubs; injected page fetches exercise real MainSearchPageReader and MainSearchFollowupMerge. The actual portable HTTP operation has a separate19-case harness. No external requests, Apple SDK build, rendered UI, real DNS/TLS, physical device or live provider verification. Two further progress cases verify confirmed request/coordinator identity and cancellation plus a positively observed fresh invocation, excluding stale callbacks.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/main-public-search-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
