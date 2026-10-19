# 用户自行部署与实测：最新构建入口（2026-10-19）

此处仅提供命令，助手没有执行它，也没有再启停服务。当前已存在服务110577/8080，须由用户自行停止；入口遇占用会退出，不杀进程、不换端口、不重启或回退。

```bash
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  /mnt/nvme/LLM/0925/fastllm-b21-adoption-view-20261019/docs/request-observability-user-deploy-direct-20261019.py
```

该入口使用且只使用最新构建：`/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019`，`PYTHONPATH=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tools:...`，`LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tools/ftllm:...`，colorizer也位于最新build/tools/ftllm；源码运行时代码d380bf35fde1ea5e535041161ec2f731ea437adc，库完整SHA256=`85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1`。本轮后续文档提交不改变产品代码，因此不再次重编。入口先核验此库SHA，不符就退出，不使用旧安装目录或fallback。缓存tmp/CUDA/Triton/XDG目录均在最新build；SSD缓存根不变。

启动启用`FASTLLM_PREFIX_CACHE_DIRECT_IO=1`，模型/TP0–3/draft4/fp8 KV/端口/SSD根等沿用原完整命令。用户执行后新建logs/b21-user-direct-<UTC>/，单次启动服务并每2秒监控3600秒；核验实际映射库、direct环境/启动标识、8080 PID和KV818688。ready只读GET /v1/models，绝不发送生成/性能测试请求，实测只能由用户发起。失败退出并保留原始日志，不自动重试/回退/清缓存/GPU复位。

冻结的完整shell启动命令、环境、监控和ready原文在相邻JSON包`request-observability-user-deploy-direct-20261019.json`的files.launch.sh/monitor.py/readiness_once.py以及deployment_config内；入口为所有用户动作实时追加actions.jsonl。用户部署后监控实际命令和PID打印到终端并保存在新run/service-pids.json，无须再另起一套监控。

静态核验仅包括Python语法、生成bash -n和文件存在/路径检查，没有实际运行此部署入口。所有相关文档/证据留痕见[当前现场](request-observability-current-state-20261019.md)、[操作台账](request-observability-actions-ledger-20261019.md)、[完整证据清单](request-observability-physical-direct-evidence-20261019.json)。
