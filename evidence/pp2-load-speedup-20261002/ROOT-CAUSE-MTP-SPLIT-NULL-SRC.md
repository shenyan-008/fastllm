# 根因定位与修复：MTP 提交路径对主机张量做 Split → 空源指针

> 结论全部来自**实测**（分段诊断打印 + 回栈），不是推断。日期：2026-10-03。

## 一、现象

- 请求「写一个贪吃蛇」（贪婪采样、max_tokens=512）时，服务在**解码到 `contextLen = 384`** 崩溃：
  ```
  Error: CUDA error when 2D copy on GPU!
    CUDA error = 1, cudaErrorInvalidValue at src/devices/cuda/fastllm-cuda.cu:6446
  ```
- 改前改后（优化前库 `90b662db` / 优化后库 `f4c072c7`）**崩在完全相同的位置**；短请求（`391`）与长输入不受影响。

## 二、诊断（新增打印的原文输出）

```
[2DCOPY-FAIL] cur_dev=1 dst_dev=1 src_dev=-1 width=4 height=1 dpitch=4 spitch=8
              width>dpitch=0 width>spitch=0  dst=0x336f3ffe00  src=(nil)
    #0 FastllmCudaMemcpy2DDeviceToDevice
    #1 Executor::Run
    #2 fastllm::Split(Data const&, int, int, int, Data&)
    #3 Qwen4ExpModel::CommitTargetVerificationPrefix(...)
    #5 ThreadTpState::Run / PersistentWorkerGroup::WorkerLoop
```

**读出的三件事**：
1. **`src = (nil)`：源指针是空指针**（这才是 `cudaErrorInvalidValue` 的直接原因）；
2. **几何完全合法**：`width=4 ≤ dpitch=4`、`≤ spitch=8`；
3. **同一张卡**：`cur_dev = dst_dev = 1` → **不是跨设备问题**。

另：585 次 KV 扩容拷贝（`[EXPANSION]`）的几何**全部合法**（585/585），说明 KV 扩容那条线是干净的。

## 三、被本次实测否掉的两条假设

| 假设 | 结论 |
|---|---|
| 跨设备复制（上游 `7515b104` / vLLM `DeviceGuard` 惯例） | ❌ 不是（`cur_dev = dst_dev`） |
| KV 整块扩容几何失步 | ❌ 不是（585/585 合法） |

## 四、真因与修复

**真因**：`candidateIds` / `candidatePositionIds` 在 MTP 提交前由**主机 `std::vector<float>` 构造**（`qwen4_exp.cpp:12173/12176`），
但 `CommitTargetVerificationPrefix` 里直接用**当前 CUDA 执行器**对它们做 `Split`（`qwen4_exp.cpp:8332/8333`）
→ 源张量没有显存数据，二维拷贝拿到空设备指针。
触发条件是 MTP「**部分接受**」时走该提交路径 —— 也解释了为什么 `qwen3_5`（27B，无 MTP）不会遇到。

**修复**（`qwen4_exp.cpp`，`CommitTargetVerificationPrefix`）：切分前按需把两个张量搬到执行设备；
`committedPositions` 的原有用途（`qsaPositions.CopyFrom`）一字未改。

## 五、修复后的验收（全部通过）

| # | 判据 | 结果 |
|---|---|---|
| 1 | 「写一个贪吃蛇」能否答完 | ✅ 答完：`completion_tokens=512`（打满上限）、响应 2126 字节 |
| 2 | 短请求是否仍 `391` | ✅ **完全一致** |
| 3 | MTP 草稿/接受计数 | ✅ `verified drafts=1 accepted=1` × 6、`accepted=0` × 1（**拒绝路径以前必崩，现在跑通**） |
| 4 | 输出是否乱码 | ✅ 连贯 HTML/CSS/JS 贪吃蛇代码 |
| 5 | 是否还有 CUDA 报错 | ✅ `2DCOPY-FAIL`/`2D copy on GPU`/`CUDA error`/`FastLLM Error` 全为 **0** |
| 附 | 启动耗时 | 312,026 ms（与加载提速后的 ~310 秒一致，提速未回退） |

## 六、证据文件

| 内容 | 路径 |
|---|---|
| 诊断轮（崩溃现场打印 + 585 次扩容几何） | `evidence/pp2-load-speedup-20261002/snake/diag/` |
| 修复后贪吃蛇（答完） | `evidence/pp2-load-speedup-20261002/snake/fix-verify/` |
| 修复后短请求 + MTP 计数 | `evidence/pp2-deploy-locked/20261003-120021/` |
| 改前对照（同样崩溃） | `evidence/pp2-load-speedup-20261002/snake/{new,old}/` |
| 诊断与门禁脚本 | `tools/tp5/run_snake_test.sh` |
