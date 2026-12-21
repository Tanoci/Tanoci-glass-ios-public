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
copies=[(product/'App/Features/Gallery/GlassesGalleryModel.swift',scratch/'Sources/GalleryIntegrationHarness/GlassesGalleryModel.swift'),
        (Path('work/gallery-integration-stubs.swift'),scratch/'Sources/GalleryIntegrationHarness/Stubs.swift'),
        (Path('work/gallery-combine-stub.swift'),scratch/'Sources/Combine/Combine.swift'),
        (Path('work/gallery-integration-tests.swift'),scratch/'Tests/GalleryIntegrationHarnessTests/Tests.swift')]
for source,target in copies:
    target.parent.mkdir(parents=True,exist_ok=True);copy_if_changed(source,target)
text=original.decode('utf-8').replace('    targets: [','    targets: [\n        .target(name: "Combine"),\n        .target(name: "GalleryIntegrationHarness", dependencies: ["TanosiCore", "Combine"]),\n        .testTarget(name: "GalleryIntegrationHarnessTests", dependencies: ["TanosiCore", "GalleryIntegrationHarness"]),')
try:
    package.write_text(text,encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','GalleryIntegrationHarnessTests',
             '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    result=subprocess.run(command,env=scope['env'],capture_output=True)
    log=(result.stdout+result.stderr).decode('utf-8',errors='replace')
    Path('work/gallery-integration-harness.log').write_text(log,encoding='utf-8')
    print('\n'.join(x for x in log.splitlines() if 'error:' in x or 'warning:' in x and 'LNK4217' not in x or 'Executed' in x or 'Build complete' in x))
    if result.returncode: raise SystemExit(result.returncode)
    assert 'Executed 18 tests, with 0 failures' in log
    verification=product/'Verification/gallery-integration-harness';verification.mkdir(exist_ok=True)
    files=[product/'App/Features/Gallery/GlassesGalleryModel.swift',*core_files]
    for source,name in [(Path('work/gallery-integration-stubs.swift'),'Stubs.swift'),(Path('work/gallery-integration-tests.swift'),'Tests.swift'),(Path('work/gallery-combine-stub.swift'),'Combine.swift')]:
        target=verification/name;copy_if_changed(source,target);files.append(target)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=18,failures=0,
        scope='Exact App gallery model executed with real portable capture store and mock Combine, SDK, HTTP, inspector and Photos. No Apple SDK, device, actual image decoding or Photos runtime validation.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
    (product/'Verification/gallery-integration-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:
    package.write_bytes(original)
