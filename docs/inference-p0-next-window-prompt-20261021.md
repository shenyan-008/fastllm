# 新窗口接续提示词（FastLLM P0，2026-10-21 22:45）

你接手 /mnt/nvme/LLM/0925 的 FastLLM P0 修复。**第一步只读核对并汇报**：不要自动部署、启停、清缓存或发模型请求。0–4 生产由用户维护，GPU 5–9 归你测试。

## 必读（按顺序）
1. `fastllm/docs/inference-p0-handoff-20261021.md` —— 唯一当前入口（状态/根因/实测/构建/命令/回退/纪律）
2. `fastllm/docs/inference-abort-fix-20261021.md` —— 中断修复：现象、5 处改动、实测、时效边界
3. 根 `/mnt/nvme/LLM/0925/EXPERIENCE.md` 末节 —— 事故教训（误杀生产 238388、v2 块内 break 崩溃）
4. `fastllm/AGENTS.md`、`fastllm/LIMITS.md`

## 现场（时间敏感，必须重核）
- 源码 `/mnt/nvme/LLM/0925/fastllm`；分支 `feat/inference-per-second-status-20261020`；HEAD 以 `git log -1` 为准（本轮最后提交见交接 §14）。
- `master` 必须仍是 `5aeae878`；工作区只应有 `evidence/ple-ssd-20261001/` 57 项删除（未暂存）。
- 生产 0–4 / 8080：22:04 由用户自行部署 `build/inference-p0-20261021T2140Z/production`（lib `9ec03805`，PID 516524）。
- GPU 5–9 / 18081：本轮测试实例**已停止**，端口空、显存 0。

## 三个 P0 的真实状态
1. **中断后仍计算/排队**：**已修**（`7fa8550d`）。5–9 实测：80K 图文 20s 断开 → 0.7s 处理 abort，紧跟 4K 请求 7.6s 完成（修复前 >75s）；未中断 80K 56.2s 正常。**未上生产验证**。
2. **半路卡死**：**未修好**。f2010a82 的 73s = 20s SSD 导出 + 52s（SSD 队列全 0、GPU 0%、L1 采样 busy）+ 1s 计算；最强假设是块尾登记/发布在池锁内全表扫描，当时包 `d28cc597` 不含 `3ae254c1` 的有界化。**已复现**：旧包在 L1 推高后，`80k-d` 90s 未完成（客户端 deadline）。缺 native 栈，未到函数。
3. **GPU 100↔0**：**未修**。decode 无 0%；0% 集中在块边界（每 2048：target 1.06–1.17s + draft 24–43ms + checkpoint 76–110ms + 块间 30–90ms）与 L3 恢复（6.0s、0–8%）。master 与分支在 4K/16K 无差异。4K 速度 1330.8（冷）/1651.9（热），16K 1607.7/1650.1，2048 分块上限约 1680。

## 已就绪的仪器（直接用，不要重造）
- 诊断 sidecar：`FASTLLM_DIAGNOSTIC_LOG_DIR` + `FASTLLM_DIAGNOSTIC_STALL_SECONDS=5`；含 native 入口栈、Python 帧、每线程 wchan/syscall、**每线程 100ms CPU% 与 top_cpu_threads**。
- checkpoint 追踪：`FASTLLM_TRACE_CHECKPOINTS=1` → `[ckpt]` 行（`record_begin`、`record_layer(层号)`、`record_layer_done`、`record_end`、`mm_chunk_begin(st,curLen)`、`forward_lock_acquired`），每线程限 10 条/秒；80K 实测 47+42 条。
- idle_sample 已静音（`9dbcf483`）：全零不打印；5–9 启动到 ready 实测 0 条。

## 第一件事（按顺序，别跳）
1. 只读核对：`git -C fastllm log -1`、`git rev-parse master`、`git status`；`ss -ltnp | grep -E ':(8080|18081)'`；`nvidia-smi`；对 8080 进程核对 `/proc/<pid>/maps` 与磁盘 `.so` SHA。
2. 在 5–9 起 **quiet-idle** 包（`build/quiet-idle-20261021T2225Z/production`，lib `2b50db0e`）验证：启动日志 idle_sample 应为 0；再发 16K 图文确认 `[ckpt]` 正常。
3. 用旧包 `build/debug-evidence-repair-20261020-r1/production`（lib `d28cc597`）在 5–9 复现卡死：连续 3–4 个**不同片段**的 80K 把 L1 推过 262,144，再发跨 2048 的文本请求；同条件换 quiet-idle 对比。
4. 若 quiet-idle 不复现而旧包复现 → 账本修复即卡死主因，可上生产；否则用 `[ckpt]` + sidecar 定位到循环/线程再改代码。

## 纪律（血泪）
- **禁宽匹配 `pgrep/killall`**：任何 kill 前按「端口 + GPU 组 + 完整命令行」三重确认并先打印 PID（本轮曾用宽匹配误杀生产 238388）。
- forward 块循环**禁 break**（v2 就是这样把服务搞崩的）。
- 复现必须图+文（`测试/3.png` + `测试/prompt.txt`）；f2010a82 是纯文本变体。
- 不跑 147K/256K 长跑做定位；构建只进 `build/<新目录>`，-j30、显式 SM75；日志只进 `logs`。
- 每步先写 `logs/actions.jsonl` + fsync；失败原样保留，不包装。

## 部署命令
- 生产 0–4：`logs/final-deploy-20261021/DEPLOY-PRODUCTION-0-4.sh`（`FASTLLM_BUILD` 换成 quiet-idle 路径，其余与用户原命令一致）。
- 测试 5–9：`logs/final-deploy-20261021/DEPLOY-TEST-5-9.sh`。
- 停服务只用 SIGTERM（SIGINT 不退）。
