#!/usr/bin/env python3
"""v4 控制日志的独立审计（不调用任何产品代码）。

按 SSD_CACHE_REWRITE_PLAN.md §17.4：独立解码器必须验证全部记录类型、全对象内容
SHA、清单摘要、prepare/commit 绑定、sequence 单调、root 可达图。本脚本只依赖
标准库（struct/zlib/hashlib/sqlite3），逐字节解析 <cache>/v4/control.log。

用法：python3 ssd_audit_cache_v4.py <缓存目录> [<缓存目录>...]
退出码 0 = 全部通过；非 0 = 有违反（打印明细）。
"""
import hashlib
import json
import mmap
import sqlite3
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
        # 清单覆盖度统计（新增检查）：检查了多少个 live root、引用总数、清单条目总数。
        self.manifest_checked = 0
        self.manifest_refs = 0
        self.manifest_entries = 0
        self.manifest_missing = 0
        # 2026-09-30 收口新增：孤儿描述符与 catalog↔journal 一致性
        self.orphan_descriptors = 0
        self.legacy_descriptors = 0
        self.catalog_live_roots = -1
        self.catalog_checkpoints = -1
        self.catalog_live_checkpoints = -1
        self.orphan_leaked = 0
        self.catalog_consistent = None
        self.orphan_absent_from_catalog = None

    def fail(self, message):
        self.problems.append(message)

    def digest(self, domain, data):
        return hashlib.sha256(('fastllm-prefix-v4:' + domain + ':').encode() + data).hexdigest()

    @staticmethod
    def is_digest(value):
        """与产品 IsDigest（disk_prefix_format_v4.cpp:80）一致：64 位小写十六进制。"""
        return (isinstance(value, str) and len(value) == 64
                and all(c in '0123456789abcdef' for c in value))

    def collect_refs(self, node, refs):
        """收集状态 JSON 里的"真实对象引用"，语义与产品 CollectRefs 对齐。

        产品侧 disk_prefix_cache.cpp:302 CollectRefs 的规定：任意层级的 JSON 对象，
        只要同时含 sha256（64 位十六进制摘要）与 bytes（正数），就算一次对象引用，
        且不再往该对象内部下探；其余 dict/list 继续递归。

        **防误报**：family_identity / prefix 这类字段也是 64 位十六进制字符串，但它们
        是单个字符串、没有配对的 bytes，因此不会被当引用（这正是历史上审计误报过的坑）。
        """
        if isinstance(node, list):
            for item in node:
                self.collect_refs(item, refs)
        elif isinstance(node, dict):
            if 'sha256' in node and 'bytes' in node:
                sha, nbytes = node['sha256'], node['bytes']
                if not self.is_digest(sha):
                    self.fail('状态 JSON 内嵌 sha256 不是合法摘要: %r' % (sha,))
                    return
                if isinstance(nbytes, bool) or not isinstance(nbytes, (int, float)) or nbytes <= 0:
                    self.fail('状态 JSON 内嵌 bytes 非法: %r' % (nbytes,))
                    return
                refs[sha] = nbytes
                return
            for value in node.values():
                self.collect_refs(value, refs)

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
        # 2026-10-02 修复（我自己的测试脚本 bug，r5 实测暴露）：日志可能到几十 GB，
        # `read_bytes()` 会整份读进内存 —— r5 的 control.log 已达 34 GB，审计阶段触发内存压力，
        # 把审计进程与验收主进程一起打死（现象：无 audit.log、无重启重放、无 summary）。
        # 改为**只读 mmap**：按页按需读、内核可回收，`data[pos:...]` / `len(data)` 的用法完全不变。
        # 本函数每进程只调用一次，映射随进程退出释放，无需显式 close。
        self._log_handle = log.open('rb')
        if log.stat().st_size == 0:
            self.fail('v4/control.log 为空')
            return
        data = mmap.mmap(self._log_handle.fileno(), 0, access=mmap.ACCESS_READ)
        pos = 0
        sequence = 0
        objects = {}          # hash -> bytes
        object_kind = {}
        pending = {}          # prepare offset -> (root, key, identity)
        roots = {}            # (identity,key) -> root
        descriptors = {}      # (identity,key) -> metadata json
        erased = set()
        last_event = {}                # (identity,key) -> 'commit' | 'erase'
        live_descriptors = set()       # (identity,key)：有 COMMIT 支撑的描述符（catalog 核对用）
        pending_descriptors = {}       # prepare offset -> (identity,key)：已暂存、等待 COMMIT
        orphan_keys = set()            # 暂存后始终没有 COMMIT 的描述符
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
                    pending[pos] = (root, key, identity, seq)
                elif rtype == 3:
                    p_off, p_bytes = struct.unpack_from('<QQ', payload, 8)
                    p_digest = payload[24:88].decode('ascii', 'replace')
                    root = payload[88:152].decode('ascii', 'replace')
                    if p_off not in pending:
                        self.fail('COMMIT 没有配对的 PREPARE offset=%d' % p_off)
                    else:
                        p_root, key, identity, _p_seq = pending.pop(p_off)
                        staged_descriptor = pending_descriptors.pop(p_off, None)
                        if staged_descriptor is not None:
                            live_descriptors.add(staged_descriptor)
                        if p_root != root:
                            self.fail('prepare/commit root 不一致 key=%s' % key[:16])
                        if p_digest == '':
                            self.fail('prepare digest 为空 key=%s' % key[:16])
                        if p_bytes == 0:
                            self.fail('prepare 长度为空 key=%s' % key[:16])
                        # 淘汰后同一 key 被**重新写入**是合法的（前缀再次出现就会重写）：
                        # 2026-10-01 实测事件序 PREPARE→COMMIT→ERASE→PREPARE→COMMIT→ERASE。
                        # 因此这里只记录"最后事件"，真正的判据放到扫描结束后：
                        # **任何 live root 的最后事件必须是 COMMIT**（防止无新提交的复活）。
                        last_event[(identity, key)] = 'commit'
                        roots[(identity, key)] = root
                elif rtype == 4:
                    keylen = struct.unpack_from('<I', payload, 8)[0]
                    key = payload[12:12 + keylen].decode('utf-8', 'replace')
                    identity = payload[12 + keylen:12 + keylen + 64].decode('ascii', 'replace')
                    erased.add((identity, key))
                    last_event[(identity, key)] = 'erase'
                    roots.pop((identity, key), None)
                    live_descriptors.discard((identity, key))   # 与产品 CheckpointsBare 的 JOIN live 口径一致
                elif rtype == 5:
                    keylen = struct.unpack_from('<I', payload, 8)[0]
                    key = payload[12:12 + keylen].decode('utf-8', 'replace')
                    vlen = struct.unpack_from('<I', payload, 12 + keylen)[0]
                    value = payload[16 + keylen:16 + keylen + vlen].decode('utf-8', 'replace')
                    if key.startswith('checkpoint:'):
                        ckey = key[len('checkpoint:'):]
                        identity, _, meta = value.partition('\n')
                        descriptors[(identity, ckey)] = meta
                        try:
                            json.loads(meta)
                        except Exception as error:
                            self.fail('检查点描述不是合法 JSON: %s' % error)
                        # 与产品 RebuildIndex 同款：METADATA 必须匹配到它的 PREPARE（sequence+1
                        # 且 key/identity 一致）并暂存；只有后续 COMMIT 指向该 PREPARE 时，
                        # 描述符才算 live。没有 COMMIT 的暂存项计入孤儿（不得可见）。
                        adjacent = None
                        fallback = None
                        fallback_seq = -1
                        for p_off, (_p_root, p_key, p_ident, p_seq) in pending.items():
                            if p_key == ckey and p_ident == identity:
                                if p_seq + 1 == seq:
                                    adjacent = p_off
                                    break
                                if p_seq > fallback_seq:
                                    fallback_seq = p_seq
                                    fallback = p_off
                        target_off = adjacent if adjacent is not None else fallback
                        if target_off is not None:
                            pending_descriptors[target_off] = (identity, ckey)
                            if adjacent is None:
                                self.legacy_descriptors += 1
                        else:
                            # 旧顺序（COMMIT 在 METADATA 之前）：PREPARE 已被消费，按旧语义直接 live
                            live_descriptors.add((identity, ckey))
                            self.legacy_descriptors += 1
            counts[TYPES[rtype]] += 1
            pos += physical
        if pos != len(data) and not data[pos:].strip(b'\0') == b'':
            self.fail('扫描在 offset=%d 处停止，文件长度=%d' % (pos, len(data)))
        # 2026-10-01：live root 的**最后事件必须是 COMMIT**——否则就是"被淘汰的 root
        # 在没有新提交的情况下复活"（真正的复活判据；淘汰后重新写入是合法的）。
        for (identity, key) in roots:
            if last_event.get((identity, key)) != 'commit':
                self.fail('live root 的最后事件不是 COMMIT key=%s' % key[:16])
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
                continue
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
            # 盲区 #3（2026-09-30 已实测的 P0 根因，见 EXPERIENCE.md:258「root 清单只登记
            # 本次新写的对象，而状态对象引用整个前缀的累计分块」）：
            # 描述符本身**不内嵌**分块引用，真正的引用在它指向的"状态对象"体内——
            # 那是模型侧 value 的紧凑 JSON（MetadataText(value)，产品写盘时 hash=meta['state']）。
            # 清单漏登记时：对象本体仍在库里（旧审计只查"清单里的对象是否存在"，必然通过），
            # 但重开 Load 时按清单取对象的集合不全 → 模型侧 invalid_chunk_reference。
            # 这里独立解析状态 JSON（与产品 CollectRefs 同款语义收集引用），
            # 断言【状态引用集合】⊆【该 root 清单条目集合】。
            state_hash = meta.get('state')
            state_body = objects.get(state_hash) if isinstance(state_hash, str) else None
            if state_body is None:
                continue                      # 上面已报"state 对象缺失"，不重复报
            state_refs = {}
            try:
                state_json = json.loads(state_body.decode('utf-8'))
            except Exception as error:        # noqa: BLE001
                self.fail('状态对象不是合法 JSON key=%s: %r' % (key[:16], error))
                continue
            self.collect_refs(state_json, state_refs)
            if isinstance(state_hash, str):
                state_refs.setdefault(state_hash, len(state_body))   # 清单必须能取回 state 本体
            self.manifest_checked += 1
            self.manifest_refs += len(state_refs)
            self.manifest_entries += len(seen)
            missing = sorted(h for h in state_refs if h not in seen)
            if missing:
                self.manifest_missing += len(missing)
                shown = ', '.join(missing[:8])
                if len(missing) > 8:
                    shown += ', …（共 %d 条）' % len(missing)
                self.fail('状态引用未登记进 root 清单 key=%s identity=%s 缺失=%d 清单=%d 引用=%d'
                          ' 缺失hash=[%s]' % (key[:16], identity[:16], len(missing), len(seen),
                                             len(state_refs), shown))
        # ---- 新增检查①：暂存但始终没有匹配 COMMIT 的描述符 = 孤儿（不得计入 live）----
        for staged in pending_descriptors.values():
            orphan_keys.add(staged)
        self.orphan_descriptors = len(orphan_keys)

        # ---- 新增检查②（计划 §17.4）：catalog 与 journal 独立推导结果一致 ----
        catalog_path = self.root / 'v4' / 'catalog.sqlite3'
        if not catalog_path.is_file():
            self.fail('缺少 v4/catalog.sqlite3（无法核对 catalog 与 journal 一致性）')
            self.catalog_consistent = False
            self.orphan_absent_from_catalog = False
        else:
            try:
                connection = sqlite3.connect('file:%s?mode=ro' % catalog_path, uri=True)
                try:
                    catalog_roots = set()
                    for identity, key, root, live in connection.execute(
                            'SELECT identity,key,root,live FROM roots'):
                        if live:
                            catalog_roots.add((identity, key, root))
                    catalog_checkpoints = set(
                        (identity, key) for identity, key in
                        connection.execute('SELECT identity,key FROM checkpoints'))
                    # 与产品 CheckpointsBare（disk_prefix_cache.cpp:2533-2537）同款口径：
                    # live 检查点 = checkpoints JOIN roots WHERE roots.live=1
                    # （ERASE 重建只 UPDATE roots SET live=0，见 :3352-3357，checkpoints 行保留）。
                    catalog_live_checkpoints = set(
                        (identity, key) for identity, key in
                        connection.execute(
                            'SELECT c.identity,c.key FROM checkpoints c '
                            'JOIN roots r ON r.identity=c.identity AND r.key=c.key '
                            'WHERE r.live=1'))
                finally:
                    connection.close()
                self.catalog_live_roots = len(catalog_roots)
                self.catalog_checkpoints = len(catalog_checkpoints)
                self.catalog_live_checkpoints = len(catalog_live_checkpoints)
                journal_roots = set((identity, key, root) for (identity, key), root in roots.items())
                if journal_roots != catalog_roots:
                    only_journal = sorted(journal_roots - catalog_roots)
                    only_catalog = sorted(catalog_roots - journal_roots)
                    self.fail('catalog/journal live roots 不一致：仅journal=%d 仅catalog=%d'
                              % (len(only_journal), len(only_catalog)))
                    for identity, key, _root in only_journal[:5]:
                        self.fail('  仅 journal 有 live root identity=%s key=%s' % (identity[:16], key[:16]))
                    for identity, key, _root in only_catalog[:5]:
                        self.fail('  仅 catalog 有 live root identity=%s key=%s' % (identity[:16], key[:16]))
                # 2026-10-01：live descriptor 的正确口径 = "该 key 有 live root"（与产品
                # CheckpointsBare 的 JOIN roots WHERE live=1 完全一致）。legacy 分支（例如
                # Compact 之后被复制过来的、已淘汰 key 的旧描述符）**不能**因为"没有配对
                # PREPARE"就算成 live —— 实测 Compact 会保留已淘汰 key 的描述符。
                live_descriptors = set(k for k in descriptors if k in roots)
                if live_descriptors != catalog_live_checkpoints:
                    only_journal = sorted(live_descriptors - catalog_live_checkpoints)
                    only_catalog = sorted(catalog_live_checkpoints - live_descriptors)
                    self.fail('catalog/journal live descriptors 不一致：仅journal=%d 仅catalog=%d'
                              % (len(only_journal), len(only_catalog)))
                    for identity, key in only_journal[:5]:
                        self.fail('  仅 journal 有 live descriptor identity=%s key=%s' % (identity[:16], key[:16]))
                    for identity, key in only_catalog[:5]:
                        self.fail('  仅 catalog 有 live descriptor identity=%s key=%s' % (identity[:16], key[:16]))
                # 真正的"孤儿泄漏"：既不是已 live 的描述符（替换失败会保留旧描述符，
                # disk_prefix_cache.cpp:3384-3387），又出现在 catalog 的 **live** 检查点里。
                leaked = sorted((orphan_keys - live_descriptors) & catalog_live_checkpoints)
                self.orphan_leaked = len(leaked)
                if leaked:
                    self.fail('孤儿描述符泄漏进 catalog live 检查点：%d 条（无 COMMIT 却已投影）' % len(leaked))
                    for identity, key in leaked[:5]:
                        self.fail('  孤儿泄漏 identity=%s key=%s' % (identity[:16], key[:16]))
                self.orphan_absent_from_catalog = not leaked
                self.catalog_consistent = (journal_roots == catalog_roots) and \
                                          (live_descriptors == catalog_live_checkpoints)
            except Exception as error:                      # noqa: BLE001
                self.fail('catalog 读取失败: %r' % (error,))
                self.catalog_consistent = False
                self.orphan_absent_from_catalog = False

        # 内容指纹：对"排序后的对象哈希+长度"取摘要。用于对比两次运行是否逐字节一致
        # （打包并行化改造必须与串行版产出同一份字节，本指纹给出可复核的判据）。
        import hashlib as _hashlib
        fingerprint = _hashlib.sha256()
        for ohash in sorted(objects):
            fingerprint.update(('%s:%d\n' % (ohash, len(objects[ohash]))).encode())
        self.stats = {'object_fingerprint': fingerprint.hexdigest()[:32], 'records': counts, 'objects': len(objects),
                      'object_bytes': sum(len(body) for body in objects.values()),
                      'live_roots': len(roots), 'log_bytes': len(data),
                      'manifest_coverage': {'roots_checked': self.manifest_checked,
                                            'refs': self.manifest_refs,
                                            'manifest_entries': self.manifest_entries,
                                            'missing_refs': self.manifest_missing},
                      'orphan_descriptors': self.orphan_descriptors,
                      'orphan_leaked': self.orphan_leaked,
                      'legacy_descriptors': self.legacy_descriptors,
                      'catalog_live_roots': self.catalog_live_roots,
                      'catalog_checkpoints': self.catalog_checkpoints,
                      'catalog_live_checkpoints': self.catalog_live_checkpoints,
                      'catalog_journal_consistent': self.catalog_consistent,
                      'orphan_absent_from_catalog': self.orphan_absent_from_catalog}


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
