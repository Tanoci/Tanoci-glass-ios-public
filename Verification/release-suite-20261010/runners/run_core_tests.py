from harness_copy import copy_if_changed
"""Run exact product Core sources on Windows; cryptographic digest ports use test adapters."""
from pathlib import Path
import os, subprocess, shutil, hashlib, json, sys
sys.stdout.reconfigure(encoding='utf-8')

root=Path(__file__).resolve().parent
product=root.parent/'outputs/TanosiIOS'
scratch=root/'core-check'
portable=root/'swift-toolchain/portable'
sdk=portable/'Platforms/6.0.2/Windows.platform/Developer/SDKs/Windows.sdk'
binpath=portable/'Toolchains/6.0.2+Asserts/usr/bin'
runtime=portable/'Runtimes/6.0.2/usr/bin'
vcvars=Path('C:/Program Files/Microsoft Visual Studio/2022/Community/VC/Auxiliary/Build/vcvars64.bat')
bootstrap=root/'swift-toolchain/compiler-env.cmd'
bootstrap.write_text(f'@echo off\ncall "{vcvars}" 10.0.19041.0 >nul\nif errorlevel 1 exit /b 1\nset\n')
result=subprocess.run(['cmd.exe','/d','/c',str(bootstrap)],capture_output=True,text=True)
result.check_returncode()
env=os.environ.copy()
for line in result.stdout.splitlines():
    if '=' in line and not line.startswith('='):
        key,value=line.split('=',1); env[key]=value
env['Path']=str(binpath)+';'+str(runtime)+';'+env.get('Path',env.get('PATH',''))
env['SDKROOT']=str(sdk)
env['SWIFT_DETERMINISTIC_HASHING']='1'
env['CLANG_MODULE_CACHE_PATH']=str(scratch/'module-cache')
env['SWIFTPM_MODULECACHE_OVERRIDE']=str(scratch/'module-cache')
scratch.mkdir(exist_ok=True)
# Expose official Swift module maps virtually, without modifying the installed SDK.
includes=Path(env['UniversalCRTSdkDir'])/'Include'/env['UCRTVersion']
vcruntime=Path(env['VCToolsInstallDir'])/'include'
overlay=scratch/'windows-modules.json'
overlay.write_text(json.dumps({'version':0,'case-sensitive':False,'roots':[
    {'type':'file','name':str(destination),'external-contents':str(sdk/'usr/share'/source)}
    for destination,source in [(includes/'ucrt/module.modulemap','ucrt.modulemap'),
      (includes/'um/module.modulemap','winsdk.modulemap'),
      (vcruntime/'module.modulemap','vcruntime.modulemap'),
      (vcruntime/'vcruntime.apinotes','vcruntime.apinotes')]
]}))
assert not list((scratch/'.build').glob('*/debug/Modules/CryptoKit.swiftmodule')), 'Mock CryptoKit must stay isolated from the shared Core test build'
records=[]
for directory in ['Sources/TanosiCore','Tests/TanosiCoreTests']:
    target=scratch/directory; target.mkdir(parents=True,exist_ok=True)
    for source in (product/directory).glob('*.swift'):
        destination=target/source.name; copy_if_changed(source,destination)
        digest=hashlib.sha256(source.read_bytes()).hexdigest()
        assert hashlib.sha256(destination.read_bytes()).hexdigest()==digest
        records.append({'path':str(source.relative_to(product)).replace('\\','/'),'sha256':digest})
copy_if_changed(product/'Package.swift',scratch/'Package.swift')
(scratch/'source-manifest.json').write_text(json.dumps(records,indent=2))
for label,args in [('version',['--version']),('tests',['test','--package-path',str(scratch),'--cache-path',str(scratch/'cache'),'--jobs','2','-Xswiftc','-vfsoverlay','-Xswiftc',str(overlay),'-Xcc','-D_WINSOCKAPI_'])]:
    if len(sys.argv)>1 and label=='tests': args=sys.argv[1:]
    # Preserve progress immediately, including when a test awaits a callback that
    # never arrives. Merged pipes avoid losing diagnostics until process exit.
    process=subprocess.Popen([str(binpath/'swift.exe'),*args],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    with (scratch/f'{label}.log').open('wb') as log:
        for raw in process.stdout:
            log.write(raw); log.flush()
            line=raw.decode('utf-8',errors='replace').strip()
            if 'error:' in line or "Test Suite 'All tests'" in line or 'Build complete!' in line:
                print(line,flush=True)
    returncode=process.wait()
    output=(scratch/f'{label}.log').read_bytes().decode('utf-8',errors='replace')
    lines=[line for line in output.splitlines() if line.strip()]
    if returncode:
        lines=list(dict.fromkeys(line for line in lines if 'error:' in line or ('warning:' in line and 'LNK4217' not in line)))
    else:
        lines=[line for line in lines if 'LNK4217' not in line]
    print('\n'.join(lines)[-10000:])
    print(f'{label}: exit {returncode}',flush=True)
    if returncode: sys.exit(1)
if len(sys.argv)==1:
    subprocess.run([sys.executable,str(root/'record_core_verification.py')],check=True)
