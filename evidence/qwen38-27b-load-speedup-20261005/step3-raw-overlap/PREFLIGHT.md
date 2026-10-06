# 第三轮：有界下一层原始FP8读取与当前层上传重叠

采用条件：ready严格低于当前68703ms；四API内容/usage/finish与baseline-r1一致；自动归约选择、DFlash、prefix、内存/错误/外部抢卡门禁合格。

路径：model.cpp组读取所有worker join之后、OnWeightLoadGroupFinished之前Start下一层；下一组读取前Join。当前Qwen35 dense64层按priority100000+layer串行；只下一组priority恰好加1且仍decoder、单mapped源/FP8目的/有scale的真实F8_E4M3张量入队。不预取lm_head、draft、视觉、embedding、scales/BF16，LoRA/AWQ/MoE不启用。
约束：现有转换/scale、权重合并/map、回调、TP布局、GPU上传、FP8重排/采样/通信完全保留；后台只独立pread精确文件范围，无模型map写入。每次全部有向GPU路径不受本轮触碰。
内存：只一层窗口，上限512MiB，真实最大382730240B；每项先TryAcquire原4GiB预算，预算不足不等待而回原读法，Take转移lease到原worker，不双重计费。CPU原始buffer只转移一次指针，原scaled FP8 reader接管，不增加拷贝；未用/失败buffer先free再释放lease。每组Join/清空后才预取下一组，lm_head前清空，不抬高既有3937574912B预算峰值。GPU新增分配0。窗口与当前层raw相加最大766593088B；RSS/Swap实测验收。
离线：offline-result.jsonl首/中/末层range pread与原fread全部memcmp0；读时间154.344/176.672/196.869ms，当前stream_layer均值227.649ms，值得端到端验证，不用微基准声称部署收益。元数据全覆盖后续63层394张量/23944232960B，预计真实计数应匹配。物理I/O delta0.278GiB说明原样本主要页缓存，吞吐绝非冷盘保证。
契约：先红（缺实现）再绿；精确offset/name匹配、其他scale不得误消费、一次接管、8线程竞争只有一owner、窗口/4GiB gate、重复key/zero、shortread回退、未Join禁止消费、销毁Join并回收；普通及ASan/UBSan均PASS。TSan未执行。本轮probe/header第一次编译漏set头已诊断修复，未投入服务。
成熟来源：同根RESEARCH.md与research/固定NVIDIA/SGLang/vLLM第一手快照；有限窗口/可取消生命周期。与已失败全文件/64MiB窗口预读不同：仅下一层实际FP8字节，CPU指针所有权复用，不另起全模多线程扫描。
回退：prechange/src/model.cpp和prechange/libfastllm_tools.so（044f21b6），当前HEAD df30a235；新增header/test保留在拒绝快照后从采用工作区移除，无git历史改写。清理限本轮自有服务SIGTERM。所有速度由run.py追加history，慢/错误版本拒绝。

读取字段：ready；load及file_io线程累计；layer raw prefetch windows/read/adopted/read_us/join_wait/errors/skipped/max_window；upload/split bytes/count不变；budgetpeak<=3937574912，RSS/Swap/GPU峰值；自动归约6项；四请求字节+usage+finish；prefix6144、DFlash正接受；实际maps/SHA；自有进程清理。运行标签raw-layer-overlap-r1，物理5-9，reference baseline-r1。

## r2：只替换读取线程并发
上一轮63窗口/394接管全部命中却74.020s变慢拒绝；read_wall20.344s/join_wait8.108s提供明确诊断。r2只把同层读任务分到4线程（协调线程也读，新增3），一个window/budget/zero-copy/回调顺序不变。单window每range仍只一次，局部原子index发任务，无共享FILE位置。线程创建部分失败时已启动线程与协调者仍可完成全部范围；Clear先取消未发任务再join所有reader，然后释放额度。预取器默认仍1，当前denseFP8调用显式4。
离线真实同一工具头的4线程首/中/末68.7872/71.5689/72.9754ms，bytesmemcmp0/window预算382730240不变/额度最终0；契约扩展4线程多范围全部PASS。运行标签raw-layer-overlap-r2，--concurrent-check默认关闭、本轮显式追加8请求；仍要完整四输入+8并发与baseline reference一致并ready<68703。

## r3确认理由（同代码，不重复空跑）
r2 ready66202ms与前最佳68703差2501ms，四固定+8并发全部字节/usage/finish通过，原4GiB预算peak3937574912保持；63window/394tensor全覆盖，join_wait54155us。FP32 small自动策略与reference不同（NCCL/custom），已验输出仍相同；不强制策略掩盖差异。单次约3.64%改进可能接近现场波动，需要确认吞吐收益可重复及不同auto选择下固定样本仍一致。r3同库1d4869ec...，物理5-9，baseline-r1 reference+8并发；读取ready/load/完整prefetch等待/六选择/12请求及资源，不编译/改库，不取新的额外参数。若新更快选择其速度；若确认不能低于68703，则只记录r2为单轮更快且审慎回退，不宣称稳定提速。
