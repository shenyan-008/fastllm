# TP5 × PP2 部署提速交接（2026-10-05最终）

先完整读CURRENT_STATE.md、TASK_STATUS.md、EXPERIENCE.md的ERR及LIMITS.md；根DATA_PROTECTION.md保护模型目录永不写入。当前任务授权见本副本LIMITS.md，用户允许本任务后续免逐次批准、联网调研与子代理；GPU有占用仍只等待，绝不控制他人进程。

本轮部署提速完成：ready119758ms；最快合格库SHA `8372adbda666a282f8d6c7ea2afc35322aad38c3771104d7beac99810f5524c1`，位于build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so。分支feat/qwen38-tp5-pp2-mtp，HEAD仍d39c5fab，未提交改动存在，不reset/checkout HEAD。

完整成果/源码位置/每轮速度/命令/回退/未验证范围全部落evidence/pp2-load-speedup-20261005/FINAL-RESULT.md；本轮best-version.json与best-final-stable288/manifest.json是唯一当前成品入口。旧20261004提示词/旧文档属于历史，不能当当前库或现状。

启动只能用tools/tp5/run_snake_test.sh或其他已约定自带门禁脚本；显存/利用率/计算PID任一非零就等。实际库从本副本PYTHONPATH加载；fastllm6环境锁定；SM75 cache已设置，不跑cmake ..，构建make -j36 fastllm_tools。排队/运行中禁止重建或替换库。

原锁定命令evidence/pp2-deploy-locked/20261004-015233/locked-command.sh保持TP5×PP2/GPU0-4+5-9、MTP1、8K、低显存、chunk128、FP8 KV、cuda_slab0。验收脚本长输入reference为evidence/pp2-load-speedup-20261005/arena64-20261005-r1；该版速度较慢拒绝，但参考内容完整PASS，不能混为采用库。

最终三请求及可靠性：蛇输出与fix-verify逐字节一致/usage17-529-512，中文short391，prompt.txt严格GBK8000token预填充回显与参考逐字节一致/usage8000-8012-12；主机budgetpeak1481068544不变/Swap0/CUDA0/外部抢卡0；只SIGTERM自有进程已排空，未留常驻服务。

原项目剩余k2/4/8、真正跨请求流水线和SSD集成仍未在此任务完成。旧交接历史在evidence/pp2-load-speedup-20261005/documents-before-final/AGENT_HANDOFF.md；所需其它历史证据照原路径保留。
