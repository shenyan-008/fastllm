# 交接：27B当前最快合格版（2026-10-05）

当前活动任务是Qwen3.8-27B-FP8+DFlash2，副本/mnt/nvme/LLM/0925/fastllm-tp5-pp2，分支feat/qwen38-tp5-pp2-mtp。当前采用raw-layer-overlap-r3 ready65106ms（原74036，同组74015，上版68703）；同库确认66202/65106均12请求PASS。当前lib SHA1d4869ecb5273e4e139f9882dc994539c7509e585d601ffe46f845cad98f410e。性能源码提交43bc2492，八并发入口bd18486b，最新HEAD用git log核对，不把旧HEAD当现状。

开工先完整读CURRENT_STATE.md/TASK_STATUS.md/EXPERIENCE.md的ERR/LIMITS.md及上级DATA_PROTECTION.md；用户“后续一律免批准”授权仍限任务范围。模型/mnt/nvme/Qwen/与草稿/mnt/nvme/z-lab/绝对只读，不能修改；其他项目/他人进程不可控制。用户允许子代理/联网，断网代理192.168.3.247:42049；上一批子代理有429，不盲重试依赖。会话cwd通常是项目上一级，相对路径带fastllm-tp5-pp2/。

成果以evidence/qwen38-27b-load-speedup-20261005/FINAL-RESULT.md、best-version.json、speed-history.jsonl及best-raw-layer-overlap4/manifest.json为准。较慢同层peer70056/单线程raw74020都拒绝，快照和失败诊断保留。已确认四线程raw63window/394tensor/23944232960B全接管，预算peak3937574912（4GiB limit）、Swap/CUDA/外部抢卡0；RSS微增详报告，不声称不变。

保持参考参数TP逻辑0-3、draft4、max_batch8、gpuratio.96、KV FP8、DFlash2、prefix_cachetrue、imagecache2g、NUMA27、servingwarmup1、lowgpu、8080。物理两组0-4/5-9，有任一卡计算PID/显存/利用率非零就等待。优先0-4，忙可5-9，始终进程逻辑0-4。实际PYTHONPATH必须本副本build-sm75/fastllm-defense/tools在前；fastllm5依赖不改。

实测重放：/home/sy/miniconda3/envs/fastllm5/bin/python3 -B tools/qwen38_27b_load/run.py 唯一新标签 --physical-gpus 5,6,7,8,9 --reference /mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/qwen38-27b-load-speedup-20261005/baseline-r1 --concurrent-check。只能走门禁脚本；它自动只SIGTERM该次已核验树。常驻部署：同Python -B tools/qwen38_27b_load/deploy.py [--physical-gpus ...]；未因交接留常驻服务。

构建：现有build-sm75/fastllm-defense，make -j36 fastllm_tools，仅cache里的SM75，不跑cmake ..。排队/运行中不重建或覆盖库。同库快照与实际进程maps/SHA要一致，不能错测原fastllm/build-fastllm副本。每次先写字段和四证据，改一处后真实测速+输出验收，再择优；无新信息不重复跑。

回退：43bc2492的完整父状态df30a235783bd31f37738f121ee2c98983efe993；精确旧model.cpp+044f21b6最佳库在step3-raw-overlap/prechange/，现成品源/库在best-raw-layer-overlap4/。不checkout HEAD抹其他改动。回退范围/过程/SHA验证按FINAL-RESULT.md执行；未获新破坏性要求勿整仓reset。历史未跟踪证据很多，不git add -A，不删证据，不push/rebase/合并master。

边界：同库两轮各4固定+8短并发，不代表长期或8路长混合/多模态/tool-call全场景。r2 FP32small自动选NCCL但固定输出相同，r3六选与基线一致；历史FP16选择不同曾有蛇差异，禁止强制策略掩盖。新读取线程只读独立range，模型map/回调仍串行按层；不能把thread_sum的file_io/merge/load_other当独立墙钟分解。

旧Qwen4 TP5×PP2 ready119758ms及库8372adbda...为历史，evidence/pp2-load-speedup-20261005/仍保留，不混用本轮SHA/预算/模型输入字符数。旧文档已存documents-before-raw-optimization/。
