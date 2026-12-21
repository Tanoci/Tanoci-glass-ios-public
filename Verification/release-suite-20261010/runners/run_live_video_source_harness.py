from pathlib import Path
import subprocess, shutil, hashlib, json
from datetime import datetime, timezone
runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
scratch=scope['scratch']; product=scope['product']
package=scratch/'Package.swift'; original=package.read_bytes()
copies=[(product/'App/Services/GlassesLiveVideoSource.swift',scratch/'Sources/LiveVideoSourceHarness/GlassesLiveVideoSource.swift'),
        (Path('work/live-video-source-stubs.swift'),scratch/'Sources/LiveVideoSourceHarness/Stubs.swift'),
        (Path('work/live-video-source-tests.swift'),scratch/'Tests/LiveVideoSourceTests/LiveVideoSourceTests.swift')]
for source,target in copies:
    target.parent.mkdir(parents=True,exist_ok=True); shutil.copyfile(source,target)
text=original.decode('utf-8').replace('    targets: [','    targets: [\n        .target(name: "LiveVideoSourceHarness", dependencies: ["TanosiCore"]),\n        .testTarget(name: "LiveVideoSourceTests", dependencies: ["TanosiCore", "LiveVideoSourceHarness"]),')
try:
    package.write_text(text,encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2',
             '--filter','LiveVideoSourceTests','-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    result=subprocess.run(command,env=scope['env'],capture_output=True)
    log=(result.stdout+result.stderr).decode('utf-8',errors='replace')
    Path('work/live-video-source-harness.log').write_text(log,encoding='utf-8')
    print('\n'.join(x for x in log.splitlines() if 'error:' in x or 'warning:' in x and 'LNK4217' not in x or 'Executed' in x or 'Build complete' in x))
    if result.returncode: raise SystemExit(result.returncode)
    assert 'Executed 6 tests, with 0 failures' in log
    assert all(a.read_bytes()==b.read_bytes() for a,b in copies), 'Inputs changed during tests'
    verification=product/'Verification/live-video-source-harness';verification.mkdir(exist_ok=True)
    for source,name in [(Path('work/live-video-source-stubs.swift'),'Stubs.swift'),(Path('work/live-video-source-tests.swift'),'Tests.swift')]:
        shutil.copyfile(source,verification/name)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=6,failures=0,
        scope='Exact App/Services/GlassesLiveVideoSource.swift compiled and executed on Windows against mock decoded-frame and owned RTSP connection ports; no actual VideoToolbox decode, pixel content or privacy rendering. NOT an Apple SDK typecheck, iOS app build, or device test.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in [product/'App/Services/GlassesLiveVideoSource.swift',verification/'Stubs.swift',verification/'Tests.swift']],
        coreSourceHashes='See windows-core-tests.json; same unmodified copied Core sources reused.')
    (product/'Verification/live-video-source-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:
    package.write_bytes(original)
