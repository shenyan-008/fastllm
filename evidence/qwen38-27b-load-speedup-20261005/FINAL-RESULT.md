# Qwen3.8-27B-FP8 + DFlash2：部署提速结果

日期：2026-10-05。当前分支feat/qwen38-tp5-pp2-mtp；本轮代码起点62050e70。最先按要求完成Qwen4本地提交da5c8955、62050e70，随后在同一副本优化新模型。

## 实测结果

当前最快合格候选：**68703 ms**；原始参考配置基线74036ms，同物理5-9组、同观测条件改前74015ms。相对原始基线省5333ms，7.20%。每个有效语义候选本轮为单次完整启动，不能把单轮数字当统计中位数或全局极限。

唯一性能改动：`src/devices/cuda/linear/fastllm-linear-fp8-marlin.cu`的FP8 Marlin重排锁由全局一把改成按CUDA设备一把。每卡内串行保留，不同GPU独立分片可并行；权重转换算法/布局/浮点计算与持久缓存不变。实际首次预热的worker层准备从约10.83s降到约6.63s，首次单token前向13.93s→9.00s。

新增默认关闭的分段观测在Qwen3_5和basellm，`FASTLLM_LOAD_TIMING=1`才启用。部分worker观测使用同步计时，仅在该观测开关下；不作为默认推理路径改变。

## 真实请求验收

`device-repack-lock-r2/report.json`整体PASS，四项内容/usage/结束原因与原始reference一致：snake512、中文算术391、prompt.txt严格GBK的8000-token校验句、同长输入重复请求。重复缓存命中6144token，日志有DFlash正接受率；无U+FFFD/NUL或CUDA错误。Swap0，RSS峰9752924KiB，物理GPU5-9峰值见report（最高14699MiB）。实际进程maps核对本副本库、前后SHA相同。

库：`build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so`
SHA256：`044f21b6cb772c7631c4d0a9743e576872ecc0f373899e348fc0d0baf6128e0d`

模型/草稿绝对只读。用户参考命令全部模型参数保留：TP逻辑0-3、draft4、max_batch8、gpu_mem_ratio.96、KV FP8、prefix_cachetrue、DFlash、image cache2g、NUMA27、servingwarmup1、low_gpu_mem、8080/0.0.0.0。PYTHONPATH首位切到当前分支本副本，避免错测fastllm/build-fastllm；fastllm5依赖保留。启动日志落当前项目，不写原参考的项目外日志。

物理0-4和5-9是两组五卡，优先0-4，忙时可5-9；整组显存/利用率/计算进程全0才开，启动前后门禁复查；逻辑tp0-3/draft4始终不变。只停本轮starttime核验的进程树；本轮服务已收尾，不停止外部进程。

## 速度历史

所有原始轮次记录在speed-history.jsonl，库/指令/输入/响应/资源2秒采样各在轮次目录。

| 轮次 | ready_ms | 脚本判定 | 选择 |
|---|---:|---|---|
| baseline-r1 | 74036 | PASS | 观测/未采用 |
| device-repack-lock-r1 | 69997 | FAIL | 观测/未采用 |
| device-repack-lock-r2 | 68703 | PASS | 当前采用 |
| eager-fp8-meta-r1 | 74155 | PASS | 观测/未采用 |
| first-forward-profile-r1 | 72157 | PASS | 观测/未采用 |
| profile-r1 | 74780 | PASS | 观测/未采用 |
| warmup-profile-r1 | 74512 | PASS | 观测/未采用 |
| worker-profile-r1 | 74015 | PASS | 观测/未采用 |

失败/无收益项保留：提前只初始化FP8尺度/bias，ready74155无明确收益，已回退；device-repack-lock-r1 ready69997，但FP16-small自适应归约选了NCCL而baseline选custom，蛇在1042字符处不同，无乱码且usage相同，该轮不采用。r2实际归约选择与baseline相同，输出全部一致。未强制修改自动通信策略；该策略本来可能跨启动选择不同浮点归约路径，不能承诺所有跨重启输出必然字节相同。

## 重放与回退

门禁+一次全矩阵+自动收尾：

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2
/home/sy/miniconda3/envs/fastllm5/bin/python3 -B tools/qwen38_27b_load/run.py unique-new-label --physical-gpus 5,6,7,8,9 --reference /mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/qwen38-27b-load-speedup-20261005/baseline-r1
```

省略physical-gpus自动择组0-4→5-9；忙返回3，不杀任何他人进程。部署常驻入口见tools/qwen38_27b_load/deploy.py。CPU只编SM75 cache与make-j36 fastllm_tools，不重跑cmake ..，运行/排队期间不重建库。

当前版完整源/库/diff/hash快照best-device-repack-lock/；本轮前原已验证Qwen4库保留baseline-snapshot/；候选锁改前pre-device-repack-lock/。回退仅恢复确切源文件/库，核对SHA，不checkout HEAD丢其他改动。

## 验证边界

本轮完成真机API四场景和DFlash/缓存可用性，保留max_batch8并执行原预热覆盖；没有另做八请求并发压力、长时稳定、所有prompt、全数值logits对照、实机网页UI或远程CI。资源采样2秒，可能遗漏更短峰值。对通信路径一致的候选通过字节核对，不声称跨自动归约路径的位一致性。

## 本地版本控制
性能改动已提交e3b92d0c（并行准备多卡FP8重排布局）；原Qwen4代码提交da5c8955、其验收交接62050e70。本轮观测/门禁验收入口和报告另作后续本地提交，提交列表以git log为准；未推送/合并/改写历史。
