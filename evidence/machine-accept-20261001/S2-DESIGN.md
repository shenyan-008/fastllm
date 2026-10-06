# S2 组织重做：设计索引（2026-10-02，实现前必读）

来源：两份只读设计子代理的补丁级方案（`0b2a49de`：S2-1/S2-2/S2-9；`8a2f43c3`：S2-3/S2-4/S2-5）。
所有行号锚定 HEAD `8ef80702`。

## 0. 根因（已实测对账）
- **177.75 B/token 的唯一主因**：`state["kv"]` 把"整个前缀 × 全部 4 个 TP rank"的 KV 分块描述符**全量重复序列化**；
  其中 **87.15% 是 `segments`**（每 128 token × 每 rank × 32 个 (layer,side) 段，每段 ~150 B JSON）。
- **放大倍数**：r7（间隔 2048）state 对象合计 **854.7 MB/请求**（末条被重写 51 次）；
  **按当前默认间隔 256 推算 ≈ 3.09 GB/请求 ≈ 该请求 KV 数据量（3.087 GB）的 100%**；
  备菜线程 CPU 外推 **≈93 s/请求**（旧测量 251.7 ms/检查点 × 368 检查点）。
- **两道墙**：① 单对象 >`kMaxObjectBytes`(8 MiB) ⇒ 47,192 token 起 state 超限（实测首个失败点 49,152）；
  ② 扁平清单 >`kMaxObjectListEntries`(4096) ⇒ ≈131,072 token 起越界。

## 1. S2-1（状态固定大小化）+ S2-2（清单树）+ S2-9（布局对象）——必须连着上线
- **推荐形态（2.A "拓扑入树"）**：把随 token 增长的 kv 描述搬进**清单树**（`BundleRef` 已有 `rank/layoutId/tokenStart/tokenEnd/bytes/hash`），
  把段拓扑常量搬进**布局对象**（`kObjectLayout=2` 目前零使用）；state JSON 只留 8 个原有标量 + `linear`/`speculative` + 
  `manifest_roots`（每 rank 一个根）+ `layout_ids` ⇒ **预期 ≤16 KB 且与上下文长度无关**。
  读侧在 `ReadSession::Load` 把"树+布局"**合成回 `state["kv"]`** ⇒ `Import` **零改动**。
- **硬阻塞（必须先解决）**：`AppendManifestDelta` 要求 delta 内 `tokenStart` 严格连续
  （`disk_prefix_format_v4.cpp:930-941`），而实数据是 **4 个 rank 覆盖同一 token 区间** ⇒ **必须"每 rank 一棵树"**。
- **v5 版本闸门**（必须）：`kFormatText` → `"fastllm-prefix-v5 manifest-tree-2\n"`，magic → `FLKV5P01/FLKV5R01`，
  摘要域前缀 → `fastllm-prefix-v5:`，`StorageObjectKind` 增 `kObjectManifestNode=5`/`kObjectManifestRoot=6`。
- **新增根对象**（不进树的对象：state/linear/spec/布局）用新 kind 单独承载，`rootHash` 指向它。
- **风险清单**：R1 父根必须已持久化（父缺失 ⇒ `v4_tree_parent_missing` fail-closed，**最近的 live 祖先重定位路径目前不存在，需补**）；
  R3 "delta 边界 ≠ `state->issued`"（非检查点作业也会推进 issued 却不 Commit）⇒ 必须新增"上次已持久化边界"并只在确认持久化后推进；
  R4 `CompactLocked` 必须沿 树→节点→bundle 递归保活；R6 `roots.bytes` 记账必须含树节点；
  R9 改造面约 8 个函数，**中间态（只做树不做 state）仍会撞 8 MiB，不能上线**。

## 2. S2-3 块级链式哈希
- **块大小 = 256**（与检查点边界对齐；128 会让候选边界翻倍）；**preimage 必须含本块实际 `count`**（尾块是普通块）。
- `ChainKey(parent, tokens, begin, count, extra)` + `ChainRoot(lastBlockKey, provenance, dtype, family, layout)`；
  域串用新域 `fastllm-block-chain-v5`。
- **`extra` 必须块局部化**：现行 `Prefix()` 把整段 positions 与"所有 span.begin<length"的媒体 span 折在一起，
  且 `span.end` 被 `std::min(span.end,length)` **截断** ⇒ 块键依赖最终 length，无法增量。
  新口径：只遍历本块 positions；媒体 span 与本块相交即计入且 `span.end` **不截断**（语义变化 ⇒ 旧缓存全 miss，用户已裁定不要求兼容）。
- 读侧"最长连续块前缀匹配"可**早退**（链是前缀的函数，首个不匹配边界之后必然不匹配）。
- **不做**"每 256 一个 `blocks` 行 / 任意偏移复用"：被**线性注意力 recurrent state** 挡住
  （recurrent 状态只在采集长度有效，无法由块拼出更短前缀）⇒ 可复用长度仍必须落在已发布检查点长度上。

## 3. S2-4 catalog 索引列（**已开工**，子代理 `1c3514a9`）
- `checkpoints` 增 `family/kind/length/dtype/provenance/prefix/created` 列 + `checkpoints_lookup`/`checkpoints_prefix` 索引；
- **全仓 4 处 INSERT 必须同改**（`:3545` 主路径、`:3810`/`:3857` 重建、`:4119` 描述符路径）——漏一处 ⇒ 重建后索引列空、静默 miss；
- `Open` 加 `catalog_schema` 闸门（≠"2" ⇒ 强制重建），重建完成写 `catalog_schema=2`；
- 查询改 JOIN SQL（替换 `:1881-1888`/`:1898-1922` 的全表 parse）；新增 `Descriptor(identity,key,...)` 点查替换 `ReadSession::Load` 的全表遍历；
- `Load` 加 `AND identity=?` 重载（修"同 key 不同 identity 解析到别人 root"）；
- **catalog 是投影**，权威源是 `control.log`，新列不改变持久化语义。

## 4. S2-5 回收（**已开工 S2-5a**）
- A/B 比较结论：**选 A（分段落盘 + 整段删除）**。B（接 `CompactLocked`）要整段停写 O(活字节)
  （33 GiB ≈ 2 min @实测 0.58 GB/s），而 r7 垃圾率仅 **6.4%** ⇒ 性价比极差。
- **S2-5a（本批）**：`PhysicalBytes()` 真实值 + `CapacityStatus` 增 `live_bytes/garbage_bytes`
  + 修 `CompactLocked` 两处 `SELECT ... FROM roots WHERE live=1` **缺 `ORDER BY`**（压缩后 FIFO 顺序错乱）。
  **本批严禁把物理配额接进写路径**（GC 未上线 ⇒ 超配额无回收 ⇒ fail-closed 打死缓存）。
- **S2-5b（后续）**：`seg-%020llu.log` 段文件（编号 = 段内最后一条记录的 sequence）、`objects.segment` 列、
  多文件恢复（非末段残尾必须 fail-closed）、`log_bytes`+`log_segments` 双水位、物理配额、段级 GC
  （顺序：事务删 catalog 行 → unlink → 目录 fsync；GC 与提交同 actor 线程）。
- **纪律**：段切换只能在"发布之间"（否则切断重建）；A 阶段禁用自动 Compact。

## 5. 操作后果（待用户批准，不擅自执行）
换成新格式后，现存 **r1–r8 的 v4 缓存目录（100+ GB）** 成为死重量；删除属破坏性操作，**等用户批准**。
