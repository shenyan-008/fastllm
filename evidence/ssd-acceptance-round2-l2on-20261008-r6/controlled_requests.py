#!/usr/bin/env python3
"""第2轮控制样本：沿用现有服务，合并采集冷/热/miss与写盘证据；不修改产品或部署参数。"""
from pathlib import Path
import json,time,datetime,urllib.request,re,hashlib,sys,os
run=Path(__file__).resolve().parent
log=run/'server.log'
case=sys.argv[1] if len(sys.argv)>1 else 'initial'
pid=int((run/'server.pid').read_text())
os.kill(pid,0)
a=json.loads((run/'request-A.json').read_text());b=json.loads((run/'request-B.json').read_text())
cases={'initial':[('cold-A',a),('hot-A',a),('cold-B',b)],'after-restart':[('restored-A',a),('after-restore-hot-A',a)]}
if case not in cases:raise SystemExit('未知case')
results=[]
for name,body in cases[case]:
 start=time.time();before=log.stat().st_size
 record={'name':name,'service_pid':pid,'start_epoch':start,'server_log_offset_start':before,'native_generated_token_ids_available':False}
 print('开始',name,datetime.datetime.now().astimezone().isoformat(timespec='seconds'),flush=True)
 request=urllib.request.Request('http://127.0.0.1:8080/v1/chat/completions',data=json.dumps(body,ensure_ascii=False).encode(),headers={'Content-Type':'application/json'},method='POST')
 try:
  with urllib.request.urlopen(request,timeout=110) as response:payload=json.load(response);status=response.status
  record.update(status=status,response=payload)
 except Exception as error:record['error']=repr(error)
 record.update(end_epoch=time.time());record['elapsed_s']=record['end_epoch']-start
 record['server_log_offset_end']=log.stat().st_size
 with log.open('rb') as f:f.seek(before);delta=f.read().decode('utf-8','replace')
 record['cache_events']=[s for s in delta.splitlines() if re.search(r'CACHE-HIT:|CACHE-MISS:|spill restore:|request-restore-begin|spill stats:|CACHE-RESTORE-FAILED',s)]
 content=record.get('response',{}).get('choices',[{}])[0].get('message',{}).get('content')
 record['output_sha256']=hashlib.sha256((content or '').encode()).hexdigest()
 with (run/('response-'+name+'.json')).open('x') as f:json.dump(record,f,ensure_ascii=False,indent=2)
 results.append(record)
 print(json.dumps({'name':name,'status':record.get('status'),'seconds':round(record['elapsed_s'],3),'content':content,'usage':record.get('response',{}).get('usage'),'cache_events':record['cache_events'][-3:],'error':record.get('error')},ensure_ascii=False),flush=True)
 if record.get('status')!=200 or (content or '').strip()!='OK':raise SystemExit('请求失败或控制输出不符合预期，停止批次')
# 等待本次新产生的检查点真正持久化；不会反复发请求。
deadline=time.monotonic()+100
settled=False
while time.monotonic()<deadline:
 text=log.read_bytes().decode('utf-8','replace')
 enqueues=re.findall(r'enqueue: tokens=(\d+) checkpoint=yes',text)
 durables=re.findall(r'v4-durable: key=([a-f0-9]+)',text)
 if enqueues and len(durables)>=len(enqueues):settled=True;break
 if any(x in text for x in ['write_skipped','write_failed','spill failed','CACHE-RESTORE-FAILED']):break
 time.sleep(.5)
summary={'case':case,'recorded_at':datetime.datetime.now().astimezone().isoformat(timespec='seconds'),'service_pid':pid,'request_count':len(results),'outputs_text_equal':len({x['output_sha256'] for x in results})==1,'native_generated_token_ids_available':False,'durable_checkpoints':len(durables),'enqueued_checkpoints':len(enqueues),'durable_count_settled':settled,'test_scope':'控制样本；不能替代原配置性能基线与800K容量压力验收'}
with (run/('short-batch-'+case+'-result.json')).open('x') as f:json.dump(summary,f,ensure_ascii=False,indent=2)
print(json.dumps(summary,ensure_ascii=False),flush=True)
if not settled:raise SystemExit('持久化未完成，保留证据并停止后续步骤')
