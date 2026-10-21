# 新窗口接续提示词（FastLLM P0，2026-10-21）

你接手 /mnt/nvme/LLM/0925 的 FastLLM P0 排查与修复。**第一步只读核对并汇报**，不要自动部署、启停、清缓存或发模型请求。

## 必须完整读取
1. `fastllm/docs/inference-p0-handoff-20261021.md`（唯一当前入口）
2. `fastllm/docs/inference-abort-fix-20261021.md`（中断修复的现象/根因/实测/回退）
3. 根 `/mnt/nvme/LLM/0925/EXPERIENCE.md` 末节（误杀生产与 v2 崩溃的教训）
4. `fastllm/AGENTS.md`、`fastllm/LIMITS.md`；需要时看 `fastllm/TASK_STATUS.md`

## 现场口径（时间敏感，必须实时重核）
- 源码 `/mnt/nvme/LLM/0925/fastllm`，分支 `feat/inference-per-second-status-20261020`，代码 HEAD `40cfe60b`；`master` 必须仍是 `5aeae878`；工作区只应有 `evidence/ple-ssd-20261001/` 57 项删除（未暂存）。
- 生产 0–4 / 8080 由用户自己维护；**本轮 AI 曾用宽匹配 pgrep 误杀生产 238388**。任何 kill 前必须按「端口 + GPU 组 + 完整命令行」三重确认并先打印 PID。
- GPU 5–9 / 18081 归你测试用；SSD 缓存只能用 `/mnt/nvme/LLM/0925/SSD/` 下的新子目录，不得指向生产 `SSD/20261020`。

## 三大 P0 与当前状态（不要重做已完成的探索）
1. **中断后仍计算/排队**：已修（`7fa8550d`），5–9 实测 abort 0.7s、后续请求 7.6s；**未上生产**。
2. **半路卡死（f2010a82）**：未修。已把 73s 分解为 20s SSD 导出 + 52s「SSD 空、GPU 0%、L1 采样 busy」+ 1s 计算；最强假设是块尾登记/发布在池锁内全表扫描（当时包不含 `3ae254c1`）。**尚未复现**：需要先把 L1 推过账本上限 262,144（当时 301,184），再发跨 2048 的文本请求。
3. **GPU 100↔0**：未修。已量出块边界每 2048 约 100–200ms 空档、L3 恢复 6.0s；master 与分支在 4K/16K 无差异。已加 `FASTLLM_QWEN35_PREFILL_CHUNK_MAX`（默认 2048），**只设 CLI `--chunked_prefill_size` 无效**；两者同设的效果**尚未验证**，这是你第一件实验。

## 第一件事（10 分钟）
1. 只读核对 git/PID/maps/SHA/端口/GPU；
2. 在 5–9 起 `build/inference-p0-20261021T2140Z/production`（脚本 `logs/final-deploy-20261021/DEPLOY-TEST-5-9.sh`，其中 `FASTLLM_QWEN35_PREFILL_CHUNK_MAX=4096` 与 `--chunked_prefill_size 4096` 同时设置）；
3. 发 16K 图+文，检查 `prefill_chunk_profile` 的 `chunk_tokens` 是否变成 4096，并对比 2048 的 t/s 与 ≤5% 采样数。

## 纪律
- 每步先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl` + fsync；失败原样保留。
- 禁宽匹配 pgrep/killall；forward 块循环禁 break；不把 CPU/build/ready 通过写成实机修复。
- 复现必须图+文（`测试/3.png` + `测试/prompt.txt`）；不跑 147K/256K 长跑做定位。
- 构建只进 `build/<新目录>`，-j30、显式 SM75；日志只进 `logs`。


## 当前推荐部署包与生产状态（2026-10-21 22:40）

- 推荐包：build/quiet-idle-20261021T2225Z/production（lib 2b50db0e，含中断修复/账本修复/诊断/每线程CPU/idle 静音）。
- 仪器化包（抓卡死用）：build/instrumented-p0-20261021T2150Z/production（lib 35f69c3d，FASTLLM_TRACE_CHECKPOINTS=1）。
- 生产 0-4 于 22:04 由用户自行部署 build/inference-p0-20261021T2140Z/production（lib 9ec03805，PID 516524，run logs/user-deploy-p0-20261021T140332060183993Z）。
- 部署命令与原命令只差 FASTLLM_BUILD 一行。
