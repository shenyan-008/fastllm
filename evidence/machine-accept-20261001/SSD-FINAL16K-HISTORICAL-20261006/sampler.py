#!/usr/bin/env python3
# T1 采样器：0.5s 粒度，同一文件记录 (时间戳 | 服务进程 rchar/read_bytes | GPU5-9 util,mem)
import os, sys, time, subprocess

RUN = sys.argv[1]
PIDFILE = os.path.join(RUN, 'server.pid')
OUT = os.path.join(RUN, 'samples.log')
INTERVAL = 0.5


def iso(t):
    return time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(t)) + '.%03d' % int((t % 1) * 1000)


def gpu():
    try:
        out = subprocess.check_output(
            ['nvidia-smi', '--query-gpu=utilization.gpu,memory.used',
             '--format=csv,noheader', '-i', '5,6,7,8,9'],
            timeout=5, stderr=subprocess.DEVNULL).decode()
        return ' || '.join(l.strip() for l in out.strip().splitlines())
    except Exception as e:
        return 'GPU_ERR:%r' % (e,)


def io(pid):
    try:
        d = {}
        with open('/proc/%d/io' % pid) as f:
            for line in f:
                if ':' in line:
                    k, v = line.split(':', 1)
                    d[k.strip()] = v.strip()
        return d.get('rchar', 'NA'), d.get('read_bytes', 'NA')
    except Exception as e:
        return 'IO_ERR', 'IO_ERR'


with open(OUT, 'a', buffering=1) as o:
    o.write('# sampler_start %s pid=%d interval=%ss\n' % (iso(time.time()), os.getpid(), INTERVAL))
    nxt = time.time()
    while True:
        nxt += INTERVAL
        t = time.time()
        pid = None
        try:
            pid = int(open(PIDFILE).read().strip())
        except Exception:
            pid = None
        if pid:
            rc, rb = io(pid)
        else:
            rc, rb = 'NA', 'NA'
        o.write('%s | srv_pid=%s rchar=%s read_bytes=%s | %s\n' % (iso(t), pid, rc, rb, gpu()))
        dt = nxt - time.time()
        if dt > 0:
            time.sleep(dt)
        else:
            nxt = time.time()
