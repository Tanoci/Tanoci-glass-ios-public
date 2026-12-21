from harness_copy import copy_if_changed
from pathlib import Path
import subprocess,shutil,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/phone-communication-ui-check').resolve();scratch.mkdir(exist_ok=True)
sources=[product/'App/Services/PhoneCommunicationUI.swift']+list((product/'Sources/TanosiCore').glob('*.swift'))
copies=[(sources[0],scratch/'Sources/PhoneCommunicationUIHarness/PhoneCommunicationUI.swift')]
copies += [(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[1:]]
fixtures=[(Path('work/phone-communication-ui-harness/UIKit.swift'),'Sources/UIKit/UIKit.swift'),
    (Path('work/phone-communication-ui-harness/MessageUI.swift'),'Sources/MessageUI/MessageUI.swift'),
    (Path('work/phone-communication-ui-harness/Tests.swift'),'Tests/PhoneCommunicationUITests/Tests.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"PhoneCommunicationUICheck",targets:[.target(name:"TanosiCore"),.target(name:"UIKit"),.target(name:"MessageUI",dependencies:["UIKit"]),
.target(name:"PhoneCommunicationUIHarness",dependencies:["TanosiCore","UIKit","MessageUI"]),
.testTarget(name:"PhoneCommunicationUITests",dependencies:["PhoneCommunicationUIHarness","TanosiCore","UIKit","MessageUI"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/phone-communication-ui-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 21 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/phone-communication-ui-harness';folder.mkdir(exist_ok=True)
files=list(sources)
for path,_ in fixtures:
    target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=21,failures=0,nativeRuntimeVerified=False,
    scope='Exact PhoneCommunicationUI source on Windows with UIKit/MessageUI mocks. Validated tel URL, capability/foreground/consent gates, one-shot IDs, delayed and duplicate callbacks, honest unknown receipts, native-owner retention, SMS recipients/body, presentation and dismissal callbacks tested. Apple SDK typechecking, OS confirmation/composer UI, actual calls/messages and audio retirement integration remain unverified.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/phone-communication-ui-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
