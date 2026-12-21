from pathlib import Path
import subprocess,shutil,hashlib,json
from datetime import datetime,timezone
runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
scratch=scope['scratch'];product=scope['product'];package=scratch/'Package.swift';original=package.read_bytes()
source=product/'App/Services/LiveBroadcastModel.swift'
core_files=[product/'Sources/TanosiCore'/name for name in ['LiveBroadcastPreflight.swift','LiveHFPAudio.swift','LiveFacePrivacy.swift','LiveStreamTarget.swift','AppFeatures.swift']]
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core_files)
fixtures=[('gallery-combine-stub.swift','Sources/Combine/Combine.swift'),
          ('live-broadcast-stubs.swift','Sources/LiveBroadcastHarness/Stubs.swift'),
          ('live-broadcast-tests.swift','Tests/LiveBroadcastModelTests/Tests.swift')]
copies=[(source,scratch/'Sources/LiveBroadcastHarness/LiveBroadcastModel.swift')]+[(Path('work')/a,scratch/b) for a,b in fixtures]
for a,b in copies:
    b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
extra='''
        .target(name: "Combine"),
        .target(name: "LiveBroadcastHarness", dependencies: ["TanosiCore", "Combine"]),
        .testTarget(name: "LiveBroadcastModelTests", dependencies: ["TanosiCore", "LiveBroadcastHarness"]),'''
try:
    package.write_text(original.decode('utf-8').replace('    targets: [','    targets: ['+extra),encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','LiveBroadcastModelTests',
             '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    logpath=Path('work/live-broadcast-harness.log')
    with logpath.open('wb') as destination:
        for raw in process.stdout:
            destination.write(raw);destination.flush()
            line=raw.decode('utf-8',errors='replace').strip()
            if any(token in line for token in ['error:','Fatal error','Executed','Build complete']): print(line,flush=True)
    result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
    if result: raise SystemExit(result)
    assert 'Executed 55 tests, with 0 failures' in log
    assert all(a.read_bytes()==b.read_bytes() for a,b in copies), 'Inputs changed during tests'
    verification=product/'Verification/live-broadcast-harness';verification.mkdir(exist_ok=True)
    files=[source,*core_files]
    for name,_ in fixtures:
        target=verification/name;shutil.copyfile(Path('work')/name,target);files.append(target)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=55,failures=0,
        scope='Exact App LiveBroadcastModel compiled/executed on Windows with mock video, HFP, RTMPS and Combine. Tests orchestration, first readiness/preflight, no synthetic success, generation cancellation, preview protection and retirement. No Apple SDK typecheck, native media, RTMPS connection, UI or background runtime verified.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
    (product/'Verification/live-broadcast-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:
    package.write_bytes(original)

