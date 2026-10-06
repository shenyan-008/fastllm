#!/usr/bin/env python3
# 只读检查 v4 存储的 SQLite 投影，用来证明"检查点是否真的发布了"：
#   roots 表      = 已发布的检查点根（COMMIT 记录投影）→ Load(key) 走这条
#   checkpoints 表 = 检查点描述符投影（METADATA 记录投影）→ Checkpoints() 列表走这条
# 两者不一致 = "半发布/撕裂态"（能按 key 读到，但不在清单里）。
#
# 用法： shortwrite-dbcheck.py <catalog.sqlite3> <targetKeyHex>
# 只读打开（mode=ro），不写、不加锁持久化。
import sqlite3
import sys


def main(path, target):
    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        roots = con.execute("select key, live from roots").fetchall()
        cps = con.execute("select key from checkpoints").fetchall()
    finally:
        con.close()
    live = [k for k, l in roots if l]
    tr = 1 if target in live else 0
    tc = 1 if target in [k for (k,) in cps] else 0
    print(f"[dbcheck] roots_total={len(roots)} roots_live={len(live)} checkpoints={len(cps)} "
          f"target_root_live={tr} target_checkpoint={tc}")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("usage: shortwrite-dbcheck.py <catalog.sqlite3> <targetKeyHex>")
        raise SystemExit(64)
    main(sys.argv[1], sys.argv[2])
