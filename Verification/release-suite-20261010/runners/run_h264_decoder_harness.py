from pathlib import Path
import subprocess, shutil, hashlib, json
from datetime import datetime, timezone
runner=Path('work/run_core_tests.py').read_text(encoding='utf-8').split('records=[]')[0]
scope={'__file__':str(Path('work/run_core_tests.py').resolve())}
exec(compile(runner,'work/run_core_tests.py','exec'),scope,scope)
scratch=scope['scratch'];product=scope['product'];package=scratch/'Package.swift';original=package.read_bytes()
source=product/'App/Platform/GlassesH264Decoder.swift'
fixtures=[('h264-corevideo-stub.swift','Sources/CoreVideo/CoreVideo.swift'),
          ('h264-coremedia-stub.swift','Sources/CoreMedia/CoreMedia.swift'),
          ('h264-videotoolbox-stub.swift','Sources/VideoToolbox/VideoToolbox.swift'),
          ('h264-decoder-tests.swift','Tests/H264DecoderTests/Tests.swift')]
copies=[(source,scratch/'Sources/H264DecoderHarness/GlassesH264Decoder.swift')]+[(Path('work')/a,scratch/b) for a,b in fixtures]
for a,b in copies:
    b.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(a,b)
extra='''
        .target(name: "CoreVideo"),
        .target(name: "CoreMedia"),
        .target(name: "VideoToolbox", dependencies: ["CoreVideo", "CoreMedia"]),
        .target(name: "H264DecoderHarness", dependencies: ["TanosiCore", "VideoToolbox", "CoreMedia", "CoreVideo"]),
        .testTarget(name: "H264DecoderTests", dependencies: ["TanosiCore", "H264DecoderHarness", "VideoToolbox"]),'''
try:
    package.write_text(original.decode('utf-8').replace('    targets: [','    targets: ['+extra),encoding='utf-8')
    command=[str(scope['binpath']/'swift.exe'),'test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','--filter','H264DecoderTests',
             '-Xswiftc','-vfsoverlay','-Xswiftc',str(scope['overlay']),'-Xcc','-D_WINSOCKAPI_']
    result=subprocess.run(command,env=scope['env'],capture_output=True)
    log=(result.stdout+result.stderr).decode('utf-8',errors='replace');Path('work/h264-decoder-harness.log').write_text(log,encoding='utf-8')
    print('\n'.join(x for x in log.splitlines() if 'error:' in x or 'warning:' in x and 'LNK4217' not in x or 'Executed' in x or 'Build complete' in x))
    if result.returncode: raise SystemExit(result.returncode)
    assert 'Executed 10 tests, with 0 failures' in log
    assert all(a.read_bytes()==b.read_bytes() for a,b in copies), 'Inputs changed during tests'
    verification=product/'Verification/h264-decoder-harness';verification.mkdir(exist_ok=True)
    files=[source]
    for name,_ in fixtures:
        target=verification/name;shutil.copyfile(Path('work')/name,target);files.append(target)
    record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),testsExecuted=10,failures=0,
        scope='Exact App GlassesH264Decoder executed against mock CoreMedia/CoreVideo/VideoToolbox. Tests ownership, bounded queue, format transitions and callback handling. Mock parameter bytes are NOT a decodable H.264 stream. No Apple SDK typecheck, real codec, pixel content, hardware decode or rendering verified.',
        sourceFiles=[dict(path=p.relative_to(product).as_posix(),sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in files])
    (product/'Verification/h264-decoder-harness.json').write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
finally:
    package.write_bytes(original)
