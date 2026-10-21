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

- 源码 `/mnt/nvme/LLM/0925/fastllm`；分支 `feat/inference-per-second-status-20261020`；HEAD 以 `git log -1` 为准（交接时 `d8912c2d`）。
- master 必须是 `5aeae878`；工作区只应有 `evidence/ple-ssd-20261001/` 57 项未暂存删除。
- 生产 0–4 / 8080：交接时 PID **724978**，23:42:12 启动，run dir `logs/user-deploy-quiet-20261021T144323140183041Z`，库 `build/quiet-idle-20261021T2225Z/production`（SHA `26bd43c2…`）。
- 5–9 / 18081：交接时无监听、无实例。
- **沙箱限制**：DSH 的 bash 在 bwrap 里（`--unshare-pid`、无 `/dev/nvidia`），看不到宿主机 PID/maps，`nvidia-smi` 不可用；端口和文件可见。需要用日志/诊断侧证，或请用户提供。

## 2. 已完成（不要重复做）

- **中断后仍计算**：`7fa8550d` 已修，5–9 实测 80K 图文 20s 断开 → 0.7s 处理 abort，后续 4K 7.6s；未中断 80K 56.2s。**未上生产验证**。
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
- 不跑 147K/256K 长跑定位；构建只进 `build/<新目录>`、`-j30`、显式 SM75；日志只进 `logs`。
- 每步先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl` + fsync。
- 停服务只用 SIGTERM（SIGINT 不退）；部署前展示完整命令并由用户确认。

## 6. 部署与回退

- 生产命令**不变**：只把 `FASTLLM_BUILD` 指向 `build/quiet-idle-20261021T2225Z/production`，其余参数/SSD/中文 user/诊断保持用户原命令。
- 停服务：`kill -TERM <api_pid>`，确认端口空、显存释放。
- 回退库：`logs/inplace-update-20261021T2309Z/libfastllm_tools.so.pre-update`（`2b50db0e`）。
- 回退代码：`git revert --no-edit d8912c2d 1239a686 fa7d6e24 635bc4f0 442e2e58 7195e2eb eae5e0cb e36bc326 ee8d6772`（逆序，只在用户要求时）。

## 7. 建议的首批动作

1. 只读核对 git/PID/端口/库 SHA/日志是否仍与第 1 节一致。
2. 读第 0 节文档，确认没有新变更。
3. 跑 host 颜色测试（`test/api/test_terminal_colorizer.py`、`test_user_language.py`、`test_user_observability_projection.py`）。
4. 等用户指定：是先写 SSD 只读校验器，还是回到 P0-2/P0-3 复现。

**不要**在没有用户指令时：部署、重启、清 SSD、发模型请求、改 master。
