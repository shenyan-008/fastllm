# Qwen3.8-27B-FP8 + DFlash2：当前最快已验成品

2026-10-05，分支 `feat/qwen38-tp5-pp2-mtp`。当前采用 **65106ms**（`raw-layer-overlap-r3`）；相同新源码/二进制两次完整实测 **66202 / 65106ms**，每次都完成四个固定请求和八个同时提交的短请求。原始基线74036ms，同物理5-9组改前74015ms，上版最佳68703ms。相比原始省8930ms（12.06%），相比上版再省3597ms（5.24%）。这两个新样本均快于上版；两轮结果不是统计分布或全局极限。

数字来自各轮 `report.json`，采用索引 `best-version.json`，只追加历史 `speed-history.jsonl`。当前库：

`build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so`

SHA256：`1d4869ecb5273e4e139f9882dc994539c7509e585d601ffe46f845cad98f410e`。实际 API 进程 maps、运行前后SHA和源码快照均核对；新库没有部署到原参考命令的 `fastllm/build-fastllm` 副本。

## 实际采用的改动

1. 保留上一版FP8 Marlin按设备准备锁（e3b92d0c）；每卡内仍串行，不同卡独立分片可并行，转换算法不变。
2. 新增 `include/utils/layer_raw_prefetch.h`，在 `src/model.cpp` HF loader 当前层所有读/合并线程 join 后、层完成回调上传前，后台只预读下一层实际要用的FP8源字节。读取范围按tensor name/file/offset/bytes全等匹配；后续原scale读取和转换接管同一CPU指针，避免再读或复制权重。
3. 严格一个下一层窗口、最多512MiB；实际最大382730240B，4个读取线程逐精确range读，原 `StreamingLoadBudget` 先取得额度，接管时转移lease。预算不足/读取失败继续原读取；未用缓冲、未发任务取消、reader join后释放。后台不访问模型map、回调、CUDA、转换或通信。
4. 仅Qwen35 dense HF scaled FP8单映射目标层，连续相邻组才预读；MoE/LoRA/AWQ/转换为其他目的dtype不启用。`lm_head`/draft/视觉/embedding/scale/BF16都不预读，进入大 `lm_head` 前窗口清空。部署参数和GPU分配策略不改。

性能提交：`43bc249250523c7efbf0343ad7c87d84b5e359d7`。

读取线程1→4是本轮唯一读取并发调整；NUMA27、TP4、max_batch8保持。契约测试与ASan/UBSan通过，SM75现有cache下 `make -j36 fastllm_tools` 构建成功、编译error0；未跑cmake ..。原始离线首/中/末三层完整memcmp0，一线程154–197ms/层，4线程69–73ms/层，这些只作机制验证，不当部署收益。

## 实测机制和资源

r3 `server.log` 的计数：63个下一层窗口、394个FP8张量、23944232960B读取与接管，394/394全部命中、read_failures0、skipped_windows0，reader_workers252（63×4），最大窗口382730240B。后台累计墙钟4514144us，主线程join等待94us。r2同库累计5703542us，join等待54155us。

对照拒绝的一线程r1：同样完整命中但后台20344093us、join等待8107548us、ready74020ms。4线程修复了已测得的读取等待，候选先离线验证再端到端确认。r3加载阶段37117ms，前最佳41658ms；不把线程累计file_io/merge_process/load_other误当独立墙钟分解，也不把它们相加算收益。

主机原始缓冲预算 **3937574912B**（limit4294967296）与前最佳完全相同。RSS2秒采样峰 **9908364KiB**，前最佳9752924KiB，增加155440KiB；这是同次整进程峰值，不等于预读窗口独占量。Swap0。GPU5-9采样峰14619/14429/14429/14427/5323MiB，前最佳最高14699MiB。CUDA错误、外部抢卡、采样错误均0。两次成功后都仅SIGTERM本轮已核验树，cleanup remaining为空；没有常驻服务，未停止任何他人进程。

温缓存边界：旧基线进程read_bytes增量298012672B（约0.278GiB），大部分权重来自页缓存；没有drop_caches或宣称冷盘速度。真实每轮磁盘/进程I/O资源日志保留，不能把此数据推广到冷启动所有情形。

## 输入输出可靠性

r2/r3各自四固定请求，与 `baseline-r1` 的 content UTF8字节、完整usage与finish_reason全部相同：

| 请求 | 实测输入/输出/总token | 判据 |
|---|---|---|
| 写一个贪吃蛇 | 17 / 512 / 529 | 1227字符字节相同，length |
| 中文算术 | 24 / 3 / 27 | 内容391，stop |
| 测试/prompt.txt预填充 | 8000 / 14 / 8014 | 原文件严格GBK解码，正确中文校验句，stop |
| 同长输入重复 | 8000 / 14 / 8014 | 输出相同，cached_tokens6144 |

另各8个同时提交的同一短算术请求，全部内容391、usage24/3/27、stop与reference一致，零空答/U+FFFD/NUL。8请求同时到达不保证调度器在每个算子实际形成batch=8，也不是8路长请求混合压力；响应/时间全部在 `concurrent-report.json`。新增入口 `tools/qwen38_27b_load/run.py --concurrent-check` 默认关闭，本轮显式开启；工具提交 `bd18486b2eb0b5b478abc6f40bed35d769b158fc`。

DFlash日志有正接受率，PrefixCache命中6144，实际目标/草稿路径可用。未强制更改auto归约：r2 FP32-small选择NCCL而baseline为custom，固定输出仍相同；r3六项自动选择与baseline完全相同。历史device-repack-lock-r1的FP16-small选择不同曾在蛇1042字符处出现差异，已经拒绝；不承诺任意自动策略跨重启都有位一致性。

## 全部速度历史

| 轮次 | ready_ms | 功能判定 | 采用状态 |
|---|---:|---|---|
| baseline-r1 | 74036 | PASS | 原始基线 |
| profile-r1 | 74780 | PASS | 仅观测 |
| warmup-profile-r1 | 74512 | PASS | 仅观测 |
| eager-fp8-meta-r1 | 74155 | PASS | 无收益，拒绝 |
| first-forward-profile-r1 | 72157 | PASS | 仅观测 |
| worker-profile-r1 | 74015 | PASS | 仅观测 |
| device-repack-lock-r1 | 69997 | FAIL | 输出差异，拒绝 |
| device-repack-lock-r2 | 68703 | PASS | 上版最佳/保留回退 |
| layer-peer-reuse-r1 | 70056 | PASS | 慢于最佳，拒绝 |
| raw-layer-overlap-r1 | 74020 | PASS | 单读线程慢，拒绝 |
| raw-layer-overlap-r2 | 66202 | PASS | 同库更快且PASS，确认样本 |
| raw-layer-overlap-r3 | 65106 | PASS | 当前最快合格，采用 |

互访复用r1虽然64层/240次命中且四请求PASS，却70056ms更慢，已精确恢复；单线程预读r1虽然12请求PASS，却74020ms更慢，同样拒绝。其慢库、源码diff、decision、回退核验和原日志都保留，后续不要无新诊断重跑。

## 实际使用与门禁

参考部署模型参数保持：TP逻辑0-3、draft逻辑4、max_batch8、gpu_mem_ratio.96、KV FP8、prefix_cachetrue、DFlash2、image cache2g、NUMA27、servingwarmup1、low_gpu_mem、host0.0.0.0/port8080。模型 `/mnt/nvme/Qwen/` 和草稿 `/mnt/nvme/z-lab/` 绝对只读。

物理0-4/5-9两组，优先0-4，被占可用全空5-9；逻辑0-4保持。整组任何计算进程/显存/利用率非0就等，门禁脚本忙返回3且不启动。常驻部署入口（本轮未留常驻服务）：

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2
/home/sy/miniconda3/envs/fastllm5/bin/python3 -B tools/qwen38_27b_load/deploy.py
```

显式后组加 `--physical-gpus 5,6,7,8,9`。工具设置实际PYTHONPATH首位本副本 `build-sm75/fastllm-defense/tools`，其后fastllm5依赖。日志落本项目，不写参考命令的项目外 `/mnt/nvme/testmax_batch8.log`。

复核速度与输出：

```bash
/home/sy/miniconda3/envs/fastllm5/bin/python3 -B tools/qwen38_27b_load/run.py unique-new-label --physical-gpus 5,6,7,8,9 --reference /mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/qwen38-27b-load-speedup-20261005/baseline-r1 --concurrent-check
```

标签必须新建，旧轮次拒绝覆盖；仅在有新的验证目的时运行。运行/排队期间不得重建或换库。

## 版本控制与精确回退

当前源/库/提交/每文件SHA保存在 `best-raw-layer-overlap4/manifest.json`；包括源、header、CPU测试、门禁/部署工具、库、两轮report/请求计划/并发report/cleanup。实际性能提交43bc2492、验收工具bd18486b已本地提交；后续文档提交用git log查，不push/rebase/master合并或改写历史。

撤销本轮raw重叠的精确目标：父提交 `df30a235783bd31f37738f121ee2c98983efe993` 中的 `src/model.cpp`，即 `step3-raw-overlap/prechange/src/model.cpp`；对应旧最佳库 `step3-raw-overlap/prechange/libfastllm_tools.so` SHA `044f21b6cb772c7631c4d0a9743e576872ecc0f373899e348fc0d0baf6128e0d`。回退限这份源码/库以及本轮新增helper/test是否保留，不整仓reset/checkout抹其他工作。先确认没有本轮运行/排队进程，再恢复文件和核SHA、分支、HEAD/工作区范围；需要编译用现有SM75/j36，不因回退改模型或GPU资源。旧r1负优化已经按此精确回退并核验；当前最快版保持采用。

旧文档已备份到 `documents-before-raw-optimization/`；上一快版源/库仍在best-device-repack-lock，Qwen4历史成品/报告在evidence/pp2-load-speedup-20261005。别把Qwen4的119758ms、预算1481068544或蛇1560字符当27B证据。

## 未验证范围

完成同库两次启动、四固定API/8短并发、DFlash/prefix、CPU契约/ASan/UBSan、SM75构建和快照核验。没有长期稳态压力、8路长输入混合并发、全面图像/tool-call/全prompt、全logits、TSan、网页UI或远程CI。2秒资源采样可遗漏短峰值；冷盘与同时存在外部磁盘压力下的速度未证明。当前交付是本机测试过的最快合格版，继续优化应基于新的热点/四证据，不能称已到全局极限。
