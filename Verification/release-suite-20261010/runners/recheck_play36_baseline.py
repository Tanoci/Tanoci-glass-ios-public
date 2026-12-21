from pathlib import Path
from datetime import datetime, timezone
import hashlib, json, zipfile
base=Path(__file__).resolve().parents[1]
root=base/'outputs/TanosiIOS'
reference_path=root/'Verification/play36-baseline/reference.json'
reference=json.loads(reference_path.read_text(encoding='utf-8'))
digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
source=Path('E:/project/workspace')
snapshot=Path('C:/Users/alsgu/Documents/Codex/live54-build/workspace')
mismatches=[]
for name,folder in [('current',source),('releaseSnapshot',snapshot)]:
    for row in reference['inputs']:
        path=folder/row['path']
        sha=digest(path) if path.is_file() else None
        if sha!=row['releaseSHA256']:
            mismatches.append(dict(tree=name,path=row['path'],expected=row['releaseSHA256'],actual=sha))
archive=Path(reference['frozenArchive'])
with zipfile.ZipFile(archive) as z:
    for row in reference['inputs']:
        sha=hashlib.sha256(z.read(row['path'])).hexdigest()
        if sha!=row['releaseSHA256']:mismatches.append(dict(tree='frozenZip',path=row['path']))
result=dict(checkedAtUTC=datetime.now(timezone.utc).isoformat(),targetVersion=reference['version'],versionCode=reference['versionCode'],
    referenceSHA256=digest(reference_path),appInputs=len(reference['inputs']),treesCompared=['current','releaseSnapshot','frozenZip'],
    mismatches=mismatches,aabSHA256=digest(Path(reference['aabPath'])),frozenArchiveSHA256=digest(archive),
    androidBuildRerun=False,androidTestRerun=False,iOSParityVerified=False)
result['baselineIdentityPassed']=not mismatches and result['aabSHA256']==reference['aabSHA256'] and result['frozenArchiveSHA256']==reference['frozenArchiveSHA256']
(root/'Verification/play36-baseline-recheck.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print(json.dumps(result,ensure_ascii=False,indent=2))
assert result['baselineIdentityPassed']
