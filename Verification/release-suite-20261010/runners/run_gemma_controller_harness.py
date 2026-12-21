from pathlib import Path
import subprocess,shutil,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/gemma-controller-check').resolve();scratch.mkdir(exist_ok=True)
sources=[product/p for p in ['App/Services/GemmaModelController.swift','App/Services/GemmaModelManaging.swift',
    'App/Services/GemmaModelStore.swift','App/Services/GemmaModelCatalog.swift','App/Platform/GemmaModelHTTPTransport.swift']]
copies=[(p,scratch/'Sources/GemmaControllerHarness'/p.name) for p in sources]
fixtures=[(Path('work/gemma-harness/FileVerifier.swift'),'Sources/GemmaControllerHarness/FileVerifier.swift'),
    (Path('work/gallery-combine-stub.swift'),'Sources/Combine/Combine.swift'),
    (Path('work/gemma-controller-harness/Tests.swift'),'Tests/GemmaControllerTests/Tests.swift')]
copies += [(a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"GemmaControllerCheck",targets:[.target(name:"Combine"),
.target(name:"GemmaControllerHarness",dependencies:["Combine"]),
.testTarget(name:"GemmaControllerTests",dependencies:["GemmaControllerHarness","Combine"])
])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/gemma-controller-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 19 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/gemma-controller-harness';folder.mkdir(exist_ok=True)
files=list(sources)
for path,_ in fixtures:
    target=folder/path.name;shutil.copyfile(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=19,failures=0,
    scope='Exact App controller, protocol, store, catalog and HTTP source compiled on Windows; controller executed with mock Combine/store/runtime/transport and real isolated UserDefaults. No real file import security scope, UI rendering, Apple Combine, engine execution, URLSession, model download or iPhone lifecycle verified.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/gemma-controller-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
