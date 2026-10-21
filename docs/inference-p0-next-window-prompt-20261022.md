# FastLLM P0 新窗口接手提示词（2026-10-22 01:00 +08）

> 直接复制本文件给下一个 AI。唯一当前交接入口：`docs/inference-p0-handoff-20261021.md` 第 16 节。

## 你的任务

接手 `/mnt/nvme/LLM/0925` 的 FastLLM P0。**第一步只读核对并汇报**：不要自动部署、启停、清缓存或发模型请求。0–4 生产由用户维护，GPU 5–9 归你测试。

## 0. 必读（按顺序）

1. `fastllm/docs/inference-p0-handoff-20261021.md`（以第 16 节为准，前文是历史）
2. `fastllm/AGENTS.md`、`fastllm/LIMITS.md`
3. 根 `/mnt/nvme/LLM/0925/EXPERIENCE.md` 末节（事故教训）
4. 本文件

## 1. 现场（必须重核，不要照抄）

- 源码 `/mnt/nvme/LLM/0925/fastllm`；分支 `feat/inference-per-second-status-20261020`；代码 HEAD `d8912c2d`（其后只应有交接文档提交，交接时 HEAD `62226712`）；实际以 `git log -1` 为准。
- master 必须是 `5aeae878`；工作区只应有 `evidence/ple-ssd-20261001/` 57 项未暂存删除。
- 生产 0–4 / 8080：交接时 PID **724978**，23:42:12 启动，run dir `logs/user-deploy-quiet-20261021T144323140183041Z`，库 `build/quiet-idle-20261021T2225Z/production`（SHA `26bd43c2…`）。
- 5–9 / 18081：交接时 18081 无监听；GPU 5–9 状态无法从本沙箱直接核验（见下条）。
- **沙箱限制**：DSH 的 bash 在 bwrap 里（`--unshare-pid`、无 `/dev/nvidia`），看不到宿主机 PID/maps，`nvidia-smi` 不可用；端口和文件可见。需要用日志/诊断侧证，或请用户提供。

## 2. 已完成（不要重复做）

- **中断后仍计算**：`7fa8550d` 已修，5–9 实测 80K 图文 20s 断开 → 0.7s 处理 abort，后续 4K 7.6s；未中断 80K 56.2s。代码已随 `26bd43c2` 进入运行中的包，但**未在生产复验**。
- **idle_sample 静音**：`9dbcf483` 原条件 `expectedCheckpoints==0` 只在首个 checkpoint 前成立；本窗口 `e36bc326` 改为 `expected==terminal`。运行中日志 23:43:19 后停止刷屏，**已现场验证生效**。
- **颜色**：预填充/首 token 117 蓝；原生解码 120 浅绿；平均解码 34 深绿；L1 226 / L2 178 / SSD 136 / 恢复 229 / 容量 222 / MISS 214；逐行着色。
- **构建**：原地增量构建 `build/quiet-idle-20261021T2225Z/production`，库 `26bd43c2…`；旧库备份在 `logs/inplace-update-20261021T2309Z/`。
- **注意陷阱**：`build_info.json` 仍写 `source_commit=ee8d6772`，但库实际含 `e36bc326`（23:14 从工作树编译）；不要只看 build_info。

## 3. 未完成（真正的 P0）

1. **半路卡死（f2010a82）**：未修。最强假设是块尾登记/发布在池锁内全表扫描；旧包在 L1>262,144 后可复现 90s 未完成；缺 native 栈。
2. **GPU 100↔0**：未修。0% 集中在 2048 块边界与 L3 恢复（6.0s、0–8%）；4K 1330.8/1651.9，16K 1607.7/1650.1。
3. **SSD ~32 GB 未证实对象**：catalog 有 10,292 个 8 MiB 对象，live 块 5,968；引用遍历不完整，**不能删**；需只读校验器。
4. **状态 TTL/LRU**：用户建议清最久未用的滚动状态（先状态后 KV）；需改原生淘汰策略。

## 4. 关键数字（已核）

- GPU KV 池：**818,688** tokens = 6396 页 × 128；四卡合计约 26.8 GB。
- 每 token KV：**32 KiB**（16 层 full attention，FP8）。
- linear 状态：**79.43 MB/请求**（48 层，**FP16**）；GPU 四卡各 19.86 MB。
- SSD：144.4 GB = KV 49.4 GB + 状态 62.5 GB（787×79.43 MB）+ ~32 GB 未证实 + 0.3 GB 索引。
- 去重：1,507,456 token / 5,968 块；787 checkpoint 引用 199,080 块位。
- checkpoint：候选 256 token，实际平均 ~1.9K；状态是 FP16，不是 FP32（`config` 的 `mamba_ssm_dtype=float32` 是计算精度）。
- 省空间：间隔 8K→15 GB、16K→7.3 GB，代价冷恢复 3–5s；FP16→FP8 需精度验证。

## 5. 纪律（强制）

- 禁宽匹配 `pgrep/killall`；kill 前按「端口 + GPU 组 + 完整命令行」三重确认并先打印 PID（曾误杀 238388）。
- forward 块循环**禁 break**（v2 崩溃教训）。
- 复现必须图+文（`测试/3.png` + `测试/prompt.txt`）；f2010a82 是纯文本变体。
- 不跑 147K/256K 长跑定位；新构建默认只进 `build/<新目录>`、`-j30`、显式 SM75；本轮例外：服务已停 + 旧库备份后做过一次原地增量构建；日志只进 `logs`。
- 每步先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl` + fsync。
- 停服务只用 SIGTERM（SIGINT 不退）；部署前展示完整命令并由用户确认。

## 6. 部署命令与回退

### 6.1 生产 0–4 完整命令（与用户原命令一致，只换 FASTLLM_BUILD）

```bash
cd /mnt/nvme/LLM/0925
FASTLLM_BUILD=/mnt/nvme/LLM/0925/build/quiet-idle-20261021T2225Z/production
FASTLLM_RUN="/mnt/nvme/LLM/0925/logs/user-deploy-quiet-$(date -u +%Y%m%dT%H%M%S%NZ)"
mkdir -p "$FASTLLM_RUN" "$FASTLLM_BUILD"/{tmp,cuda-cache,triton-cache,xdg-cache}

CUDA_VISIBLE_DEVICES=0,1,2,3,4 CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 \
PYTHONPATH="$FASTLLM_BUILD/tools" \
LD_LIBRARY_PATH="$FASTLLM_BUILD/tools/ftllm:/usr/local/cuda-13.4/lib64" \
FASTLLM_OBSERVABILITY_MODE=debug FASTLLM_PREFIX_CACHE_LOG_LEVEL=debug \
FASTLLM_PREFIX_CACHE_DIRECT_IO=0 \
FASTLLM_DIAGNOSTIC_LOG_DIR="$FASTLLM_RUN/diagnostics" \
FASTLLM_DIAGNOSTIC_STALL_SECONDS=5 \
FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 FT_TOOLCALL_COMPAT_MODE=1 \
FASTLLM_DFLASH_DRAFT_DEVICE=4 FASTLLM_CUDA_DFLASH_TP_BACKBONE=force \
FASTLLM_PSTATE_ENABLE=1 FASTLLM_PSTATE_REQUIRED=1 \
TMPDIR="$FASTLLM_BUILD/tmp" CUDA_CACHE_PATH="$FASTLLM_BUILD/cuda-cache" \
TRITON_CACHE_DIR="$FASTLLM_BUILD/triton-cache" XDG_CACHE_HOME="$FASTLLM_BUILD/xdg-cache" \
/home/sy/miniconda3/envs/fastllm5/bin/python -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 --gpu_mem_ratio 0.96 --kv_cache_dtype fp8_e4m3 \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/20261020 \
  --prefix_cache_restore_policy always --prefix_cache_log_level debug \
  --prefix_cache_l2 on --prefix_cache_l2_gb 16 \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g --max_batch 8 --model_name Qwen3.8-27B-FP8 --low_gpu_mem \
  2>&1 | /home/sy/miniconda3/envs/fastllm5/bin/python -B \
    "$FASTLLM_BUILD/tools/ftllm/terminal_colorizer.py" \
    --mode user --user-language zh \
    --user-log "$FASTLLM_RUN/user.log" --log "$FASTLLM_RUN/server.log" --raw-log "$FASTLLM_RUN/raw.log"
```

**注意**：

- 每次启动必须用**新的** `FASTLLM_RUN`。本次现场同一目录被 6 次启动复用，日志累计 146 MB，无法分清哪段属于哪次启动。
- `logs/final-deploy-20261021/DEPLOY-PRODUCTION-0-4.sh` 第 5 行仍指向旧 `inference-p0-20261021T2140Z`，**直接执行会用错库**；要么改这一行，要么用上面的完整命令。
- 测试 5–9 的 `DEPLOY-TEST-5-9.sh` 同样指向旧库，且使用 `SSD/20261021-p0-test` 与 `--port 18081`；启用前把 `BUILD` 改成目标包。
- 启动前确认 `ss -ltnp | grep -E ':(8080|18081)'` 无监听；启动后核对日志 ready 行、`/proc/<pid>/maps` 的库路径与 SHA、GPU 0–4 显存。

### 6.2 停服务

```bash
ss -ltnp | grep ':8080'                      # 先拿 PID
tr '\0' ' ' < /proc/<pid>/cmdline; echo      # 核对完整命令行
cat /proc/<pid>/environ | tr '\0' '\n' | grep CUDA_VISIBLE_DEVICES  # 核对 GPU 组
# 人工确认 PID/端口/命令行/GPU 组一致后：
kill -TERM <pid>
```

禁止 `pgrep -f`/`killall` 宽匹配（曾误杀生产 238388）；SIGINT 不退，只用 SIGTERM。

### 6.3 回退

- 回退库：`logs/inplace-update-20261021T2309Z/libfastllm_tools.so.pre-update`（`2b50db0e`）。
- 回退代码：`git revert --no-edit d8912c2d 1239a686 fa7d6e24 635bc4f0 442e2e58 7195e2eb eae5e0cb e36bc326 ee8d6772`（逆序，只在用户要求时）。

## 7. 建议的首批动作

1. 只读核对 git/PID/端口/库 SHA/日志是否仍与第 1 节一致。
2. 读第 0 节文档，确认没有新变更。
3. 跑 host 颜色测试（`test/api/test_terminal_colorizer.py`、`test_user_language.py`、`test_user_observability_projection.py`）。
4. 等用户指定：是先写 SSD 只读校验器，还是回到 P0-2/P0-3 复现。

**不要**在没有用户指令时：部署、重启、清 SSD、发模型请求、改 master。
