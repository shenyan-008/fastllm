# 部署加载提速：最终交付（2026-10-05）

本轮测试中最快且通过全部真实请求验收的成品是 **119758 ms（119.758 秒）**。当前运行库就是该版本，SHA256：`8372adbda666a282f8d6c7ea2afc35322aad38c3771104d7beac99810f5524c1`。

相对交接最快235884ms，省116126ms（49.23%）；相对最初414020ms，省294262ms（71.07%）。每个语义候选只有一次有效完整实测，数字不是多轮中位数，也不声称未探索方案的全局最优。

## 成品位置与实现

- 唯一源码副本：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2`。
- 分支：`feat/qwen38-tp5-pp2-mtp`；HEAD仍`d39c5fab`，本轮未提交、未改Git历史、未push/master合并。
- 当前库：`build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so`。真实进程maps和库前后SHA均已核对。
- 当前源码：Qwen4 HF合并规则按完整输入名查索引，保留规则顺序和全部合并条件；按(device,层)的288MiB竞技场；Qwen4 TP加载组先建输出/MTP节点，合并输入载荷立即释放，join后再删节点，处理旧unordered_map并发结构修改缺口。
- directMemory、非借用源权重约束未放宽，原始模型只读。
- 默认关闭计时保留；FASTLLM_LOAD_TIMING=1才计时。主摘要中的load_other是旧混合残差（墙钟减线程累计），并行后可为负，不代表未归属墙钟，不用于收益分析。detail/us为线程累计、可能嵌套，不能与墙钟相加闭合。

## 真实验收结果

证据目录：`evidence/pp2-load-speedup-20261005/final-stable288-20261005-r1/`。

- snake：写一个贪吃蛇，贪婪、512输出；1560字符UTF8字节与`snake/fix-verify`完全一致，usage17/529/512，finish_reason=length，内容SHA26f841a309f64d3cbd1f61218381e85326087e0e7284b53ca935db8481639196。
- short：固定“只输出结果：17乘以23等于多少？”，返回391，usage24/27/3，stop。
- long：只读`/mnt/nvme/LLM/0925/测试/prompt.txt`，严格GBK解码，源SHA3374356b160d51116578159403702246083b07d175541564dcab554ae763a890；截取12155字符、含模板8000输入token，64输出上限；实际8000/8012/12，stop，中文校验句19字符，内容与已验参考逐字节一致。
- 主机预算峰值1481068544B，与交接基准相同，4GiB硬预算不变；RSS峰值9113964KiB（完整JSON）；本服务Swap0。
- 10卡采样显存最高10723MiB，CUDA/加载错误0、外部计算抢占0、采样错误0。
- 只对本轮已核验进程树发SIGTERM，remaining_owned_pids=[]，服务已退出。

## 每轮速度历史

只追加原始历史：`speed-history.jsonl`；当前选择：`best-version.json`。

| 版本 | ready_ms | 判定 | 选择 |
|---|---:|---|---|
| arena16-handoff | 235884 | PASS_HISTORICAL | 当轮采用；现由最终版替代 |
| baseline16-20261005-r1 | 未启动 | FAILED_PREPARE | 不采用 |
| baseline16-20261005-r2 | 234873 | FAIL | 不采用 |
| arena64-20261005-r1 | 238318 | REJECTED_SLOWER | 不采用 |
| merge-index16-20261005-a1 | 137059 | PASS | 当轮采用；现由最终版替代 |
| merge-index64-20261005-a1 | 124187 | PASS | 当轮采用；现由最终版替代 |
| final-stable64-20261005-r1 | 127493 | REJECTED_SLOWER_PENDING_SAFER_OPTIMIZATION | 不采用 |
| final-stable288-20261005-r1 | 119758 | PASS | 最终采用 |

`baseline16-r1`是准备阶段tokenizer返回BatchEncoding时误计字段数，未启动服务；`baseline16-r2`短题32token被解释文本截断、未跑long，属于部分验收，不等于模型故障。原始响应与错误记录保留。无索引64MiB慢版238318ms拒绝；索引移除瓶颈后组合64/288各自经过独立实测，不能沿用前次结论。

## 重放（固定配置，自带门禁）

只编SM75，不重跑cmake：

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2/build-sm75/fastllm-defense
make -j36 fastllm_tools
```

最终版重放验收（需换唯一标签，任一卡有显存/利用率/计算PID就退出3并等待）：

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2
TP5_RUN_EVIDENCE_ROOT=evidence/pp2-load-speedup-20261005 bash tools/tp5/run_snake_test.sh replay-unique-label evidence/pp2-deploy-locked/20261004-015233/locked-command.sh --long-reference /mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/pp2-load-speedup-20261005/arena64-20261005-r1
```

入口使用fastllm6和本副本的构建包，TP5×PP2/GPU0-4+5-9、MTP1、8K、低显存、chunk128、FP8 KV、cuda_slab0保持锁定。此脚本验收后自动收尾；交付是可运行成品，未保留常驻服务。测试器记录2秒GPU/RSS/diskstats采样，不会kill他人进程，不覆盖已有轮次。

## 快照与回退

- 最终完整源码/库/diff/SHA：`best-final-stable288/manifest.json`。
- 本轮之前竞技场16已验证版：`baseline-arena16/manifest.json`。
- 中间成功及慢版均保存独立快照，不删历史。
- 可回退提示：仅从相应`sources/<原路径>`恢复指定文件与对应lib，并核对manifest SHA；不能git checkout HEAD抹掉本轮前的未提交竞技场/计时改动。运行中不得重建/替换库，回退也要等自有服务退出。

## 验证范围与未执行

SM75/j36完整fastllm_tools构建通过；索引红绿/共享规则順序/75047真实名候选列表0差异、节点结构红绿/及时载荷释放/join后清理/MTP预建和独立规则输出顺序通过；真实API三请求通过。

TSan编译通过但运行因`unexpected memory mapping`无法完成，未取得race detector绿报告；资源2秒采样可能漏短峰值。没有实机网页UI或CI远程流水线，本引擎测试对象为实际API；没有推理数值全量/所有prompt或其他部署形态验收。节点结构修复限定当前Qwen4 TP流式加载，每个输入仅一合并规则，未声称全引擎无并发问题。

未安装依赖、未修改模型/其他项目/他人进程、未改部署默认并发/采样参数、未关闭MTP、未重测已有最初基准、未提交或推送。TP5×PP2原项目k=2/4/8、真正跨请求流水线和SSD集成仍不是本轮范围。
