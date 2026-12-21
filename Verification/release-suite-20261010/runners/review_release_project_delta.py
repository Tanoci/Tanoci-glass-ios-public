"""Record the two non-Swift project edits without changing historical Android hashes."""
from pathlib import Path
from datetime import datetime, timezone
import difflib, hashlib, json, zipfile
base=Path(__file__).resolve().parents[1]
root=base/'outputs/TanosiIOS';verification=root/'Verification'
dest=verification/'release-preparation-review';dest.mkdir(exist_ok=True)
record_path=dest/'review.json'
assert not record_path.exists(), 'One-shot review already saved'
digest=lambda b:hashlib.sha256(b).hexdigest()
changed=['Scripts/generate_project.py','Tanosi.xcodeproj/project.pbxproj']
with zipfile.ZipFile(base/'outputs/TanosiIOS-20261010-play36-alignment-review-pending.zip') as old:
    names=old.namelist()
    diffs=[];records=[]
    for rel in changed:
        matches=[n for n in names if n.endswith('/'+rel)]
        assert len(matches)==1
        before=old.read(matches[0]);after=(root/rel).read_bytes()
        (dest/(Path(rel).name+'.before.txt')).write_bytes(before)
        records.append(dict(path=rel,beforeSHA256=digest(before),afterSHA256=digest(after)))
        diffs.append(''.join(difflib.unified_diff(before.decode('utf-8').splitlines(True),after.decode('utf-8').splitlines(True),fromfile='before/'+rel,tofile='after/'+rel)))
    # This release preparation does not change any product Swift source.
    for n in names:
        for directory in ['App','Sources','Tests','ClockShared','ClockWidget']:
            needle='/'+directory+'/'
            if needle in n and n.endswith('.swift'):
                relative=directory+'/'+n.split(needle,1)[1]
                assert old.read(n)==(root/relative).read_bytes(), relative
(dest/'project-resources.diff').write_text(''.join(diffs),encoding='utf-8')
updates=[]
for path in verification.glob('*.json'):
    value=json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(value,dict):continue
    changes=[]
    for row in value.get('sourceFiles',[]):
        rel=row.get('path')
        if rel not in changed or row.get('sha256')==digest((root/rel).read_bytes()):continue
        changes.append(dict(path=rel,previousSHA256=row['sha256'],reviewedSHA256=digest((root/rel).read_bytes())))
    if not changes:continue
    # Retain the original document, not just one digest, before updating its
    # current source-review references. Executed test results are not relabelled.
    (dest/(path.name+'.before.json')).write_bytes(path.read_bytes())
    for row in value['sourceFiles']:
        if row.get('path') not in changed:continue
        new=digest((root/row['path']).read_bytes())
        if row.get('sha256')==new:continue
        row.setdefault('preReleasePreparationSHA256',row['sha256'])
        row['sha256']=new
    value['releasePreparationReview']='release-preparation-review/review.json'
    value['releasePreparationCaveat']='Only generator/project resource registration changed: first-party PrivacyInfo.xcprivacy in both app targets. Product Swift sources unchanged. Current project structure and resource inclusion checked; no Apple build or native execution claimed. Historical tests/counts and all original Android reference hashes preserved. Original full record saved in release-preparation-review.'
    path.write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    updates.append(dict(record=path.name,changes=changes))
record=dict(recordedAtUTC=datetime.now(timezone.utc).isoformat(),changedFiles=records,updatedCurrentReviewRecords=updates,
    productSwiftUnchangedFromPreviousCheckpoint=True,privacyResourceIncludedInBothAppTargets=True,
    configurationTests='release-preparation-checks.json',appleBuildRun=False,
    note='Prior full reference documents retained. No historical Android digest, test count, or native verification flag changed.')
record_path.write_text(json.dumps(record,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print(json.dumps({'reviewedFiles':len(records),'updatedCurrentReviewRecords':len(updates),'nativeBuild':False}))
