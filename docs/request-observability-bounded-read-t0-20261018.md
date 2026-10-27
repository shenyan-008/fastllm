> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# B21 有界读流水 T0 阶段证据

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

上一轮有界读流水阶段结论（2026-10-18）
----------------------------------------

本轮只在 build/host-probes/b21-bounded-read-t0-20261018-r1 生成 CPU-only store 副本；生产源码未改，库仍为 ee86cd0c…51420。7 个 root 的内容/顺序/校验字节一致，工作线程峰值16，候选记录/队列峰值10/32。357523500 B root 四组冷缓存配对的中位数：基线 266.4425 ms，8读+8校验 266.1070 ms，差 0.1259%；无实用收益证据，不采用，不为此候选继续调参或补跑。

唯一联合验收在第29/32个进程停止，退出码1：中途取消的基线返回 ssd_read_cancelled、objects=1/hashes=0；探针错误要求失败后的部分输出完整配对，触发断言。候选中途取消及两侧损坏控制未执行，不能称整轮通过；原始记录保留。

初次 CMake 因未指定 SQLite 路径失败；核对原 build Cache 后复用 /home/sy/miniconda3/include 与 /home/sy/miniconda3/lib/libsqlite3.so，后台 make -j36 成功。独立探针 Cache 明确 CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75。未构建生产库、未部署、未启停服务、未启动监控、未用 GPU 或长请求。

计量纠正：7608.8ms/16=475.55ms、11604.8ms/16=725.30ms；旧文据此写成2.3s/1.2s墙钟不成立，累计忙时除线程数也不等于阶段墙钟。102400 token 达到20000 tokens/s需要总恢复≤5.120s；门槛不变，最新生产测量仍为9252.266ms/11067.559 tokens/s，本轮没有新生产测速。

现场：此前沙箱不可见不能证明宿主退出；后续宿主快照曾见77808/8080。最近真实宿主核对无服务/监控、8080无监听；本轮没有启停，退出原因未知。不能开始新版本实测。

原始证据：/mnt/nvme/LLM/0925/logs/b21-bounded-read-t0-20261018T104603Z/（原stdout/stderr、run_joint_suite.py、t0-pipeline.patch）；本阶段分析：logs/b21-ledger-20261018T112102Z/read-pipeline-closeout.json。
输入：测试/b21-bounded-read-t0-20261018-r1/manifest.json，SHA256 960afb44a75cc43c6fda9bcba4722748ee784a30c2d975410799fe6c957f94e1；隔离缓存SSD/b21-bounded-read-t0-20261018-r1。

用户现已明确要求继续；下一项为 ledger 发布准备，保留单批原子提交，最小改动后做一轮完整联合T0。不自动启停/部署；阶段性汇报、中文本地提交，不push。
