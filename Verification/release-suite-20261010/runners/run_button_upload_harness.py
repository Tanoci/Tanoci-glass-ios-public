from pathlib import Path
from datetime import datetime,timezone
import subprocess,json,hashlib
from harness_copy import copy_if_changed
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0],'work/run_core_tests.py','exec'),scope,scope)
product=scope['product'];scratch=Path('work/button-upload-check').resolve();scratch.mkdir(exist_ok=True)
source=product/'App/Services/ConversationButtonUpload.swift';fixture=Path('work/button-upload-harness/Tests.swift')
copies=[(source,scratch/'Sources/ButtonUploadHarness/ConversationButtonUpload.swift'),(fixture,scratch/'Tests/ButtonUploadTests/Tests.swift')]
for a,b in copies:b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
(scratch/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"ButtonUploadCheck",targets:[.target(name:"ButtonUploadHarness"),.testTarget(name:"ButtonUploadTests",dependencies:["ButtonUploadHarness"])])
''')
cmd=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
process=subprocess.Popen(cmd,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
logpath=Path('work/button-upload-harness.log')
with logpath.open('wb') as out:
 for raw in process.stdout:
  out.write(raw);out.flush();line=raw.decode('utf-8',errors='replace').strip()
  if any(x in line for x in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
assert result==0 and 'Executed 14 tests, with 0 failures' in log
assert all(a.read_bytes()==b.read_bytes() for a,b in copies)
dest=product/'Verification/button-upload-harness/Tests.swift';dest.parent.mkdir(exist_ok=True);copy_if_changed(fixture,dest)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=14,failures=0,nativeRuntimeVerified=False,hardwareButtonConnected=False,liveWSSVerified=False,
 scope='Exact ConversationButtonUpload App source on Windows with controlled clock/sleep, preparation and send closures. Tests valid/invalid PCM, Android32767 clipped/truncated conversion,45-second bounds,3200byte/100ms pacing,ten silence frames,28s readiness boundary,notice ordering,duplicate/consumed guard,explicit reset,cancel/owner loss/failed and late native sends,owned buffer release. This is the completed-utterance upload component only; no SDK callback admission, decoder completion guarantee, main conversation wiring, native transport or hardware success is claimed.',
 sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in [source,dest]])
(product/'Verification/button-upload-harness.json').write_text(json.dumps(record,indent=2)+'\n')
