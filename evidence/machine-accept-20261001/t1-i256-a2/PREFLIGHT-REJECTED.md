# t1-i256-a2：预检拒跑记录（2026-10-04）

> 收录标准：只写有来源的事实。**本跑没有产生任何门③/门④ 数据**（连服务都未启动）。

## 1. 结果

- `state.json`：`"state": "failed"` / `"stage": "preflight"`；`failure_reason` 原文：
  `GPU 组 1 非空闲: total=34461 MiB used={5: 7073, 6: 6847, 7: 6847, 8: 6847, 9: 6847}`
- `preflight.json`：`problems` 为同一条；`warnings` 为空。
- `one-session.log` 末尾：`compare rc=3 主验收rc=2 H=2 H2=2 M=2 09:58:04`；
  `routeb_probe(门⑤) rc=0 → …/routeb-probe.log`（**注意：主验收未成立，该 probe 结果不构成门⑤ 证据**）。

## 2. 原因（有来源）

- `nvidia-smi --query-compute-apps`：占用者为 **PID 37219**，
  命令行为 `/home/sy/miniconda3/envs/fastllm6/bin/python -B -m ftllm.cli server /mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4 --tp 0,1`
  ⇒ **另一项目的模型服务（不同 conda 环境 fastllm6、不同模型）**，非本会话进程。
- 处置：按 `LIMITS.md`（"**绝不**用于其他 fastllm 项目/他人的进程——那类一律只报告、等待用户处置"），
  **本会话未对该进程做任何操作**。
- 结论：**驱动预检行为正确**（GPU 组非空闲即拒绝启动），本次不属产品缺陷、不属脚本缺陷。

## 3. 本跑的效力

- **未启动任何服务、未产生任何门数据**；`routeb-probe.log` 的 rc=0 **不得**当作门⑤ 通过。
- 跑前已确认 `pgrep ftllm` 为空、8081 空闲——但 **GPU 显存已被他人占用**（`pgrep ftllm` 看不到，
  因为对方以 `python -m ftllm.cli` 方式运行、进程名不是 `ftllm`）⇒ **教训：跑前"环境确认"必须包含
  `nvidia-smi --query-compute-apps`，不能只看 `pgrep ftllm`。**
