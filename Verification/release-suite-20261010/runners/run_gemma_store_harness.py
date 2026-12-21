from pathlib import Path
import subprocess,shutil,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/gemma-store-check').resolve();scratch.mkdir(exist_ok=True)
sources=[product/p for p in ['App/Services/GemmaModelStore.swift','App/Services/GemmaModelCatalog.swift','App/Platform/GemmaModelHTTPTransport.swift']]
copies=[(p,scratch/'Sources/GemmaStoreHarness'/p.name) for p in sources]
copies += [(Path('work/gemma-harness/FileVerifier.swift'),scratch/'Sources/GemmaStoreHarness/FileVerifier.swift'),
    (Path('work/gemma-store-harness/Tests.swift'),scratch/'Tests/GemmaStoreTests/Tests.swift')]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"GemmaStoreCheck",targets:[
.target(name:"GemmaStoreHarness"),.testTarget(name:"GemmaStoreTests",dependencies:["GemmaStoreHarness"])
])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/gemma-store-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 18 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/gemma-store-harness';folder.mkdir(exist_ok=True)
files=list(sources)
for path in [Path('work/gemma-store-harness/Tests.swift'),Path('work/gemma-harness/FileVerifier.swift')]:
    target=folder/path.name;shutil.copyfile(path,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=18,failures=0,
    scope='Exact App installer/catalog/HTTP source compiled on Windows. File I/O and response policy tested with tiny model fixtures, injected byte-comparison verifier and mock transport. No real model downloads, production SHA-256, Apple file protection, actual URLSession delegate execution or UI tested.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/gemma-store-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
