"""Serial comprehensive local regression; no live provider calls or app upload."""
from pathlib import Path
from datetime import datetime, timezone
import hashlib, json, re, subprocess, sys, time

base = Path(__file__).resolve().parents[1]
product = base/'outputs/TanosiIOS'
out = base/'work/release-verification-20261010'
out.mkdir(exist_ok=True)
digest = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
sources = [p for folder in ['App','Sources','Tests','ClockShared','ClockWidget'] for p in (product/folder).rglob('*.swift')]
before = {p.relative_to(product).as_posix(): digest(p) for p in sources}
scripts = sorted(p for p in (base/'work').glob('run_*harness.py'))
scripts += [base/'work/run_background_notification_bridge.py', base/'work/run_core_tests.py']
record = {'startedAtUTC': datetime.now(timezone.utc).isoformat(), 'scope': 'Windows Core and actual-source platform mocks; NOT iOS E2E, live network, device or rendering.', 'results': [], 'sourceSHA256': before}
def save(): (out/'results.json').write_text(json.dumps(record, ensure_ascii=False, indent=2)+'\n', encoding='utf-8')
save()
for i, script in enumerate(scripts):
    print(f'[{i+1}/{len(scripts)}] START {script.name}', flush=True)
    start = time.monotonic()
    logpath = out/(script.stem+'.log')
    with logpath.open('wb') as log:
        run = subprocess.run([sys.executable, str(script)], cwd=base, stdout=log, stderr=subprocess.STDOUT)
    log = logpath.read_text(encoding='utf-8', errors='replace')
    counts = re.findall(r'Executed (\d+) tests, with (\d+) failures', log)
    row = dict(script=script.name, scriptSHA256=digest(script), exitCode=run.returncode,
               seconds=round(time.monotonic()-start,3), log=logpath.name, logSHA256=digest(logpath))
    if counts: row.update(reportedTests=int(counts[-1][0]), reportedFailures=int(counts[-1][1]))
    if run.returncode: row['lastOutput'] = log[-4000:]
    record['results'].append(row); save()
    print(f'[{i+1}/{len(scripts)}] END {script.name}: exit={run.returncode}, seconds={row["seconds"]}', flush=True)
record['sourceUnchanged'] = all((product/path).is_file() and digest(product/path)==sha for path,sha in before.items())
record['finishedAtUTC'] = datetime.now(timezone.utc).isoformat()
record['allPassed'] = record['sourceUnchanged'] and all(x['exitCode']==0 for x in record['results'])
save()
print(json.dumps({'runs':len(scripts),'failed':[x['script'] for x in record['results'] if x['exitCode']], 'sourceUnchanged':record['sourceUnchanged']}), flush=True)
sys.exit(0 if record['allPassed'] else 1)
