from harness_copy import copy_if_changed
from pathlib import Path
import subprocess, shutil, hashlib, json
from datetime import datetime, timezone
runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
scratch=scope['scratch'];product=scope['product'];package=scratch/'Package.swift';original=package.read_bytes()
core_files=[p for p in sorted((product/'Sources').rglob('*.swift'))]
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core_files), 'Run Core tests to refresh exact scratch sources first'
source=product/'App/Services/PhotoResultSpeech.swift'
fixtures=[('photo-speech-avfoundation.swift','Sources/AVFoundation/AVFoundation.swift'),
          ('photo-speech-tests.swift','Tests/PhotoSpeechHarnessTests/Tests.swift')]
copies=[(source,scratch/'Sources/PhotoSpeechHarness/PhotoResultSpeech.swift')]+[(Path('work')/a,scratch/b) for a,b in fixtures]
for a,b in copies:
    b.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(a,b)
text=original.decode('utf-8').replace('    targets: [','    targets: [\n        .target(name: "AVFoundation"),\n        .target(name: "PhotoSpeechHarness", dependencies: ["TanosiCore", "AVFoundation"]),\n        .testTarget(name: "PhotoSpeechHarnessTests", dependencies: ["TanosiCore", "PhotoSpeechHarness", "AVFoundation"]),')
try:
    package.write_text(text,encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','PhotoSpeechHarnessTests',
             '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    result=subprocess.run(command,env=scope['env'],capture_output=True)
    log=(result.stdout+result.stderr).decode('utf-8',errors='replace');Path('work/photo-speech-harness.log').write_text(log,encoding='utf-8')
    print('\n'.join(x for x in log.splitlines() if 'error:' in x or 'warning:' in x and 'LNK4217' not in x or 'Executed' in x or 'Build complete' in x))
    if result.returncode: raise SystemExit(result.returncode)
    assert 'Executed 10 tests, with 0 failures' in log
    verification=product/'Verification/photo-speech-harness';verification.mkdir(exist_ok=True)
    files=[source,*core_files]
    for name,_ in fixtures:
        target=verification/name;copy_if_changed(Path('work')/name,target);files.append(target)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=10,failures=0,
        scope='Exact App PhotoResultSpeech executed with real Core PhotoSpeechSession and mock AVFoundation. Covers lifecycle and resource retirement only; not Apple SDK typechecking, acoustic output, Bluetooth routing or physical device verification.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
    (product/'Verification/photo-speech-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:
    package.write_bytes(original)
