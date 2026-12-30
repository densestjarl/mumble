from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json, subprocess, sys

ROOT=Path('/home/agent/.cache/mumble-sync-evidence/2026-12-30')
SOURCE=Path('/tmp/mumble-sync-20261230')
FORK=Path('/home/agent/.cache/mumble-sync-build/2026-12-09')
MASTER=Path('/home/agent/.cache/mumble-upstream-ref/d559a302daa21c3ad8f33097c7ba38861a69cc68/build')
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
elif phase=='fork': interop=[x for x in interop if x[0]=='fork-positive']
elif phase=='official': interop=[x for x in interop if x[0]!='fork-positive']
elif phase=='stable': interop=[x for x in interop if x[0].startswith('stable-')]
elif phase=='master': interop=[x for x in interop if x[0].startswith('master-')]
elif phase=='database': interop=[]
with ThreadPoolExecutor(max_workers=2) as pool:
    results=dict(pool.map(run,interop))
if (ROOT/'interop-exits.json').exists(): results={**json.loads((ROOT/'interop-exits.json').read_text()),**results}
(ROOT/'interop-exits.json').write_text(json.dumps(results,indent=2)+'\n')

if phase in ['early','fork','late','stable','master']: raise SystemExit(0)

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
