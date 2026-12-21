from harness_copy import copy_if_changed
from pathlib import Path
import subprocess, shutil, hashlib, json, time, uuid
from datetime import datetime, timezone

runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
scratch=scope['scratch']; product=scope['product']; package=scratch/'Package.swift'; original=package.read_bytes()
core_files=sorted((product/'Sources').rglob('*.swift'))
assert all(p.read_bytes()==(scratch/p.relative_to(product)).read_bytes() for p in core_files)
driver=Path('work/library-crash-driver.swift')
target=scratch/'Sources/LibraryCrashDriver/Driver.swift'; target.parent.mkdir(parents=True,exist_ok=True); copy_if_changed(driver,target)
text=original.decode('utf-8').replace('    targets: [','    targets: [\n        .executableTarget(name: "LibraryCrashDriver", dependencies: ["TanosiCore"]),')
try:
    package.write_text(text,encoding='utf-8')
    args=[str(scope['binpath']/'swift.exe'),'build','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--product','LibraryCrashDriver',
          '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    result=subprocess.run(args,env=scope['env'],capture_output=True)
    log=(result.stdout+result.stderr).decode('utf-8',errors='replace'); Path('work/library-crash-build.log').write_text(log,encoding='utf-8')
    print('\n'.join(x for x in log.splitlines() if 'error:' in x or 'Build complete' in x),flush=True)
    if result.returncode: raise SystemExit(result.returncode)
finally:
    package.write_bytes(original)
exe=scratch/'.build/x86_64-unknown-windows-msvc/debug/LibraryCrashDriver.exe'
runs=[]
for mode,expected in [('before-index',(0,0,0)),('after-index',(1,0,1)),('delete-after-index',(0,0,0)),('partial-migration',(2,2,4))]:
    root=Path('work/library-crash-runs').resolve()/str(uuid.uuid4()); root.mkdir(parents=True)
    process=subprocess.Popen([str(exe),mode,str(root)],env=scope['env'],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    try:
        deadline=time.monotonic()+20
        while not (root/'ready').exists() and process.poll() is None and time.monotonic()<deadline: time.sleep(.02)
        assert (root/'ready').read_text(encoding='utf-8')==mode and process.poll() is None, f'{mode}: child did not reach live boundary'
        intent=json.loads((root/'library/library-mutation-v1.json').read_text(encoding='utf-8'))
        assert intent['created'] or intent['removed']
        process.kill(); process.wait(timeout=5)
        recovery=subprocess.run([str(exe),'recover',str(root)],env=scope['env'],capture_output=True,timeout=20)
        assert recovery.returncode==0, recovery.stderr.decode('utf-8',errors='replace')
        report=json.loads(recovery.stdout)
        assert (report['photos'],report['records'],report['managedJPEGs'])==expected and not report['journalExists'], report
        runs.append(dict(boundary=mode,processKilled=True,gracefulCleanup=False,recovery=report,passed=True))
        print(mode+': process killed, separate process recovery passed',flush=True)
    finally:
        if process.poll() is None: process.kill(); process.wait(timeout=5)
verification=product/'Verification/library-crash-harness'; verification.mkdir(exist_ok=True)
saved=verification/driver.name; copy_if_changed(driver,saved)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),casesExecuted=len(runs),failures=0,runs=runs,
    scope='Exact Core LocalLibrary in a real Windows subprocess killed while its injected non-cryptographic digest adapter pauses at an observed write-ahead boundary; recovery runs in a separate subprocess. No product source rewriting. Not iOS process termination, protected storage, production CryptoKit, whole-machine power loss, or multi-process concurrent writers.',
    sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in [*core_files,saved]])
(product/'Verification/library-crash-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
