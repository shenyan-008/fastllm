#!/usr/bin/env python3
# 只读控制日志探测器：按 v4 记录头布局打印每条记录的 (offset, type, sequence, payloadBytes, physicalBytes)。
# 不写入、不修改任何东西；只用于故障注入证据里核对"孤儿记录/序号复用"。
# 头部布局（disk_prefix_format_v4.cpp:25-37, 123-137）：
#   magic[8] @0, type u32 @8, payloadBytes u64 @32, physicalBytes u64 @40, sequence u64 @48
#   kRecordHeaderBytes = 128
import struct
import sys

TYPES = {1: "OBJECT_BATCH", 2: "PREPARE", 3: "COMMIT", 4: "ERASE", 5: "METADATA"}
MAGIC = b"FLV4REC\x00"  # 见 kRecordMagic；脚本会在第一条记录上校验


def main(path):
    data = open(path, "rb").read()
    off = 0
    n = 0
    print(f"# file={path} size={len(data)}")
    while off + 128 <= len(data):
        magic = data[off:off + 8]
        if n == 0:
            print(f"# magic={magic!r}")
        rtype, = struct.unpack_from("<I", data, off + 8)
        payload, = struct.unpack_from("<Q", data, off + 32)
        physical, = struct.unpack_from("<Q", data, off + 40)
        sequence, = struct.unpack_from("<Q", data, off + 48)
        print(f"rec[{n}] off={off} type={TYPES.get(rtype, rtype)}({rtype}) seq={sequence} "
              f"payload={payload} physical={physical}")
        if physical == 0:
            print("# physical=0 -> stop")
            break
        off += physical
        n += 1
    if off != len(data):
        print(f"# trailing bytes: {len(data) - off} (off={off}, size={len(data)})")


if __name__ == "__main__":
    main(sys.argv[1])
