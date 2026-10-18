# 新窗口接续提示词（2026-10-18 18:15 +08）

你是接续 FastLLM 请求观测 + B21 SSD→L1 性能工作的新 AI。请先只读核对现场，不要自动启停或部署任何东西。

## 一、当前现场（必须自己核对）

- 工作目录：/mnt/nvme/LLM/0925
- 源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
  分支 fix/pstate-accesslog-silent-20261015，HEAD 06b99927（docs-only；代码层 989be2bc = Revert 重叠实验），工作区应干净。
- 构建目录：/mnt/nvme/LLM/0925/build/request-observability-20261016
  部署库 sha256 应为 ee86cd0c2f412052f1bf13438bf2be0fa3e605960d7d91b24c4cbc7e55351420。
- 服务：8080 LISTEN，pid 77808；监控 pid 81757（run /mnt/nvme/LLM/0925/logs/user-deploy-monitor-20261018T1810Z）。
- KV 池 818688 token。
- 若上述任何一项不符，先报告差异，不要继续改。

核对命令：
    git -C /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 status --short
    git -C /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 log -5 --oneline
    sha256sum /mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so
    pgrep -f 'ftllm.cli server'; ss -ltnp | grep :8080
    grep -F libfastllm_tools.so /proc/<pid>/maps

## 二、必读

0. docs/request-observability-b21-evidence-20261018.md（证据总包：现场、实测序列、逐段原始事件、实验台账、掉卡事故、硬件数据、未证实项）

1. docs/request-observability-contract-20261016.md 的 29 节（当前事实）、28 节（上一窗口回退）、27.7（10K 达成）
2. AGENT_HANDOFF.md 末尾 2026-10-18 18:15 一节
3. TASK_STATUS.md
4. /mnt/nvme/LLM/0925/EXPERIENCE.md 末尾 2026-10-18 的全部条目（上午 8 条 + 傍晚 9 条：计时口径、计数器口径、线程翻倍、scratch 掉卡、硬件事实、commit 2.2%、零初始化、交接纪律、当前现场）
5. docs/request-observability-next-window-prompt-20261018b.md（上一版提示词，仅历史参考）

## 三、目标

用户要求 B21 SSD→L1 恢复达到 20000 tokens/s，门槛不许下调。当前 11067.559 tokens/s（102400 token，总恢复 9252.266 ms）。20K 需要同规模总恢复约 5.0 s。

## 四、已测到的构成（102400 token，payload 3,495,151,955 B）

| 段 | ms | 说明 |
| --- | ---: | --- |
| read | 3632.959 | 917.499 MiB/s |
| 盘（线程累加） | 7608.8 | ÷16 ≈ 2.3 s 墙钟 |
| 对象 SHA-256（线程累加） | 11604.8 | ÷16 ≈ 1.2 s 墙钟 |
| assemble | 1876.6 | 32 KB/次 × 409408 次（推断约 12.8 GB，未证实） |
| h2d | 800.3 | 接近 PCIe 上限 |
| publish | 2110.0 | commit 710.9（prepare 526.4、alloc 151.0）、callback 484.9、adopt 402.6、lease 233.1、identities 200.3 |
| 总恢复 | 9252.266 | 11067.559 tokens/s |

关键结论：read 是盘 2.3 s 与哈希 1.2 s 串行；主线程 400 块只花 28 ms，join 等预取 1632.7 ms。

## 五、本窗口试过并失败的（不要重复）

1. scratch 缓冲复用：assemble 1756→1830 ms，无收益；该库 c7699331 在 14:48 触发 unspecified launch failure，GPU0–4 掉驱动（后恢复）。不要再部署 scratch 版本。
2. A/B 重叠（读记录 vs 对象哈希）：read 3633→5118 ms，disk 7.6→15.2 s、extract 11.6→21.1 s，线程翻倍互抢；已 git revert（989be2bc）。
3. CanonicalKey 并行预计算：T0 2.56M 身份 14103.9→13799.1 ms，只有 2.2%；未部署，改动已撤回。
4. 同构整块拷贝 / identity 判定放宽：无变化。
5. 零初始化移除：kv 2733.9→2446.9 ms，有效，保留。

## 六、硬件事实

- CPU Intel Xeon E5-2696 v3：18C36T，AVX2，无 SHA-NI、无 AVX-512。
- DiskPrefixCache::Digest：337 MB/s（1T）、2.86 GB/s（16T）、4.62 GB/s（32T）。
- OpenSSL SHA-256 468 MB/s；SHA-512 666 MB/s（1.42×，但改身份长度与格式）。
- SSD DAPUSTOR DPH311T4T003T8：O_DIRECT 顺序读 2.9 GB/s；恢复时设备吞吐 1.61 GB/s。

## 七、下一步候选（按证据强度，一次只做一个）

1. 读并行度：有界流水，总线程数不变（如 8 读 + 8 算 + 有界队列），先 T0 验证线程数不翻倍；或提高 pread 深度。
2. 发布：按身份分片并行提交；离线探针 test/api/ssd_ledger_commit_t0.cpp（20000 页 × 128 manager 约 2.56M 身份，commit 约 14 s）。
3. assemble：先加真实 memcpy 字节计数，证实 12.8 GB 推断后再决定是否合并/跳过复制。
4. H2D 0.80 s 接近上限，不建议再压。

## 八、硬性纪律（用户明确要求）

- 不要自动启停/部署；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令，一次指令只做一次。
- 每个动作先写 /mnt/nvme/LLM/0925/logs/actions.jsonl（命令、目录、提交、库 sha、日志路径、预期）。
- 构建只用后台 job；必须 -j36、-DCMAKE_CUDA_ARCHITECTURES=75。
- 重建前先把运行中的 libfastllm_tools.so cp 到 logs 目录保 inode，再 mv 走，禁止就地覆盖。
- 一次只改一个变量；先 T0/离线探针验证，再构建；没实测不报数字。
- 失败立即停、立即报告；回退只在用户明确说回退时做。
- 不要 push/reset/clean，不要丢弃工作区改动。

## 九、关键路径

- 启动脚本：logs/user-deploy-monitor-20261017T2035Z/launch-20261017T2035Z.sh
- 监控：build/request-observability-20261016/host-probes/user_deploy_monitor_20261017T102123.py --pid <pid> --run <dir> --duration 3600
- 原始日志：logs/debug-user-deploy-20261016-r8.raw.log（事件 cache_read_profile / cache_load_phase / cache_h2d_profile / cache_publish_profile / cache_restore_profile）
- T0 探针：build/request-observability-20261016/host-probes/read-amp-20261017T1145Z/ssd_read_amp_t0
- 摘要速率探针：build/host-probes/digest-rate-20261018/digest_rate
- 账本探针：build/host-probes/ledger-t0-20261018/probe2

## 十、第一步

只读核对第一、二节；向用户报告现场是否一致、当前 11067.559 tokens/s 与 9252.266 ms 的构成，然后等用户指定下一项。
