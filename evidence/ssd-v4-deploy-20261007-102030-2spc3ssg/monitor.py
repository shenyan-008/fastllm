import datetime,json,os,pathlib,subprocess,sys,time
run=pathlib.Path(sys.argv[1]); pid=int(sys.argv[2]); unit=sys.argv[3]
start=pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ",1)[1].split()[19]
def call(args):
 try:
  p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=8)
  return {"rc":p.returncode,"stdout":p.stdout.strip(),"stderr":p.stderr.strip()}
 except Exception as e: return {"error":str(e)}
while True:
 alive=False
 try: alive=pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ",1)[1].split()[19]==start
 except OSError: pass
 row={"time":datetime.datetime.now().astimezone().isoformat(),"pid":pid,"alive":alive,
      "unit":unit,"gpus":call(["/usr/bin/nvidia-smi","--query-gpu=index,memory.used,utilization.gpu","--format=csv,noheader,nounits"]),
      "compute_apps":call(["/usr/bin/nvidia-smi","--query-compute-apps=gpu_uuid,pid,used_memory","--format=csv,noheader"])}
 try: row["server_log_bytes"]=(run/"server.log").stat().st_size
 except OSError: pass
 with (run/"monitor.jsonl").open("a") as f: f.write(json.dumps(row,separators=(",",":"))+"\n")
 if not alive:
  with (run/"alerts.jsonl").open("a") as f: f.write(json.dumps({"time":row["time"],"event":"server_exited","pid":pid})+"\n")
  break
 time.sleep(2)
