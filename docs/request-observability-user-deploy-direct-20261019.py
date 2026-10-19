#!/usr/bin/env python3
"""Human-invoked latest build deployment; page cache is allowed by default.
Pass --direct-io only for an explicitly requested physical SSD development test.
No inference/test request, existing-process stop, retry, rollback or cache purge.
"""
from pathlib import Path
import argparse, datetime, hashlib, json, os, subprocess, sys, time
BUNDLE = Path(__file__).with_suffix('.json')
PACKAGE = json.loads(BUNDLE.read_text())
ROOT = Path(PACKAGE['project_root'])
BUILD = Path(PACKAGE['latest_build_dir'])
LIB = BUILD / 'tools/ftllm/libfastllm_tools.so'
EXPECTED = PACKAGE['library_sha256']
RUN = ROOT / 'logs' / ('b21-user-direct-' + datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S%fZ'))
def audit(action, phase='before', **fields):
    row = {'ts': datetime.datetime.now().astimezone().isoformat(), 'action': action,
           'phase': phase, 'cwd': str(ROOT), 'runtime_commit': PACKAGE['runtime_commit'],
           'library_sha256': EXPECTED, 'build_dir': str(BUILD), 'log_path': str(RUN),
           'gpu_mapping': '0,1,2,3,4; TP0-3/draft4', 'environment_overrides': PACKAGE['deployment_config']['environment_assignments'],
           'expected': 'Human-invoked deployment only; no inference, process stop, retry or rollback', **fields}
    with (ROOT/'logs/actions.jsonl').open('a') as f:
        f.write(json.dumps(row, ensure_ascii=False)+'\n'); f.flush(); os.fsync(f.fileno())
def command(label, argv):
    audit(label, command_argv=argv)
    p = subprocess.run(argv, cwd=ROOT, capture_output=True, text=True)
    audit(label, 'after', command_argv=argv, exit_code=p.returncode, stdout=p.stdout, stderr=p.stderr)
    if p.returncode: raise RuntimeError(label+' failed')
    return p

def processes():
    rows = {}
    for p in Path('/proc').iterdir():
        if not p.name.isdigit(): continue
        try:
            s=(p/'stat').read_text().rsplit(') ',1)[1].split()
            rows[int(p.name)]={'parent':int(s[1]),'state':s[0],'starttime':s[19],'args':(p/'cmdline').read_bytes().split(b'\0')}
        except (OSError, IndexError, ValueError): continue
    return rows

def digest(path):
    h=hashlib.sha256()
    with Path(path).open('rb') as f:
        for b in iter(lambda:f.read(1048576), b''): h.update(b)
    return h.hexdigest()

def select_io_mode(package, direct_io=False):
    # Never infer test mode from an inherited environment or a missing flag.
    selected=json.loads(json.dumps(package))
    flag='1' if direct_io else '0'
    selected['deployment_config']['environment_assignments']['FASTLLM_PREFIX_CACHE_DIRECT_IO']=flag
    selected['deployment_config']['io_mode']='direct' if direct_io else 'buffered'
    old=selected['files']['launch.sh']
    prefix='FASTLLM_PREFIX_CACHE_DIRECT_IO='
    lines=old.splitlines(keepends=True)
    matches=[i for i,line in enumerate(lines) if line.startswith(prefix)]
    if len(matches)!=1: raise RuntimeError('Exactly one explicit read-mode assignment is required')
    lines[matches[0]]=prefix+flag+' '+chr(92)+'\n'
    selected['files']['launch.sh']=''.join(lines)
    selected['file_sha256_template']['launch.sh']=hashlib.sha256(selected['files']['launch.sh'].encode()).hexdigest()
    return selected

def main():
    global PACKAGE, RUN
    parser=argparse.ArgumentParser(description='Deploy latest build with system page cache by default; no inference requests')
    parser.add_argument('--direct-io',action='store_true',help='Explicit development test: bypass Linux page cache with O_DIRECT')
    args=parser.parse_args()
    PACKAGE=select_io_mode(PACKAGE,args.direct_io)
    RUN=ROOT/'logs'/('b21-user-'+('direct-' if args.direct_io else 'cached-')+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S%fZ'))
    audit('human_latest_direct_deploy_preflight', command_argv=[sys.executable,'-B',str(Path(__file__).resolve())], library_path=str(LIB))
    if 'LISTEN' in command('human_check_port', ['ss','-ltnp','sport = :8080']).stdout:
        raise RuntimeError('Port 8080 is occupied. No existing process was stopped. Stop your existing service first.')
    if any(b'ftllm.cli' in p['args'] and b'server' in p['args'] and p['state']!='Z' for p in processes().values()):
        raise RuntimeError('A CLI server exists. No process was stopped.')
    gpu=command('human_check_gpu_handles',['nvidia-smi','--query-gpu=index,name,memory.used','--format=csv,noheader'])
    indices={line.split(',')[0].strip() for line in gpu.stdout.splitlines() if ',' in line}
    if gpu.stderr.strip() or not {str(i) for i in range(5)}.issubset(indices): raise RuntimeError('GPU0-4 are unavailable')
    apps=command('human_check_gpu_processes',['nvidia-smi','--query-compute-apps=pid,gpu_uuid,used_gpu_memory','--format=csv,noheader'])
    if apps.stdout.strip() or apps.stderr.strip(): raise RuntimeError('Existing GPU process or query error; no service started')
    if Path('/sys/bus/pci/devices/0000:00:02.0/current_link_width').read_text().strip()!='16': raise RuntimeError('GPU0-4 shared PCIe link is not x16')
    if digest(LIB)!=EXPECTED: raise RuntimeError('Latest build library SHA256 differs; no fallback to installed/old build')
    for name in ['cli.py','terminal_colorizer.py']:
        if not (BUILD/'tools/ftllm'/name).is_file(): raise RuntimeError('Latest package missing '+name)
    audit('human_prepare_deploy_logs', command_description='Create a fresh run, copied frozen templates, cache temporary directories under latest build, and exact config before launch')
    RUN.mkdir()
    for name,text in PACKAGE['files'].items():
        if hashlib.sha256(text.encode()).hexdigest()!=PACKAGE['file_sha256_template'][name]: raise RuntimeError('Template hash differs')
        (RUN/name).write_text(text.replace(PACKAGE['run_placeholder'],str(RUN)))
    for name in ['tmp','cuda-cache','triton-cache','xdg-cache']: (BUILD/name).mkdir(exist_ok=True)
    cfg=json.loads(json.dumps(PACKAGE['deployment_config']).replace(PACKAGE['run_placeholder'],str(RUN)))
    cfg['mapped_inode_expected']=LIB.stat().st_ino
    cfg['launch_script_contents']=(RUN/'launch.sh').read_text()
    cfg['script_sha256']=digest(RUN/'launch.sh'); cfg['monitor_sha256']=digest(RUN/'monitor.py')
    (RUN/'deployment-command.json').write_text(json.dumps(cfg,ensure_ascii=False,indent=2)+'\n')
    command('human_validate_launch_shell',['bash','-n',str(RUN/'launch.sh')])
    for name in ['raw.log','server.log']: (RUN/name).open('xb').close()
    (RUN/'predeploy-log-boundaries.json').write_text(json.dumps({str(RUN/'raw.log'):{'size':0,'inode':(RUN/'raw.log').stat().st_ino}}))
    argv=[sys.executable,'-B',str(RUN/'launch_supervisor.py')]
    audit('human_start_service_once',command_argv=argv,launcher_command=cfg['command'])
    (RUN/'LAUNCH-ATTEMPT.json').write_text(json.dumps({'time':datetime.datetime.now().astimezone().isoformat(),'maximum_starts':1,'command':argv}))
    with (RUN/'supervisor.log').open('xb') as out:
        supervisor=subprocess.Popen(argv,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=out,stderr=subprocess.STDOUT,start_new_session=True)
    server=None; deadline=time.monotonic()+30
    while time.monotonic()<deadline:
        if supervisor.poll() is not None or (RUN/'launcher-exit.json').exists(): raise RuntimeError('Launch exited; no retry')
        if (RUN/'launcher.pid').exists():
            launcher=int((RUN/'launcher.pid').read_text()); rows=processes(); owned={launcher}
            while True:
                children={pid for pid,p in rows.items() if p['parent'] in owned}-owned
                if not children: break
                owned.update(children)
            matches=[pid for pid in owned if pid in rows and b'ftllm.cli' in rows[pid]['args'] and b'server' in rows[pid]['args']]
            if len(matches)==1: server=matches[0]; break
            if len(matches)>1: raise RuntimeError('Multiple native children; no extra launch')
        time.sleep(.1)
    if server is None: raise RuntimeError('Native process was not identified; no extra launch')
    monitor_cmd=[str(server) if v=='<actualnativepid>' else v for v in cfg['monitor_command']]
    audit('human_start_monitor_once',command_argv=monitor_cmd,server_pid=server)
    with (RUN/'monitor.stdout.log').open('xb') as out:
        monitor=subprocess.Popen(monitor_cmd,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=out,stderr=subprocess.STDOUT,start_new_session=True)
    pids={'server_pid':server,'server_starttime':rows[server]['starttime'],'monitor_pid':monitor.pid,'supervisor_pid':supervisor.pid,'launcher_pid':launcher,'native_service_start_count':1,'agent_inference_requests':0,'user_deployment':True,'run_dir':str(RUN)}
    (RUN/'service-pids.json').write_text(json.dumps(pids,indent=2)+'\n')
    ready_cmd=[sys.executable,'-B',str(RUN/'readiness_once.py')]
    audit('human_start_ready_observer',command_argv=ready_cmd,allowed_http='GET /v1/models only; no generation')
    with (RUN/'readiness-watch.log').open('xb') as out:
        watcher=subprocess.Popen(ready_cmd,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=out,stderr=subprocess.STDOUT,start_new_session=True)
    print('Loading once; actual inference is user-only. Logs: '+str(RUN),flush=True)
    print('server_pid='+str(server)+' monitor_pid='+str(monitor.pid),flush=True)
    last_report=-30; started=time.monotonic()
    while time.monotonic()-started<900:
        if (RUN/'ready-loaded-service.json').exists():
            audit('human_deployment_ready','after',exit_code=0,server_pid=server,monitor_pid=monitor.pid,receipt=str(RUN/'ready-loaded-service.json'),actual_inference_requests_sent_by_entrypoint=0)
            print('READY: '+('O_DIRECT enabled for explicit development test' if args.direct_io else 'Buffered reads; Linux page cache allowed')+', latest library loaded, KV 818688; monitor active. Send your own request.',flush=True)
            print('Evidence: '+str(RUN/'ready-loaded-service.json'),flush=True); return
        if (RUN/'readiness-failure.json').exists() or (RUN/'launcher-exit.json').exists(): raise RuntimeError('Startup failed. No restart, rollback, or inference attempted. See '+str(RUN))
        elapsed=time.monotonic()-started
        if elapsed-last_report>=30: print('Loading: '+str(int(elapsed))+' s; no inference request sent',flush=True);last_report=elapsed
        time.sleep(1)
    raise RuntimeError('Startup readiness timeout; no restart or rollback')
if __name__=='__main__':
    try: main()
    except BaseException as exc:
        audit('human_direct_deployment_failed','after',exit_code=1,reason=repr(exc),automatic_retry=False,automatic_rollback=False,actual_inference_requests_sent_by_entrypoint=0)
        print(str(exc),file=sys.stderr,flush=True); sys.exit(1)
