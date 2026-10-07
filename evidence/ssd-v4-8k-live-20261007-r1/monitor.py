import datetime,json,os,pathlib,subprocess,sys,time
run=pathlib.Path(sys.argv[1]); pid=int(sys.argv[2]); unit=sys.argv[3]
while True:
    alive=pathlib.Path(f'/proc/{pid}').exists()
    def call(args):
        try:
            p=subprocess.run(args,text=True,capture_output=True,timeout=8)
            return {'rc':p.returncode,'stdout':p.stdout.strip(),'stderr':p.stderr.strip()}
        except Exception as e: return {'error':str(e)}
    row={'time':datetime.datetime.now().astimezone().isoformat(),'pid':pid,'alive':alive,'unit':unit,
         'gpus':call(['/usr/bin/nvidia-smi','--query-gpu=index,memory.used,memory.total,utilization.gpu','--format=csv,noheader,nounits']),
         'apps':call(['/usr/bin/nvidia-smi','--query-compute-apps=pid,used_memory','--format=csv,noheader'])}
    try: row['server_log_bytes']=(run/'server.log').stat().st_size
    except OSError: pass
    with (run/'monitor.jsonl').open('a') as f: f.write(json.dumps(row,separators=(',',':'))+'\n')
    if not alive: break
    time.sleep(2)
