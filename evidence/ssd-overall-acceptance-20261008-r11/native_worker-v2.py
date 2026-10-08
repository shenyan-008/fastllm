#!/usr/bin/env python3
"""整体证据 worker；原生取 token 方式复用 qwen35_ssd_final_matrix.py。"""
from pathlib import Path
import os,sys,json,time,datetime,ctypes,hashlib,subprocess,re,collections
rd=Path(sys.argv[1]).resolve(); root=rd.parent
settings=json.loads((root/'settings.json').read_text());phase=rd.name
library=Path(os.environ['ACCEPT_NATIVE_LIBRARY']).resolve()
expected=os.environ['ACCEPT_EXPECTED_SHA']
digest=hashlib.sha256()
with library.open('rb') as f:
 for chunk in iter(lambda:f.read(1048576),b''):digest.update(chunk)
observed=digest.hexdigest()
if observed!=expected:raise RuntimeError('library sha256 mismatch')
# 只在本证据子进程选库，不修改产品路径或任何 .so。
original_cdll=ctypes.CDLL
def choose_library(name,*args,**kwargs):
 if name and Path(str(name)).name=='libfastllm_tools.so':name=str(library)
 return original_cdll(name,*args,**kwargs)
ctypes.CDLL=choose_library
from ftllm import llm,util
ctypes.CDLL=original_cdll
if Path(llm.fastllm_lib._name).resolve()!=library:raise RuntimeError('wrong loaded library')
argv=list(settings['model_argv'])
def replace(k,v):argv[argv.index(k)+1]=str(v)
replace('--prefix_cache_dir',os.environ['ACCEPT_CACHE'])
replace('--prefix_cache_restore_timeout_ms',1 if phase=='candidate-timeout' else 100000)
from ftllm.cli import args_parser
args=args_parser().parse_args(['server']+argv)
(rd/'command.json').write_text(json.dumps({'python':sys.executable,'worker':str(Path(__file__).resolve()),'phase':phase,'argv':argv,'library':str(library),'library_sha256':observed},ensure_ascii=False,indent=2))
result={'phase':phase,'library_sha256':observed,'requests':[],'state':'STARTING','started_at':datetime.datetime.now().astimezone().isoformat(timespec='seconds')}
model=None
log=rd/'server.log'
def save(): (rd/'result.json').write_text(json.dumps(result,ensure_ascii=False,indent=2))
def infer(name,body):
 start=time.time();begin=log.stat().st_size
 first=None;cap=(ctypes.c_int*64)();tokens=[];stats=None
 handle=model.launch_stream_response(body['messages'],max_length=settings['max_output_tokens'],min_length=settings['max_output_tokens'],do_sample=False,temperature=1.,top_k=1,repeat_penalty=1.,enable_thinking=False)
 while True:
  if time.time()-start>140:
   llm.fastllm_lib.abort_response_llm_model(model.model,handle)
   raise RuntimeError('bounded request exceeded 140s')
  count=llm.fastllm_lib.fetch_response_tokens_batch_llm_model(model.model,handle,cap,64)
  if count<-1:raise RuntimeError('native error %d'%count)
  if count==-1:break
  if count==0:time.sleep(.001);continue
  if first is None:first=time.time()
  tokens.extend(int(cap[i]) for i in range(count));stats=model.get_response_statistics(handle) or stats
 end=time.time()
 if model.hf_tokenizer is not None:text=model.hf_tokenizer.decode(tokens)
 else:text=b''.join(model._decode_fastllm_token(t) for t in tokens).decode('utf-8',errors='replace')
 with log.open('rb') as f:f.seek(begin);delta=f.read().decode('utf-8','replace')
 row={'name':name,'start_epoch':start,'end_epoch':end,'seconds':end-start,'ttft_seconds':None if first is None else first-start,'token_ids':tokens,'statistics':stats,'text':text,'text_sha256':hashlib.sha256(text.encode()).hexdigest(),'server_log_offset_start':begin,'server_log_offset_end':log.stat().st_size,'cache_events':[s for s in delta.splitlines() if re.search(r'CACHE-HIT:|CACHE-MISS:|CACHE-RESTORE-FAILED|spill restore:|request-restore-begin|request-read-complete|restore-ready:',s)]}
 result['requests'].append(row);save()
 print('NATIVE_RESULT '+json.dumps({k:v for k,v in row.items() if k not in ('token_ids','text')},ensure_ascii=False),flush=True)
 return row
try:
 model=util.make_normal_llm_model(args);model.set_verbose(True)
 result.update(state='READY',ready_at=datetime.datetime.now().astimezone().isoformat(timespec='seconds'),kv_pool_tokens=model.get_kv_cache_token_limit(),effective_args=vars(args));save()
 (rd/'ready.json').write_text(json.dumps({'pid':os.getpid(),'ready_at':result['ready_at'],'kv_tokens':result['kv_pool_tokens'],'library_sha256':observed},indent=2))
 # Startup host prefetch must finish before selecting the intentionally unprimed prefix.
 deadline=time.monotonic()+12
 while time.monotonic()<deadline:
  if 'startup prefetch dispatched:' in log.read_text(errors='replace'):break
  time.sleep(.1)
 bodies={n:json.loads((root/f'body-{n}.json').read_text()) for n in 'ABCD'}
 if phase.endswith('seed'):
  infer('cold-A',bodies['A']);infer('hot-A',bodies['A'])
  for n in 'BCD':infer('cold-'+n,bodies[n])
 else:
  for n in 'ABCD':infer('restored-'+n,bodies[n])
  infer('restored-hot-A',bodies['A'])
 result['drain_ok']=model.wait_persistent_prefix_cache(100)
 if not result['drain_ok']:raise RuntimeError('writer drain failed')
 result['state']='REQUESTS_FINISHED';save()
 # CPU audit is after all requests/drain; it cannot contaminate measured latency.
 if phase=='candidate-restore':
  print('CPU_IDLE_WINDOW_BEGIN',flush=True);idle_start=time.time()
  ticks=os.sysconf('SC_CLK_TCK')
  def tasks():
   rows={}
   for p in Path('/proc/self/task').iterdir():
    try:
     fields=(p/'stat').read_text().split();rows[int(p.name)]={'ticks':int(fields[13])+int(fields[14]),'state':fields[2],'wchan':(p/'wchan').read_text().strip()}
    except (OSError,ValueError,IndexError):pass
   return rows
  a=tasks();time.sleep(3);b=tasks();elapsed=time.time()-idle_start
  cpu=sorted([{'tid':tid,'cpu_percent':(row['ticks']-a.get(tid,row)['ticks'])/ticks/elapsed*100,'state':row['state'],'wchan':row['wchan']} for tid,row in b.items()],key=lambda x:-x['cpu_percent'])
  (rd/'idle-thread-sample.json').write_text(json.dumps({'epoch_start':idle_start,'epoch_end':time.time(),'threads':cpu},indent=2))
  # cuda-gdb exists on this host. Allow only this child debugger via PR_SET_PTRACER.
  trigger=rd/'debugger.start'
  debugger=["/usr/local/cuda-13.4/bin/cuda-gdb","--batch","-nx","-ex","set pagination off","-ex","set print thread-events off","-ex","thread apply all bt 6","-ex","detach","-p",str(os.getpid())]
  gate='import pathlib,time,os,sys; p=pathlib.Path(sys.argv[1]);\nwhile not p.exists(): time.sleep(.01)\nos.execv(sys.argv[2],sys.argv[2:])'
  with (rd/'idle-thread-stacks.log.txt').open('x') as out:
   child=subprocess.Popen([sys.executable,'-B','-c',gate,str(trigger),*debugger],stdout=out,stderr=subprocess.STDOUT)
   libc=original_cdll(None);permit=libc.prctl(0x59616d61,ctypes.c_ulong(child.pid),0,0,0)
   (rd/'debugger-command.json').write_text(json.dumps({'argv':debugger,'ptrace_permission_return':permit,'debugger_pid':child.pid,'target_pid':os.getpid()},indent=2))
   trigger.write_text('go\n')
   try:rc=child.wait(timeout=40)
   except subprocess.TimeoutExpired:child.terminate();rc=child.wait(timeout=10)
   libc.prctl(0x59616d61,0,0,0,0)
  result['idle_debugger_exit_code']=rc
 result['state']='FINISHED';result['finished_at']=datetime.datetime.now().astimezone().isoformat(timespec='seconds');save()
 print('PHASE_FINISHED '+phase,flush=True)
except Exception as error:
 result['state']='FAILED';result['error']=repr(error);save();raise
finally:
 if model is not None:
  model.close_persistent_prefix_admission();model.release_memory()
 save()
