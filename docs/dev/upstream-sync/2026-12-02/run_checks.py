from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json, subprocess

ROOT=Path('/home/agent/.cache/mumble-sync-evidence/2026-12-02')
SOURCE=Path('/home/agent/.cache/mumble-sync-worktrees/2026-12-02')
FORK=Path('/home/agent/.cache/mumble-sync-build/2026-10-21')
MASTER=Path('/home/agent/.cache/mumble-upstream-ref/0d30a6da86c4b2ffd42db13bba62abbed0618ff6/build')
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
with ThreadPoolExecutor(max_workers=2) as pool:
    results=dict(pool.map(run,interop))
(ROOT/'interop-exits.json').write_text(json.dumps(results,indent=2)+'\n')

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
