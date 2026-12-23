from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json, subprocess, sys

ROOT=Path('/home/agent/.cache/mumble-sync-evidence/2026-12-23')
SOURCE=Path('/home/agent/.cache/mumble-sync-worktrees/2026-12-23')
FORK=Path('/home/agent/.cache/mumble-sync-build/2026-12-09')
MASTER=Path('/home/agent/.cache/mumble-upstream-ref/d6a6f5e72b7f199d6d8ee5006c8163b58e97eaf6/build')
STABLE=Path('/home/agent/.cache/mumble-upstream-ref/dfbac8d3d9c967003e74b4ffc5610f7d45e8f666/build')

def run(item):
    label,command=item
    print('START '+label,flush=True)
    with (ROOT/(label+'.log')).open('w') as output:
        proc=subprocess.run(command,cwd=SOURCE,stdout=output,stderr=subprocess.STDOUT,timeout=360)
    print('FINISH '+label+' exit='+str(proc.returncode),flush=True)
    return label,proc.returncode

interop=[]
for label,client,server,flags in [
    ('stable-client',STABLE,FORK,['--fork-server']),
    ('stable-server',FORK,STABLE,['--fork-client','--legacy-server']),
    ('master-client',MASTER,FORK,['--fork-server']),
    ('master-server',FORK,MASTER,['--fork-client']),
    ('fork-positive',FORK,FORK,['--fork-client','--fork-server'])]:
    interop.append((label,['dbus-run-session','--','xvfb-run','-a','-s','-screen 0 1440x1000x24',
        '/usr/bin/python3','scripts/compatibility/run_interop.py','--client',str(client/'mumble'),
        '--server',str(server/'mumble-server'),'--output',str(ROOT/'interop'/label),'--seconds','125',*flags]))
phase=sys.argv[1] if len(sys.argv)>1 else 'all'
if phase=='early': interop=[x for x in interop if x[0] in ['stable-client','stable-server','fork-positive']]
elif phase=='late': interop=[x for x in interop if x[0].startswith('master-')]
with ThreadPoolExecutor(max_workers=2) as pool:
    results=dict(pool.map(run,interop))
if (ROOT/'interop-exits.json').exists(): results={**json.loads((ROOT/'interop-exits.json').read_text()),**results}
(ROOT/'interop-exits.json').write_text(json.dumps(results,indent=2)+'\n')

if phase=='early': raise SystemExit(0)

database=[]
for label,fixture,server,flags in [
    ('master-to-fork','master-server',FORK,[]),
    ('fork-to-master','master-client',MASTER,[]),
    ('stable-to-fork','stable-server',FORK,[]),
    ('fork-to-stable','stable-client',STABLE,['--legacy-server']),
    ('master-to-stable','master-server',STABLE,['--legacy-server'])]:
    database.append((label,['/usr/bin/python3','scripts/compatibility/check_database.py',str(ROOT/'interop'/fixture),
        '--server',str(server/'mumble-server'),'--output',str(ROOT/'database'/label),*flags]))
with ThreadPoolExecutor(max_workers=2) as pool:
    results=dict(pool.map(run,database))
(ROOT/'database-exits.json').write_text(json.dumps(results,indent=2)+'\n')
