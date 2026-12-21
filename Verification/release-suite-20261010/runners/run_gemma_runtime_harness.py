from pathlib import Path
import subprocess,shutil,json,hashlib
from datetime import datetime,timezone
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/gemma-runtime-check').resolve();scratch.mkdir(exist_ok=True)
shutil.copytree(product/'Sources/TanosiCore',scratch/'Sources/TanosiCore',dirs_exist_ok=True)
sources=[product/'App/Platform/GemmaPhotoRuntime.swift',product/'App/Services/GemmaModelCatalog.swift',product/'App/Services/GemmaModelManaging.swift']
copies=[(p,scratch/'Sources/GemmaRuntimeHarness'/p.name) for p in sources]
fixtures=[('LiteRTLM.swift','Sources/LiteRTLM/LiteRTLM.swift'),('FileVerifier.swift','Sources/GemmaRuntimeHarness/FileVerifier.swift'),('Tests.swift','Tests/GemmaRuntimeTests/Tests.swift')]
copies += [(Path('work/gemma-harness')/a,scratch/b) for a,b in fixtures]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"GemmaRuntimeCheck",targets:[
.target(name:"TanosiCore"),.target(name:"LiteRTLM"),
.target(name:"GemmaRuntimeHarness",dependencies:["TanosiCore","LiteRTLM"]),
.testTarget(name:"GemmaRuntimeTests",dependencies:["TanosiCore","LiteRTLM","GemmaRuntimeHarness"])
])
''',encoding='utf-8')
command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','GemmaRuntimeTests','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/gemma-runtime-harness.log')
with logpath.open('wb') as destination:
    for raw in process.stdout:
        destination.write(raw);destination.flush();line=raw.decode('utf-8',errors='replace').strip()
        if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
if result:raise SystemExit(result)
assert 'Executed 38 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
folder=product/'Verification/gemma-runtime-harness';folder.mkdir(exist_ok=True)
files=sources+[product/'Sources/TanosiCore/PhotoAnalysis.swift',product/'Sources/TanosiCore/VoiceMemoStore.swift',product/'Sources/TanosiCore/RollingConversationState.swift',product/'Sources/TanosiCore/ConversationMemory.swift']
for name,_ in fixtures:
    target=folder/name;shutil.copyfile(Path('work/gemma-harness')/name,target);files.append(target)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=38,failures=0,
    scope='Exact App GemmaPhotoRuntime and catalog with mock LiteRTLM and injected file verifier, isolated Windows Swift build. Tests lifecycle, GPU-to-CPU fallback, E4B/E2B routing, generation/output rejection and cancellation ownership. Seven rolling-state cases cover E2B-only admission, no foreground interference, scoped native cancellation, physical retirement, invalid output and the actual Core updater/runtime/store pipeline. Does NOT execute actual model files, CryptoKit verifier, C engine, Metal/CPU inference, Apple APIs, UI or native package integration.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
(product/'Verification/gemma-runtime-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
