#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""SSD 持久前缀缓存 · 独立完整性审计（只读，不经过程序本身）

用法:
    python3 ssd_audit_cache.py /mnt/nvme/ssd-prefix-cache-v3-xxx [/mnt/nvme/... ]

审计内容（全部独立复算，用于验证缓存目录是否被写坏）:
  ① refs → objects 是否有缺失引用
  ② 每个检查点的 state JSON 可解析，且其引用的对象都在 objects 表里
  ③ 逐对象：从容器文件按 (offset + payload_offset, bytes) 读回，重算 SHA256 必须等于 objects.hash
  ④ 逐记录：magic / CRC32 / physical / 整条记录摘要必须自洽
  ⑤ 未被 refs 引用的对象（可能是 metadata 表引用的计数记录，需人工确认非泄漏）

注意（踩过的坑）: 记录 magic 是 b'FLKV3L01'（不是猜的其它值）；猜错会导致"全部记录报错"的误判。
"""
import glob
import hashlib
import json
import os
import sqlite3
import struct
import sys
import zlib

RECORD_MAGIC = b"FLKV3L01"


def u64(data, offset=0):
    return struct.unpack_from("<Q", data, offset)[0]


def audit(root):
    d = os.path.join(root, "v3") if os.path.isdir(os.path.join(root, "v3")) else root
    db = os.path.join(d, "catalog.sqlite3")
    cdir = os.path.join(d, "containers")
    if not os.path.exists(db):
        print("  %s: 找不到 catalog.sqlite3，跳过" % root)
        return False
    con = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
    format_path = os.path.join(d, "FORMAT")
    format_text = open(format_path, "r", encoding="utf-8").read() if os.path.exists(format_path) else ""
    manifest_records = format_text == "fastllm-prefix-v3 packed-log-2\n"
    checkpoints = con.execute("SELECT key, state FROM checkpoints").fetchall()
    objects = con.execute(
        "SELECT hash, container, offset, payload_offset, bytes, physical FROM objects").fetchall()
    refs = con.execute("SELECT key, hash FROM refs").fetchall()
    obj_set = {o[0]: o for o in objects}

    missing_refs = sum(1 for _, h in refs if h not in obj_set)
    missing_state = 0
    for _, state in checkpoints:
        for item in json.loads(state):
            if item["sha256"] not in obj_set:
                missing_state += 1

    handles = {}
    bad_object = 0
    object_bytes = 0
    for h, container, offset, payload_offset, nbytes, _physical in objects:
        path = os.path.join(cdir, "container-%012d.data" % container)
        handle = handles.get(path) or handles.setdefault(path, open(path, "rb"))
        handle.seek(offset + payload_offset)
        data = handle.read(nbytes)
        object_bytes += nbytes
        if len(data) != nbytes or hashlib.sha256(data).hexdigest() != h:
            bad_object += 1

    records = sorted({(o[1], o[2], o[5]) for o in objects})
    bad_record = 0
    for container, offset, physical in records:
        handle = handles[os.path.join(cdir, "container-%012d.data" % container)]
        handle.seek(offset)
        record = handle.read(physical)
        if len(record) != physical or record[:8] != RECORD_MAGIC:
            bad_record += 1
            continue
        kind = u64(record, 8)
        nbytes = u64(record, 16)
        hash_text = record[32:96].decode()
        if u64(record, 96) != physical or u64(record, 104) != (zlib.crc32(record[:104]) & 0xffffffff):
            bad_record += 1
            continue
        if kind == 1 and manifest_records:
            count = u64(record, 128)
            manifest_bytes = 8 + count * 72
            digest_data = record[128:128 + manifest_bytes]
        else:
            digest_data = record[128:128 + nbytes]
        if hashlib.sha256(digest_data).hexdigest() != hash_text:
            bad_record += 1

    referenced = {h for _, h in refs}
    orphans = [o[0] for o in objects if o[0] not in referenced]

    ok = not missing_refs and not missing_state and not bad_object and not bad_record
    print("  %s: 检查点=%d 对象=%d 引用=%d 记录=%d 数据=%.1f MiB" % (
        os.path.basename(os.path.dirname(d)) or root, len(checkpoints), len(objects), len(refs),
        len(records), object_bytes / 1048576))
    print("     refs缺失=%d state引用缺失=%d 逐对象SHA256不符=%d 记录头/CRC/记录摘要不符=%d 未被refs引用=%d → %s" % (
        missing_refs, missing_state, bad_object, bad_record, len(orphans),
        "全部通过 ✓" if ok else "★有问题"))
    for h in orphans[:3]:
        print("       未被 refs 引用的对象（需确认是 metadata 计数记录）: %s… bytes=%d" % (h[:16], obj_set[h][4]))
    con.close()
    for handle in handles.values():
        handle.close()
    return ok


def main():
    roots = sys.argv[1:] or sorted(glob.glob("/mnt/nvme/ssd-prefix-cache-v3-*"))
    passed = failed = 0
    for root in roots:
        if audit(root):
            passed += 1
        else:
            failed += 1
    print("\n汇总: 通过 %d / 失败 %d" % (passed, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
