from harness_copy import copy_if_changed
from pathlib import Path
import subprocess, shutil, json, hashlib
from datetime import datetime, timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/weather-prefetch-check').resolve();scratch.mkdir(exist_ok=True)
app=[product/('App/Services/'+name+'.swift') for name in ['PhoneCurrentLocation','PhoneSearchLocation','NavigationLocation','WalkingLocation','PhoneWeatherPrefetch','PhoneWeatherLastLocation','PhoneWeatherLocation','PhoneWeatherService','OpenMeteoWeatherClient','PhoneLocationState','PhoneWeatherCityAlias']]
app += [product/'App/Platform/WeatherPrefetchBackground.swift']
sources=app+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(p,scratch/'Sources/WeatherPrefetchHarness'/p.name) for p in app]
copies += [(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[len(app):]]
fixtures=[(Path('work/weather-prefetch-harness/CoreLocation.swift'),'Sources/CoreLocation/CoreLocation.swift'),
    (Path('work/weather-prefetch-harness/UIKit.swift'),'Sources/UIKit/UIKit.swift'),
    (Path('work/weather-prefetch-harness/BackgroundTasks.swift'),'Sources/BackgroundTasks/BackgroundTasks.swift'),
    (Path('work/weather-prefetch-harness/Tests.swift'),'Tests/WeatherPrefetchTests/Tests.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"WeatherPrefetchCheck",targets:[.target(name:"TanosiCore"),.target(name:"CoreLocation"),.target(name:"UIKit"),.target(name:"BackgroundTasks"),
.target(name:"WeatherPrefetchHarness",dependencies:["TanosiCore","CoreLocation","UIKit","BackgroundTasks"]),
.testTarget(name:"WeatherPrefetchTests",dependencies:["WeatherPrefetchHarness","TanosiCore","CoreLocation","UIKit","BackgroundTasks"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/weather-prefetch-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 23 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/weather-prefetch-harness';folder.mkdir(exist_ok=True)
files=list(sources)
for path,_ in fixtures:
    target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=23,failures=0,nativeRuntimeVerified=False,
    scope='Exact background scheduler, prefetch service, passive in-memory granted-precision location handoff and foreground weather cache sources on Windows. Mock Apple BackgroundTasks/UIKit/CoreLocation; injected weather network. Covers KEEP scheduling, power admission, expiry, late result and cache ownership, and background-to-foreground cache reuse. No Apple SDK build, real background scheduling, GPS, weather HTTP or battery runtime verification',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/weather-prefetch-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
