> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口接手提示词：FastLLM P-State + 官方更新合并

你接手的是 `/mnt/nvme/LLM/0925/fastllm`。当前任务分成两部分：保持正在运行的五卡 DFlash + SSD + 直接 NVAPI P-State 服务和日志；在独立 worktree 中把官方最新 `master` 合并到本地 `master`，解决两个源码冲突并完成构建、测试和验收。

## 先读取这些文件和证据

1. `/mnt/nvme/LLM/0925/AGENTS.md`
2. `/mnt/nvme/LLM/0925/fastllm/AGENTS.md`
3. `/mnt/nvme/LLM/0925/fastllm/docs/pstate.md`
4. `/mnt/nvme/LLM/0925/fastllm/docs/pstate-auto-handoff-20261014.md`
5. `/mnt/nvme/LLM/0925/fastllm/docs/pstate-official-merge-handoff-20261014.md`
6. 当前文件本身
7. `/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/summary.json`
8. 同目录的 `server.log`、`monitor.jsonl`、`watchdog.jsonl`、`watchdog-alerts.jsonl`
9. `/mnt/nvme/LLM/0925/logs/official-conflict-analysis-20261014T075402117828.log`
10. `/mnt/nvme/LLM/0925/logs/official-conflict-hunks-20261014T075415895649.log`
11. `git status --short --branch` 和 `git log --oneline --decorate -8`

## 不可改变的事实

- 官方合并分析基线：`034be8faccc7dbd364a56e24f5436c93127c7370`；接手时必须执行 `git rev-parse HEAD` 获取当前 HEAD。
- 直接 NVAPI P-State 功能合并提交：`d8c9a78f2c13495138142f15c9643dc27d376f7b`。
- 官方本地分支：`codex/official-master-20261014`。
- 官方分支 HEAD：`e3da9ac538128a7871c147295c2c0e434dd225fb`。
- 共同基线：`a2ff521f61820e1972a84e494cda58c0c2572c5f`。
- 官方分支尚未合并进本地 `master`。
- `git merge-tree` 报告的真实冲突只有 `src/model.cpp` 和 `src/models/qwen4_exp.cpp`。
- 当前工作区有大量历史脏改动；不要清理、覆盖、暂存或提交这些无关改动。
- 当前五卡服务和 watchdog 正在运行；不要在原工作区 checkout、merge、rebase 或重启服务。

## 当前服务

服务由 `tmux` 会话 `fastllm-pstate-dflash-r2` 保持运行，监听 `0.0.0.0:8080`。独立 watchdog 由 `fastllm-pstate-watchdog-r2` 保持运行。服务使用构建目录：

`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`

业务配置：GPU0–3 TP，GPU4 DFlash，DFlash2，SSD 前缀缓存，L2，`max_batch=8`。当前运行验收阶段把 P-State 时间压缩为 idle/confirm/poll=`3/2/1` 秒；生产命令使用 `1800/60/5` 秒。

## 当前验收结论

`summary.json` 为 `pass_monitoring`，并记录：

- `direct_nvapi_enabled=true`
- `active_mode=true`
- `idle_mode=true`
- `http_200=true`
- `dflash_seen=true`

当前已有数小时随机请求记录。服务日志没有 ERROR、Traceback、Exception、CUDA error、OOM 或非 200 请求。watchdog 曾记录一条单采样 P8 告警，原始时间线证明下一秒已经切 P0 并返回 HTTP 200；watchdog 已改为连续三个采样点才告警，历史告警保留。

## 官方冲突解决规则

不要整文件选择 ours/theirs。

- `src/model.cpp`：以官方加载与模型执行路径为主线，逐块合入本地独有的 LoadStageTiming、streaming load budget、raw range 读取、预取和 `ScopedPrefetchedRawTensor` 逻辑；检查 buffer 所有权、计时范围和重复读取。
- `src/models/qwen4_exp.cpp`：以官方 Qwen4 CUDA Graph、GDN、QSA、MoE 预取和分段预填充控制流为主线，逐块保留本地仍需要的缓存、加载和运行时接口；检查调用签名、设备切换、生命周期和 graph fallback。
- P-State 文件不在冲突列表，但合并后必须检查 `NvApiPStateBackend`、`FASTLLM_PSTATE_BINARY` 不存在、`/metrics`、请求中间件和 CMake Python 文件复制仍然存在。

## 建议操作顺序

```bash
# 原工作区和当前服务保持不动
cd /mnt/nvme/LLM/0925/fastllm
git status --short --branch

git worktree add /mnt/nvme/LLM/0925/fastllm-official-merge-20261014 master
cd /mnt/nvme/LLM/0925/fastllm-official-merge-20261014
git merge --no-commit --no-ff codex/official-master-20261014
```

在独立 worktree 解决并暂存两个冲突后：

```bash
git diff --check
git diff --cached --check
git diff --cached --name-only --diff-filter=U
rg -n "NvApiPStateBackend|FASTLLM_PSTATE_BINARY|FASTLLM_PSTATE_ENABLE|pstate_controller|/metrics" \
  tools/fastllm_pytools/pstate_controller.py \
  tools/fastllm_pytools/server.py CMakeLists.txt
```

构建必须使用固定 `build` 根目录、SM75、30 线程：

```bash
mkdir -p /mnt/nvme/LLM/0925/build/fastllm-official-merge-sm75-20261014
cd /mnt/nvme/LLM/0925/build/fastllm-official-merge-sm75-20261014
cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-official-merge-20261014
make -j30 fastllm_tools
```

先跑 P-State 单测，再做 T0/T1；最终五卡业务验收只做一次。构建、服务、测试和资源记录全部写入 `/mnt/nvme/LLM/0925/logs`。实机输入固定使用 `/mnt/nvme/LLM/0925/测试/prompt.txt`，SHA256 为 `3374356b160d51116578159403702246083b07d175541564dcab554ae763a890`。SSD 缓存只能使用 `/mnt/nvme/LLM/0925/SSD`。

只有新 worktree 的冲突解决、构建、单测和实机验收全部通过，才把合并提交带回本地 `master`。不要修改当前运行中的旧构建服务。
