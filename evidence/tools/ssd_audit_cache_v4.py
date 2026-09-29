#!/usr/bin/env python3
"""v4 控制日志的独立审计（不调用任何产品代码）。

按 SSD_CACHE_REWRITE_PLAN.md §17.4：独立解码器必须验证全部记录类型、全对象内容
SHA、清单摘要、prepare/commit 绑定、sequence 单调、root 可达图。本脚本只依赖
标准库（struct/zlib/hashlib），逐字节解析 <cache>/v4/control.log。

用法：python3 ssd_audit_cache_v4.py <缓存目录> [<缓存目录>...]
退出码 0 = 全部通过；非 0 = 有违反（打印明细）。
"""
import hashlib
import json
import struct
import sys
import zlib
from pathlib import Path

MAGIC = b'FLKV4R01'
HEADER = 128
ALIGN = 4096
MAX_PAYLOAD = 16 << 20
MAX_OBJECT = 8 << 20
FANOUT = 64
DEPTH = 8
TYPES = {1: 'OBJECT_BATCH', 2: 'PREPARE', 3: 'COMMIT', 4: 'ERASE', 5: 'METADATA'}
DOMAIN = {1: 'batch', 2: 'prepare', 3: 'commit', 4: 'erase', 5: 'metadata'}


class Audit:
    def __init__(self, root):
        self.root = Path(root)
        self.problems = []
        self.stats = {}

    def fail(self, message):
        self.problems.append(message)

    def digest(self, domain, data):
        return hashlib.sha256(('fastllm-prefix-v4:' + domain + ':').encode() + data).hexdigest()

    def run(self):
        log = self.root / 'v4' / 'control.log'
        fmt = self.root / 'v4' / 'FORMAT'
        if not fmt.is_file():
            self.fail('缺少 v4/FORMAT')
            return
        if fmt.read_text() != 'fastllm-prefix-v4 manifest-tree-1\n':
            self.fail('FORMAT 文本不是 v4')
        if not log.is_file():
            self.fail('缺少 v4/control.log')
            return
        data = log.read_bytes()
        pos = 0
        sequence = 0
        objects = {}          # hash -> bytes
        object_kind = {}
        pending = {}          # prepare offset -> (root, key, identity)
        roots = {}            # (identity,key) -> root
        descriptors = {}      # (identity,key) -> metadata json
        erased = set()
        counts = {name: 0 for name in TYPES.values()}
        while pos < len(data):
            if len(data) - pos < HEADER:
                self.fail('尾部不足一个记录头（未完成写入）offset=%d' % pos)
                break
            head = data[pos:pos + HEADER]
            if head[:8] != MAGIC:
                if data[pos:].strip(b'\0') == b'':
                    break                      # 全零预分配尾部：未完成，不算损坏
                self.fail('记录 magic 错误 offset=%d' % pos)
                break
            stored_crc = struct.unpack_from('<I', head, 60)[0]
            if stored_crc != zlib.crc32(head[:60]) & 0xffffffff:
                self.fail('记录头 CRC 错误 offset=%d' % pos)
                break
            rtype, flags = struct.unpack_from('<II', head, 8)
            header_bytes, algo, coverage = struct.unpack_from('<III', head, 16)
            payload_bytes, physical, seq = struct.unpack_from('<QQQ', head, 32)
            digest = head[64:128].decode('ascii', 'replace')
            if rtype not in TYPES:
                self.fail('未知记录类型 %d offset=%d' % (rtype, pos))
                break
            if flags != 0:
                self.fail('未知 critical flag=0x%x offset=%d' % (flags, pos))
                break
            if header_bytes != HEADER or algo != 1 or payload_bytes == 0 or payload_bytes > MAX_PAYLOAD:
                self.fail('记录头字段越界 offset=%d' % pos)
                break
            if physical != ((HEADER + payload_bytes + ALIGN - 1) // ALIGN * ALIGN):
                self.fail('physical 长度不符 offset=%d' % pos)
                break
            if coverage not in (1, 2) or (rtype == 1) != (coverage == 1):
                self.fail('coverage 模式与记录类型不符 offset=%d' % pos)
                break
            if pos + physical > len(data):
                self.fail('记录越过文件尾部 offset=%d' % pos)
                break
            if seq <= sequence and sequence != 0:
                self.fail('sequence 未递增 offset=%d seq=%d' % (pos, seq))
                break
            sequence = seq
            payload = data[pos + HEADER:pos + HEADER + payload_bytes]
            # OBJECT_BATCH 只对对象表求摘要；其余记录对整条 payload 求摘要
            if rtype == 1:
                if len(payload) < 16:
                    self.fail('对象表过短 offset=%d' % pos)
                    break
                count = struct.unpack_from('<I', payload, 0)[0]
                table_bytes = 16 + count * 88
                if table_bytes > len(payload):
                    self.fail('对象表长度超出 payload offset=%d' % pos)
                    break
                if self.digest('batch', payload[:table_bytes]) != digest:
                    self.fail('对象表摘要不符 offset=%d' % pos)
                    break
                region_start = (table_bytes + 7) // 8 * 8
                # 与读者同款的一致性检查（disk_prefix_format_v4.cpp DecodeObjectTable 之后的
                # 严格判定）：保留字段必须为 0；声明区域必须"恰好等于"实际载荷长度，
                # 否则读者报 v4_batch_payload_size —— 这是 2026-09-30 故障注入发现的审计盲区。
                if struct.unpack_from('<I', payload, 4)[0] != 0:
                    self.fail('对象表保留字段非 0 offset=%d' % pos)
                declared = struct.unpack_from('<Q', payload, 8)[0]
                if region_start > len(payload) or declared > len(payload) - region_start:
                    self.fail('对象表声明区域越界 offset=%d declared=%d avail=%d'
                              % (pos, declared, max(0, len(payload) - region_start)))
                    break
                if region_start + declared != len(payload):
                    self.fail('对象表声明区域与实际载荷不一致 offset=%d declared=%d actual=%d'
                              '（读者会判 v4_batch_payload_size）'
                              % (pos, declared, len(payload) - region_start))
                region = payload[region_start:region_start + declared]
                for i in range(count):
                    kind, _res, nbytes, offset = struct.unpack_from('<IIQQ', payload, 16 + i * 88)
                    ohash = payload[16 + i * 88 + 24:16 + i * 88 + 88].decode('ascii', 'replace')
                    if nbytes == 0 or nbytes > MAX_OBJECT or offset + nbytes > len(region):
                        self.fail('对象越界 offset=%d entry=%d' % (pos, i))
                        continue
                    body = region[offset:offset + nbytes]
                    if hashlib.sha256(body).hexdigest() != ohash:
                        self.fail('对象内容 SHA 不符 hash=%s' % ohash[:16])
                    objects[ohash] = body
                    object_kind[ohash] = kind
            else:
                if self.digest(DOMAIN[rtype], payload) != digest:
                    self.fail('记录摘要不符 type=%s offset=%d' % (TYPES[rtype], pos))
                    break
                if rtype == 2:
                    keylen = struct.unpack_from('<I', payload, 8)[0]
                    key = payload[12:12 + keylen].decode('utf-8', 'replace')
                    identity = payload[12 + keylen:12 + keylen + 64].decode('ascii', 'replace')
                    root = payload[12 + keylen + 64:12 + keylen + 128].decode('ascii', 'replace')
                    pending[pos] = (root, key, identity)
                elif rtype == 3:
                    p_off, p_bytes = struct.unpack_from('<QQ', payload, 8)
                    p_digest = payload[24:88].decode('ascii', 'replace')
                    root = payload[88:152].decode('ascii', 'replace')
                    if p_off not in pending:
                        self.fail('COMMIT 没有配对的 PREPARE offset=%d' % p_off)
                    else:
                        p_root, key, identity = pending.pop(p_off)
                        if p_root != root:
                            self.fail('prepare/commit root 不一致 key=%s' % key[:16])
                        if p_digest == '':
                            self.fail('prepare digest 为空 key=%s' % key[:16])
                        if p_bytes == 0:
                            self.fail('prepare 长度为空 key=%s' % key[:16])
                        if (identity, key) in erased:
                            self.fail('已 ERASE 的 key 被重新发布 key=%s' % key[:16])
                        roots[(identity, key)] = root
                elif rtype == 4:
                    keylen = struct.unpack_from('<I', payload, 8)[0]
                    key = payload[12:12 + keylen].decode('utf-8', 'replace')
                    identity = payload[12 + keylen:12 + keylen + 64].decode('ascii', 'replace')
                    erased.add((identity, key))
                    roots.pop((identity, key), None)
                elif rtype == 5:
                    keylen = struct.unpack_from('<I', payload, 8)[0]
                    key = payload[12:12 + keylen].decode('utf-8', 'replace')
                    vlen = struct.unpack_from('<I', payload, 12 + keylen)[0]
                    value = payload[16 + keylen:16 + keylen + vlen].decode('utf-8', 'replace')
                    if key.startswith('checkpoint:'):
                        identity, _, meta = value.partition('\n')
                        descriptors[(identity, key[len('checkpoint:'):])] = meta
                        try:
                            json.loads(meta)
                        except Exception as error:
                            self.fail('检查点描述不是合法 JSON: %s' % error)
            counts[TYPES[rtype]] += 1
            pos += physical
        if pos != len(data) and not data[pos:].strip(b'\0') == b'':
            self.fail('扫描在 offset=%d 处停止，文件长度=%d' % (pos, len(data)))
        # 每个 live root 必须能解析成对象清单，且清单里的对象都在
        for (identity, key), root in roots.items():
            if root not in objects:
                self.fail('root 对象缺失 key=%s' % key[:16])
                continue
            listing = objects[root]
            if len(listing) < 8:
                self.fail('清单对象过短 key=%s' % key[:16])
                continue
            count = struct.unpack_from('<I', listing, 0)[0]
            if count > 4096 or len(listing) != 8 + count * 80:
                self.fail('清单对象长度不符 key=%s' % key[:16])
                continue
            seen = set()
            for i in range(count):
                kind, _res, nbytes, _off = struct.unpack_from('<IIQQ', listing, 8 + i * 80)
                ohash = listing[8 + i * 80 + 16:8 + i * 80 + 80].decode('ascii', 'replace')
                if ohash in seen:
                    self.fail('清单内对象重复 key=%s' % key[:16])
                seen.add(ohash)
                if ohash not in objects:
                    self.fail('清单引用的对象缺失 key=%s hash=%s' % (key[:16], ohash[:16]))
                elif len(objects[ohash]) != nbytes:
                    self.fail('清单对象长度不符 key=%s' % key[:16])
            if (identity, key) not in descriptors:
                self.fail('检查点缺少描述记录 key=%s' % key[:16])
            else:
                meta = json.loads(descriptors[(identity, key)])
                if meta.get('state') not in objects:
                    self.fail('描述引用的 state 对象缺失 key=%s' % key[:16])
                # 盲区 #2（2026-09-30 第二次故障注入发现）：描述符里除 state 外，还内嵌
                # kv / linear / speculative 的 chunks[].sha256 以及 *_chunks 数组；恢复路径
                # 会拿这些引用查对象表，缺失即 invalid_chunk_reference。旧审计只看 state。
                # 注意：**不能**把描述符里所有 64 位十六进制串都当引用——prefix/family_identity
                # 也是 64 位十六进制，那样会误报（我第一版就踩了这个坑）。
                refs = set()
                if isinstance(meta.get('state'), str):
                    refs.add(meta['state'])
                def take_chunks(node):
                    if isinstance(node, list):
                        for item in node:
                            if isinstance(item, dict) and isinstance(item.get('sha256'), str):
                                refs.add(item['sha256'])
                            elif isinstance(item, dict) and isinstance(item.get('chunks'), list):
                                take_chunks(item['chunks'])
                    elif isinstance(node, dict):
                        take_chunks(node.get('chunks'))
                for fieldname in ('kv', 'linear', 'speculative', 'linear_chunks', 'speculative_chunks'):
                    take_chunks(meta.get(fieldname))
                for ref in refs:
                    if ref not in objects:
                        self.fail('描述引用的对象缺失 key=%s hash=%s' % (key[:16], ref[:16]))
        # 内容指纹：对"排序后的对象哈希+长度"取摘要。用于对比两次运行是否逐字节一致
        # （打包并行化改造必须与串行版产出同一份字节，本指纹给出可复核的判据）。
        import hashlib as _hashlib
        fingerprint = _hashlib.sha256()
        for ohash in sorted(objects):
            fingerprint.update(('%s:%d\n' % (ohash, len(objects[ohash]))).encode())
        self.stats = {'object_fingerprint': fingerprint.hexdigest()[:32], 'records': counts, 'objects': len(objects),
                      'live_roots': len(roots), 'log_bytes': len(data)}


def main():
    if len(sys.argv) < 2:
        print('用法: ssd_audit_cache_v4.py <缓存目录> [...]')
        return 2
    bad = 0
    for root in sys.argv[1:]:
        audit = Audit(root)
        try:
            audit.run()
        except Exception as error:                      # noqa: BLE001
            audit.fail('审计异常: %r' % (error,))
        status = 'OK' if not audit.problems else 'FAIL'
        print('[v4-audit] %s %s %s' % (status, root, json.dumps(audit.stats, ensure_ascii=False)))
        for problem in audit.problems[:20]:
            print('    - ' + problem)
        if audit.problems:
            bad += 1
    print('[v4-audit] %d/%d 个目录通过' % (len(sys.argv) - 1 - bad, len(sys.argv) - 1))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
