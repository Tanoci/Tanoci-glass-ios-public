from pathlib import Path
import subprocess,shutil,hashlib,json
from datetime import datetime,timezone
runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
scratch=scope['scratch'];product=scope['product'];package=scratch/'Package.swift';original=package.read_bytes()
source=product/'App/Platform/LiveRTMPSPublisher.swift'
core_files=[product/'Sources/TanosiCore'/name for name in ['LiveHFPAudio.swift','LiveFacePrivacy.swift','LiveStreamTarget.swift','AppFeatures.swift']]
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core_files)
modules={'CoreGraphics':[],'CoreVideo':[],'CoreMedia':['CoreVideo'],'VideoToolbox':[],'AVFoundation':[],
         'Logboard':[],'HaishinKit':[],'RTMPHaishinKit':['HaishinKit','CoreMedia','AVFoundation']}
fixtures=[(Path('work/rtmps-harness')/(name+'.swift'),scratch/'Sources'/name/(name+'.swift')) for name in modules]
fixtures += [(Path('work/rtmps-harness/AppFixtures.swift'),scratch/'Sources/RTMPSPublisherHarness/AppFixtures.swift'),
             (Path('work/rtmps-harness/Tests.swift'),scratch/'Tests/RTMPSPublisherTests/Tests.swift')]
copies=[(source,scratch/'Sources/RTMPSPublisherHarness/LiveRTMPSPublisher.swift'),*fixtures]
for a,b in copies:
    b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
extra=''.join('\n        .target(name: '+json.dumps(name)+', dependencies: '+json.dumps(deps)+'),' for name,deps in modules.items())
extra+='\n        .target(name: "RTMPSPublisherHarness", dependencies: '+json.dumps(['TanosiCore',*modules])+'),'
extra+='\n        .testTarget(name: "RTMPSPublisherTests", dependencies: '+json.dumps(['TanosiCore','RTMPSPublisherHarness',*modules])+'),'
try:
    package.write_text(original.decode('utf-8').replace('    targets: [','    targets: ['+extra),encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','RTMPSPublisherTests',
             '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    process=subprocess.Popen(command,env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    logpath=Path('work/rtmps-harness.log')
    with logpath.open('wb') as destination:
        for raw in process.stdout:
            destination.write(raw);destination.flush()
            line=raw.decode('utf-8',errors='replace').strip()
            if any(token in line for token in ['error:','Fatal error','Executed','Build complete']):print(line,flush=True)
    result=process.wait();log=logpath.read_text(encoding='utf-8',errors='replace')
    if result:raise SystemExit(result)
    assert 'Executed 28 tests, with 0 failures' in log
    assert all(a.read_bytes()==b.read_bytes() for a,b in copies),'Inputs changed during tests'
    verification=product/'Verification/rtmps-harness';verification.mkdir(exist_ok=True)
    files=[source,*core_files]
    for source_fixture,_ in fixtures:
        target=verification/source_fixture.name;shutil.copyfile(source_fixture,target);files.append(target)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=28,failures=0,
        scope='Exact App LiveRTMPSPublisher compiled and executed against mock HaishinKit/RTMPHaishinKit, AVFoundation, CoreMedia, CoreVideo, CoreGraphics, Logboard and pixel materialization. Tests handshake deadline, cancellation/retirement, ACK, PCM/timestamps, black frame selection, pressure/errors. No Apple SDK typecheck, real network, encoder, pixels, or server delivery verified.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
    (product/'Verification/rtmps-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:
    package.write_bytes(original)
