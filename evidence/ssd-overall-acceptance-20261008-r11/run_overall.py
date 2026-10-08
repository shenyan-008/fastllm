#!/usr/bin/env python3
from pathlib import Path
import os,subprocess,json,time,datetime,sys,shlex
r=Path(__file__).resolve().parent;repo=r.parents[1]
settings=json.loads((r/'settings.json').read_text())
phases=[('baseline-seed','baseline_library',r/'baseline-cache','dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e'),('candidate-seed','candidate_library',r/'candidate-cache','33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467'),('candidate-restore','candidate_library',r/'candidate-cache','33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467'),('candidate-timeout','candidate_library',r/'candidate-cache','33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467'),('baseline-restore','baseline_library',r/'baseline-cache','dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e')]
status={'state':'RUNNING','started_at':datetime.datetime.now().astimezone().isoformat(timespec='seconds'),'runner_pid':os.getpid(),'phases':[]}
def save(): (r/'overall-progress.json').write_text(json.dumps(status,ensure_ascii=False,indent=2))
save()
for phase,kind,cache,want in phases:
 rd=r/phase;rd.mkdir(exist_ok=False)
 for name in ('tmp','cuda-cache','triton-cache','xdg-cache'): (rd/name).mkdir()
 env=os.environ.copy()
 for k in list(env):
  if k.startswith('FASTLLM_PREFIX_CACHE_') or k.startswith('SSD_'):env.pop(k,None)
 env.update(CUDA_VISIBLE_DEVICES='0,1,2,3,4',CUDA_DEVICE_ORDER='PCI_BUS_ID',PYTHONNOUSERSITE='1',PYTHONUNBUFFERED='1',PYTHONDONTWRITEBYTECODE='1',PYTHONPATH=settings['tool_path'],LD_LIBRARY_PATH='/usr/local/cuda-13.4/lib64',FASTLLM_ACTIVATE_NUMA='ON',FASTLLM_NUMA_THREADS='27',FASTLLM_DFLASH_DRAFT_DEVICE='4',FASTLLM_CUDA_DFLASH_TP_BACKBONE='force',FASTLLM_MULTIMODAL_PREFIX_CACHE='1',FASTLLM_CUDA_SERVING_WARMUP='1',FASTLLM_PREFIX_CACHE_SPILL_STATS='1',HF_HUB_OFFLINE='1',TRANSFORMERS_OFFLINE='1',TMPDIR=str(rd/'tmp'),CUDA_CACHE_PATH=str(rd/'cuda-cache'),TRITON_CACHE_DIR=str(rd/'triton-cache'),XDG_CACHE_HOME=str(rd/'xdg-cache'),ACCEPT_NATIVE_LIBRARY=settings[kind],ACCEPT_EXPECTED_SHA=want,ACCEPT_CACHE=str(cache))
 cmd=[settings['python'],'-B',str(r/'native_worker-v2.py'),str(rd)]
 with (rd/'server.log').open('xb') as out:
  proc=subprocess.Popen(cmd,cwd=repo,env=env,stdout=out,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,start_new_session=True)
 (rd/'worker.pid').write_text(str(proc.pid)+'\n')
 mc=['/home/sy/miniconda3/envs/fastllm6/bin/python','-B',str(r/'monitor_resources.py'),'--run-dir',str(rd),'--pid-file',str(rd/'worker.pid'),'--device','nvme0n1','--gpus','0,1,2,3,4','--interval','1','--max-seconds','1200']
 with (rd/'monitor.stdout.log').open('xb') as out:mon=subprocess.Popen(mc,cwd=repo,env=env,stdout=out,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,start_new_session=True)
 (rd/'monitor.pid').write_text(str(mon.pid)+'\n')
 row={'phase':phase,'state':'STARTING','worker_pid':proc.pid,'monitor_pid':mon.pid,'command':cmd,'monitor_command':mc,'deployment_argv':settings['model_argv'],'environment':{k:v for k,v in env.items() if k.startswith(('FASTLLM_','ACCEPT_','CUDA_','PYTHON')) or k in ('TMPDIR','XDG_CACHE_HOME','TRITON_CACHE_DIR','LD_LIBRARY_PATH')},'started_at':datetime.datetime.now().astimezone().isoformat(timespec='seconds'),'ready_seen':False}
 status['phases'].append(row);save()
 (rd/'launch.json').write_text(json.dumps(row,ensure_ascii=False,indent=2));(rd/'command.txt').write_text(shlex.join(cmd)+'\n'+shlex.join(mc)+'\n')
 print('阶段启动 '+phase+' PID='+str(proc.pid)+' 监控='+str(mon.pid),flush=True)
 deadline=time.monotonic()+420
 while proc.poll() is None and time.monotonic()<deadline:
  if not row['ready_seen'] and (rd/'ready.json').exists():
   row['ready_seen']=True;row['state']='REQUEST_TESTS';row['ready']=json.loads((rd/'ready.json').read_text());save();print('阶段就绪 '+phase+' KV='+str(row['ready']['kv_tokens']),flush=True)
  if mon.poll() is not None:
   proc.terminate();row['monitor_early_exit']=mon.returncode;break
  time.sleep(.5)
 if proc.poll() is None:
  proc.terminate()
  try:proc.wait(timeout=30)
  except subprocess.TimeoutExpired:row['shutdown_unfinished']=True
 row['exit_code']=proc.poll()
 if mon.poll() is None:mon.terminate()
 try:mon.wait(timeout=10)
 except subprocess.TimeoutExpired:row['monitor_shutdown_unfinished']=True
 row['finished_at']=datetime.datetime.now().astimezone().isoformat(timespec='seconds')
 row['state']='FINISHED' if proc.poll()==0 else 'FAILED'
 if (rd/'result.json').exists():
  x=json.loads((rd/'result.json').read_text());row['request_count']=len(x.get('requests',[]));row['native_state']=x.get('state');row['native_error']=x.get('error')
 (rd/'exit-status.json').write_text(json.dumps(row,ensure_ascii=False,indent=2));save();print('阶段结束 '+phase+' code='+str(row['exit_code'])+' requests='+str(row.get('request_count')),flush=True)
 if row['state']=='FAILED':
  status['state']='FAILED';status['failure_phase']=phase;save();sys.exit(1)
status['state']='DATA_COLLECTED';status['finished_at']=datetime.datetime.now().astimezone().isoformat(timespec='seconds');save()
print('全部阶段数据已采集；待逐项判定，不提前宣布通过',flush=True)
