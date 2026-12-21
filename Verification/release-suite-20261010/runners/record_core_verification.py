from pathlib import Path
from datetime import datetime, timezone
import hashlib, json, re

base=Path(__file__).resolve().parents[1]
scratch=base/'work/core-check'; product=base/'outputs/TanosiIOS'
log=(scratch/'tests.log').read_text(encoding='utf-8')
lines=[line for line in log.splitlines() if line.strip()]
counts=re.findall(r'Executed (\d+) tests, with (\d+) failures',log)
assert counts and int(counts[-1][1])==0 and "Test Suite 'All tests' passed" in log
manifest=json.loads((scratch/'source-manifest.json').read_text())
for row in manifest:
    assert hashlib.sha256((product/row['path']).read_bytes()).hexdigest()==row['sha256'], row['path']
suite_lines=[line for line in lines if not line.startswith('lld-link: warning:')]
verification=product/'Verification'
(verification/'windows-core-tests.txt').write_text('\n'.join(suite_lines)+'\n',encoding='utf-8')
record={
    'recordedAtUTC':datetime.now(timezone.utc).isoformat(),
    'compiler':'Swift 6.0.2 (swift-6.0.2-RELEASE)',
    'target':'x86_64-unknown-windows-msvc',
    'languageMode':'Swift 5 (original swift-tools-version 5.9 manifest)',
    'windowsSDK':'10.0.19041.0','msvc':'14.44.35207',
    'testsExecuted':int(counts[-1][0]),'failures':0,'passed':True,
    'scope':'Exact product Core and XCTest sources listed below. LocalLibrary file/index operations execute with an injected non-cryptographic digest test adapter on Windows; Apple tests use CryptoKit. PersonalMemoStore uses an explicit non-cryptographic codec double in PersonalMemoTests on every platform. Production SHA-256, AES-GCM, Keychain, iOS file protection and App runtime are not verified by this run. PublicSourceHTTPResponse uses the full CoreFoundation IANA charset mapping on Apple; that branch and successful EUC-KR decode are not executed on Windows. The Windows branch rejects unsupported EUC-KR instead of treating its bytes as UTF8 evidence.',
    'excluded':[],
    'setup':'Apple-signed Swift distribution extracted locally without MSI installation; official module maps exposed through task-local VFS overlay; -Xcc -D_WINSOCKAPI_ avoids Windows SDK WinSock1/2 collision; no product source rewrites; digest test adapter is explicit in LibraryTestSupport.swift.',
    'linkWarnings':{'LNK4217':log.count('[LNK4217]')},
    'appBuildVerified':False,'rawLogSHA256':hashlib.sha256((scratch/'tests.log').read_bytes()).hexdigest(),
    'sourceFiles':manifest,
    'packageManifestSHA256':hashlib.sha256((scratch/'Package.swift').read_bytes()).hexdigest()
}
assert (scratch/'Package.swift').read_bytes()==(product/'Package.swift').read_bytes()
(verification/'windows-core-tests.json').write_text(json.dumps(record,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print({'executed':record['testsExecuted'],'failures':record['failures'],'sourceFilesHashMatched':len(manifest)})
