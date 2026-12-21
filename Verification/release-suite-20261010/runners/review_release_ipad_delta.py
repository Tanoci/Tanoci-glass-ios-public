from pathlib import Path
from datetime import datetime, timezone
import difflib, hashlib, json, plistlib, zipfile
base=Path(__file__).resolve().parents[1];root=base/'outputs/TanosiIOS';v=root/'Verification'
dest=v/'release-ipad-review';dest.mkdir(exist_ok=True)
assert not (dest/'review.json').exists()
with zipfile.ZipFile(base/'outputs/TanosiIOS-20261010-play36-alignment-review-pending.zip') as z:
    name=next(n for n in z.namelist() if n.endswith('/App/Info.plist'))
    before=z.read(name)
after=(root/'App/Info.plist').read_bytes()
old_info=plistlib.loads(before);new_info=plistlib.loads(after)
orientations=new_info.pop('UISupportedInterfaceOrientations~ipad')
assert old_info==new_info and len(orientations)==4
(dest/'Info.plist.before.txt').write_bytes(before)
(dest/'Info.plist.diff').write_text(''.join(difflib.unified_diff(before.decode().splitlines(True),after.decode().splitlines(True),fromfile='before/App/Info.plist',tofile='after/App/Info.plist')),encoding='utf-8')
new_sha=hashlib.sha256(after).hexdigest();updated=[]
for p in v.glob('*.json'):
    value=json.loads(p.read_text(encoding='utf-8'))
    if not isinstance(value,dict):continue
    stale=[x for x in value.get('sourceFiles',[]) if x.get('path')=='App/Info.plist' and x.get('sha256')!=new_sha]
    if not stale:continue
    (dest/(p.name+'.before.json')).write_bytes(p.read_bytes())
    for row in stale:
        row.setdefault('preReleaseIPadSHA256',row['sha256']);row['sha256']=new_sha
    value['releaseIPadReview']='release-ipad-review/review.json'
    value['releaseIPadCaveat']='Only the iPad-specific four-orientation array was added. All existing Info.plist values and product Swift sources unchanged. Plist configuration checked; native layout/build unverified. Prior full record preserved.'
    p.write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n',encoding='utf-8');updated.append(p.name)
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),path='App/Info.plist',beforeSHA256=hashlib.sha256(before).hexdigest(),afterSHA256=new_sha,
    changedKey='UISupportedInterfaceOrientations~ipad',existingValuesUnchanged=True,updatedCurrentReferences=updated,
    nativeLayoutVerified=False,appleBuildRun=False,source='https://developer.apple.com/documentation/uikit/uiviewcontroller/supportedinterfaceorientations')
(dest/'review.json').write_text(json.dumps(record,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print(json.dumps({'changedKeys':1,'updatedCurrentReferences':len(updated),'nativeLayoutVerified':False}))
