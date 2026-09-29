#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""SSD 持久前缀缓存 · 多模态三场景测试（写阶段 / 命中阶段共用）

用法:
    python3 ssd_multimodal_3scenes.py --phase write   # 三个对话并行推进，落盘 SSD
    python3 ssd_multimodal_3scenes.py --phase hit     # 重启后并行重放三条关键请求

方案见: /mnt/nvme/LLM/0925/SSD缓存三场景测试方案.md
"""
import argparse, base64, json, os, sys, threading, time, urllib.request

BASE = "http://127.0.0.1:%d/v1/chat/completions" % int(os.environ.get("SSD_PORT", "8080"))
IMG_DIR = "/mnt/nvme/LLM/0925/测试"
HISTORY = "/mnt/nvme/LLM/0925/fastllm/build-ssd/mm-scenes-history.json"
MODEL = "Qwen3.8-27B-FP8"
MAX_TOKENS = 1024

def img_uri(name):
    with open(os.path.join(IMG_DIR, name), "rb") as f:
        return "data:image/png;base64," + base64.b64encode(f.read()).decode()

def chat(messages, tag):
    body = {"model": MODEL, "messages": messages,
            "max_tokens": MAX_TOKENS, "temperature": 0}
    req = urllib.request.Request(BASE, data=json.dumps(body).encode(),
                                headers={"Content-Type": "application/json"})
    t = time.time()
    resp = json.load(urllib.request.urlopen(req, timeout=3600))
    dt = time.time() - t
    usage = resp.get("usage", {})
    print("[%s] 耗时=%.1fs prompt=%s cached=%s completion=%s" % (
        tag, dt, usage.get("prompt_tokens"),
        usage.get("prompt_tokens_details", {}).get("cached_tokens"),
        usage.get("completion_tokens")), flush=True)
    return resp["choices"][0]["message"]["content"], dt

def build_scene1():
    """图片在首轮"""
    msgs = [{"role": "user", "content": [
        {"type": "image_url", "image_url": {"url": img_uri("1.png")}},
        {"type": "text", "text": "写一个贪吃蛇"}]}]
    out, _ = chat(msgs, "场景1-轮1(图在首轮)")
    msgs.append({"role": "assistant", "content": out})
    msgs.append({"role": "user", "content": "继续完善，加上计分功能和难度递增"})
    return msgs, "场景1-轮2"

def build_scene2():
    """前面纯文本，图在中轮"""
    msgs = [{"role": "user", "content": "用 Python 实现一个计算斐波那契数列的函数，并解释递归与迭代的区别"}]
    out, _ = chat(msgs, "场景2-轮1")
    msgs.append({"role": "assistant", "content": out})
    msgs.append({"role": "user", "content": "把它改成迭代版本，并说明时间复杂度"})
    out, _ = chat(msgs, "场景2-轮2")
    msgs.append({"role": "assistant", "content": out})
    msgs.append({"role": "user", "content": [
        {"type": "image_url", "image_url": {"url": img_uri("2.png")}},
        {"type": "text", "text": "写一个贪吃蛇"}]})
    return msgs, "场景2-轮3(图在中轮)"

def build_scene3():
    """前面是别的对话，最后一轮突然带图"""
    turns = ["解释一下 TCP 三次握手的过程",
             "那四次挥手的过程呢",
             "为什么握手是三次而挥手是四次",
             "TIME_WAIT 状态的作用是什么"]
    msgs = []
    for i, q in enumerate(turns, 1):
        msgs.append({"role": "user", "content": q})
        out, _ = chat(msgs, "场景3-轮%d" % i)
        msgs.append({"role": "assistant", "content": out})
    msgs.append({"role": "user", "content": [
        {"type": "image_url", "image_url": {"url": img_uri("3.png")}},
        {"type": "text", "text": "写一个贪吃蛇"}]})
    return msgs, "场景3-轮5(图在尾轮)"

def phase_write():
    results, errors = {}, {}
    def runner(name, fn):
        try:
            msgs, tag = fn()
            results[name] = msgs
            # 关键请求 = 构造好的最后一条（含图片），命中阶段原样重放
            out, dt = chat(msgs, tag)
            results[name + "_last"] = msgs
            print("[%s] 完成，耗时=%.1fs" % (tag, dt), flush=True)
        except Exception as e:  # noqa
            errors[name] = str(e)
            print("[%s] 失败: %s" % (name, e), flush=True)
    threads = [threading.Thread(target=runner, args=(n, f))
               for n, f in (("s1", build_scene1), ("s2", build_scene2), ("s3", build_scene3))]
    for t in threads: t.start()
    for t in threads: t.join()
    if results:
        with open(HISTORY, "w") as f:
            json.dump({k: v for k, v in results.items() if k.endswith("_last")}, f)
        print("已保存关键请求历史 -> %s" % HISTORY, flush=True)
    if errors:
        print("失败项: %s" % errors, flush=True); sys.exit(1)

def phase_hit():
    with open(HISTORY) as f:
        hist = json.load(f)
    errors = {}
    def runner(name):
        try:
            chat(hist[name], "命中-" + name)
        except Exception as e:  # noqa
            errors[name] = str(e); print("[命中-%s] 失败: %s" % (name, e), flush=True)
    threads = [threading.Thread(target=runner, args=(n,)) for n in sorted(hist)]
    for t in threads: t.start()
    for t in threads: t.join()
    if errors: sys.exit(1)

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--phase", choices=["write", "hit"], required=True)
    ap.add_argument("--history", default=HISTORY,
                    help="关键请求历史路径（默认旧路径；验收时必须指向 run-dir，禁止覆盖旧证据）")
    a = ap.parse_args()
    global HISTORY
    HISTORY = a.history
    (phase_write if a.phase == "write" else phase_hit)()
