from harness_copy import copy_if_changed
from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/context-bootstrap-check').resolve();scratch.mkdir(exist_ok=True)
app=product/'App/Services/PhoneContextBootstrapController.swift';sources=[app,product/'App/Services/PhoneContextDataReader.swift',product/'Sources/TanosiCore/PhoneContextDerivation.swift',product/'Sources/TanosiCore/PhoneContextStore.swift']
copies=[(p,scratch/'Sources/PhoneContextBootstrapHarness'/p.name) for p in sources[:2]]+[(p,scratch/'Sources/TanosiCore'/p.name) for p in sources[2:]]
fixtures=[(Path('work/phone-context-bootstrap-harness')/(n+'.swift'),'Sources/'+n+'/'+n+'.swift') for n in ['UIKit','Contacts','EventKit','Combine']]
fixtures += [(Path('work/phone-context-bootstrap-harness/Tests.swift'),'Tests/PhoneContextBootstrapTests/Tests.swift')]
fixtures += [(Path('work/phone-context-bootstrap-harness/PlatformDependencies.swift'),'Sources/PhoneContextBootstrapHarness/PlatformDependencies.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"PhoneContextBootstrapCheck",targets:[.target(name:"Combine"),.target(name:"TanosiCore"),.target(name:"UIKit"),.target(name:"Contacts"),.target(name:"EventKit"),
.target(name:"PhoneContextBootstrapHarness",dependencies:["Combine","TanosiCore","UIKit","Contacts","EventKit"]),
.testTarget(name:"PhoneContextBootstrapTests",dependencies:["PhoneContextBootstrapHarness","TanosiCore","UIKit","Contacts","EventKit"])])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/phone-context-bootstrap-harness.log')
with logpath.open('wb') as destination:
 for raw in process.stdout:
  destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 17 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/phone-context-bootstrap-harness';folder.mkdir(exist_ok=True);files=list(sources)
for path,_ in fixtures:
 target=folder/path.name;copy_if_changed(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=17,failures=0,nativeRuntimeVerified=False,
 scope='Exact App bootstrap controller and reader plus Core derivation/store.17 cases cover operation ordering, optional permissions, count-only refresh, partial sources, count-after-commit failure, uncertain write receipt, duplicate operations, cancellation during read/commit, retained physical ownership after timeout, foreground loss and deletion. UIKit, EventKit, Contacts, Combine and permission/production crypto dependencies are explicit mocks. Live factory test uses a NON-cryptographic identity store adapter. No native prompts, AES-GCM, Keychain, app UI or conversation integration verified.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/phone-context-bootstrap-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
