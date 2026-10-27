> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# FastLLM 官方更新合并交接（2026-10-14）

## 当前结论

当前 P-State 功能已经在本地 `master`，运行中的五卡业务服务也已通过短验收并持续监控。官方最新代码已经单独拉成本地分支，但还没有合并进 `master`，因为存在两个源码冲突。

| 项目 | 当前值 |
| --- | --- |
| 本地工作分支 | `master` |
| 官方合并分析基线 | `034be8faccc7dbd364a56e24f5436c93127c7370`；当前 HEAD 以 `git rev-parse HEAD` 为准 |
| P-State 功能合并 | `d8c9a78f2c13495138142f15c9643dc27d376f7b` |
| 官方本地分支 | `codex/official-master-20261014` |
| 官方分支 HEAD | `e3da9ac538128a7871c147295c2c0e434dd225fb` |
| 共同基线 | `a2ff521f61820e1972a84e494cda58c0c2572c5f` |
| 真实冲突文件 | `src/model.cpp`、`src/models/qwen4_exp.cpp` |
| 服务端口 | `0.0.0.0:8080` |
| 服务会话 | `fastllm-pstate-dflash-r2` |
| watchdog 会话 | `fastllm-pstate-watchdog-r2` |

## 不能做的事

- 不要在当前工作区直接 `git merge`。工作区有大量历史脏改动，且服务正在使用当前构建。
- 不要使用 `git checkout --ours` 或 `git checkout --theirs` 整文件解决两个冲突。
- 不要为了合并官方代码停止当前服务、删除 SSD 缓存或覆盖现有日志。
- 不要恢复 `FASTLLM_PSTATE_BINARY`，不要把 `nvidia-pstated` 变成依赖。

## 正确解决方式

`src/model.cpp` 应以官方新代码为主线，逐块恢复本地仍需要的加载功能。本地独有内容包括加载阶段计时、streaming load budget、raw range 读取、预取和 `ScopedPrefetchedRawTensor` 等。官方也改了同一 `SafeTensorItem` 读取、权重转换和模型执行路径，因此必须把两边逻辑合成一个数据流，避免重复读取、重复计时和 buffer 所有权错误。

`src/models/qwen4_exp.cpp` 同样必须逐函数合并。官方更新包含 Qwen4 的 CUDA Graph、GDN、QSA、MoE 预取、分段预填充和状态恢复路径；本地版本包含本地缓存、加载和运行时改动。优先保留官方控制流，再把本地仍被其他文件依赖的缓存/加载接口接回去，最后检查所有调用签名、生命周期和设备切换。

P-State 代码不在冲突文件中，但合并后必须确认：

- `tools/fastllm_pytools/pstate_controller.py` 仍包含 `NvApiPStateBackend`；
- 不存在 `FASTLLM_PSTATE_BINARY`；
- `server.py` 仍在服务启动后调用 `_start_pstate_controller`；
- `CMakeLists.txt` 仍复制 P-State Python 文件到构建产物；
- `/metrics` 和请求中间件仍然存在。

## 建议操作命令

在独立 worktree 中操作，当前运行服务所在目录保持不动：

```bash
git worktree add /mnt/nvme/LLM/0925/fastllm-official-merge-20261014 master
cd /mnt/nvme/LLM/0925/fastllm-official-merge-20261014
git merge --no-commit --no-ff codex/official-master-20261014
```

解决并暂存两个冲突文件后，先检查：

```bash
git diff --check
git diff --cached --check
git diff --cached --name-only --diff-filter=U
rg -n "NvApiPStateBackend|FASTLLM_PSTATE_BINARY|FASTLLM_PSTATE_ENABLE|pstate_controller|/metrics" \
  tools/fastllm_pytools/pstate_controller.py \
  tools/fastllm_pytools/server.py CMakeLists.txt
```

构建目录必须位于固定 `build` 根目录，例如：

```bash
mkdir -p /mnt/nvme/LLM/0925/build/fastllm-official-merge-sm75-20261014
cd /mnt/nvme/LLM/0925/build/fastllm-official-merge-sm75-20261014
cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-official-merge-20261014
make -j30 fastllm_tools
```

构建日志必须写入 `/mnt/nvme/LLM/0925/logs`，确认 `[100%] Built target fastllm_tools` 且 `error:` 数量为 0。之后先跑 P-State 单测，再做 T1 短验收；只有最终验收通过，才考虑把结果合并回 `master`。

## 当前运行服务和证据

当前业务服务命令参数记录在：

- `/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/summary.json`

原始证据：

- 服务：`server.log`
- 每秒采样：`monitor.jsonl`
- watchdog：`watchdog.jsonl`
- watchdog 历史告警：`watchdog-alerts.jsonl`
- Git 冲突分析：`/mnt/nvme/LLM/0925/logs/official-conflict-analysis-20261014T075402117828.log`
- 冲突摘要：`/mnt/nvme/LLM/0925/logs/official-conflict-hunks-20261014T075415895649.log`

当前五卡业务验收状态：DFlash GPU4 已识别；直接 NVAPI P-State 已启用；HTTP 200；空闲五卡 P8；请求期间五卡恢复 P0；请求后回 P8；服务和 watchdog 持续运行。
