# 最终16K唯一验收跑前判定

用户目标：「SSD不应该影响缓存,不应该让用户干等」。SSD全程后台并行保存，GPU/RAM为热缓存，本地缺失后后台读取，请求不等盘。

产品基准 `d255fcb4`，库SHA256 `96d580d4150e7f72f7a8b77046b896bb5425aa39bb15fd9c83f158ae94ca48fa`。8192压缩组 `unify-matrix-20261006-r5-hot-tiers` 27/27门全过，off/on和重复logits差0，512-token输出和重启输出一致，真实spill/restore触发。独立磁盘审计通过12 roots/158 blocks，无不可读引用。未改变产品或重建库。

T0已覆盖页池LRU/pin/子节点保护；T1已覆盖真实CUDA状态和输出。但历史3.940秒窗口属于16K重启读回，4.8K压缩组不能替代，必须最终真实16K一次测量。该run不是定位或回归长跑。

语料来自冻结worktree的 `t1-verify-b1b-20261005/request-body.json`，仅只读复制到本工作仓库。SHA256 `4de6ff721dfe21137b294a2bc606ac50481aee46b2444402fe5f288e63ea8a29`，16009-token输入、最多128-token输出；历史两次请求完全相同，最终A/B保持字节一致。旧脚本误指的ledger-l2async语料为16012-token，不能代表该历史样本。

仅一个新run `build-fastllm/ssd-throughput-v4/final16k-20261006-r1`，页池32768，GPU5–9，默认auto后台恢复和产品默认collective，不强制never，不人工等预热。off/on/restart三阶段；16K不强制spill事件（由8192组已证明）。保留输出、缓存命中、后台读取、drain与延迟/采样门禁。

同一次run的重启首请求增加Nsight CUDA trace，使用cudaProfilerApi包围请求，不重复跑机；同时保留100ms nvidia-smi采样。CPU perf采样关闭，避免环境权限限制。CUDA timeline只能补充当前运行的精确活动间隙，历史X=3.940秒来自GPU利用率采样，两者口径分别报告。

若最终验收失败，不重跑这个run，不再使用另一个16K目录重试。日志、JSON、采样、profile和缓存保留。资源门禁要求GPU每卡used≤256MiB、free≥15000MiB，MemAvailable≥12GiB；不会打满显存/内存。

当前X=3.940秒，对应新Y尚未测。GPU5–9已空闲；无待用户拍板事项，目标内行动已授权。
