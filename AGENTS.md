# 项目技能

## Skills

### Available skills

- git-commit-zh-split: 当用户要求提交代码、整理提交、准备 commit、拆分 commit、push，或指定提交与推送规范时使用。默认使用中文提交信息，将差异较大的改动拆分为多个提交；推送前先执行 fetch、stash、rebase、stash pop，再 push。 (file: /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/.codex/skills/git-commit-zh-split/SKILL.md)
- fastllm-triton-ops: 当需要在 FastLLM CUDA 后端添加、扩展、调试、验证或测速 Triton 生成的算子时使用，覆盖 Python 编译服务、cubin 缓存、C++ fallback 接入和验证流程。 (file: /root/github/newgit2/fastllm/.codex/skills/fastllm-triton-ops/SKILL.md)

### How to use skills

- Discovery: 上面列出的 skill 是当前仓库可用的项目级 skill。
- Trigger rules: 当用户直接提到 skill 名称，或请求明显匹配 skill 描述时，必须使用对应 skill。
- Missing/blocked: 如果 skill 文件缺失或无法读取，简短说明后继续采用最佳替代方案。
- Context hygiene: 先读 `SKILL.md`，只在需要时再加载更多上下文。

## 构建 / 编译（强制，用户 2026-09-28 指定）

- 构建/编译必须使用 **36 线程**（`-j36`），必须把 CPU 完全利用满。
- **只需要 SM75**：必须显式设置 `-DCMAKE_CUDA_ARCHITECTURES=75`。
  （实测：不设置时 CMake 会为全部架构生成 CUDA 代码，编译极慢；设置后 `CMakeCache.txt` 应为 `CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`。）
- 标准命令：
  ```bash
  cd <build-dir>
  cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..   # 其余选项沿用既有 CMakeCache
  make -j36 fastllm_tools
  ```
- 校验：日志 `[100%] Built target fastllm_tools`、`grep -ci 'error:' <log>` = 0；编译期应有数十个编译子进程（`ps -eo comm | grep -cE '^(cc1plus|nvcc|ciccu|cicc)$'`），若接近 1 说明没吃满线程。
- 同一 build 目录同一时刻只允许一个构建；起构建前先查是否已有 make 在跑。

## 跑前判定（强制，用户 2026-10-03 指定）

- **任何实机跑之前，必须先判定"本次要验证的东西能否提前复现"**；判定结论与依据必须写在当轮汇报里。
- **能提前复现的，必须用提前复现**：T0 = store 级探针（无 GPU、秒级，见 `evidence/tools/`）；T1 = 压缩配置短跑（`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB` 压小 ⇒ 死点 token = 设定 MiB × 512，配合 `FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL` 与 `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB`，1~2 分钟）。
- **禁止**为了调试/定位/回归去跑 147456 / 256000 这类长跑（浪费机时与电）。
- 长跑（真实配置完整跑）**只允许用于最终验收，且只允许一次**；若验收失败，先回 T0/T1 复现定位，不许直接再跑一次长跑。
- 详细配方与来历见 `/mnt/nvme/LLM/0925/EXPERIENCE.md`（`死点可前移公式` / `死点压缩配方` / `分层测试策略`）。
## 固定目录规范（强制，用户 2026-10-13 指定）

- **构建目录固定为** `/mnt/nvme/LLM/0925/build`。所有 CMake build tree、编译产物和构建临时文件都必须位于该目录下；不得在 `fastllm` 源码目录或其他路径创建、复用构建目录。
- **日志目录固定为** `/mnt/nvme/LLM/0925/logs`。构建日志、服务日志、测试日志、监控输出、命令记录和验收报告等运行产物统一写入该目录或其子目录；不得把新日志写入源码树、`build` 或其他临时位置。
- **实机测试数据固定使用** `/mnt/nvme/LLM/0925/测试` 下的数据。实机测试的 prompt、样本、请求输入和基准数据必须从该目录读取；不得临时改用其他目录中的同类数据替代。
- **启用 SSD 缓存时，缓存根目录固定为** `/mnt/nvme/LLM/0925/SSD`。`--prefix_cache_dir` 以及其他 SSD/磁盘缓存路径必须指向该目录或其专用子目录（例如 `/mnt/nvme/LLM/0925/SSD/<run-name>`）；不得使用 `runtime`、`/tmp`、源码树、`build` 或项目外路径存放启用中的 SSD 缓存。
- 新建运行目录时应保留四个根目录的用途边界：构建只进 `build`，日志只进 `logs`，实机输入只从 `测试` 取，SSD 缓存只进 `SSD`。已有历史证据不迁移、不覆盖；后续命令和脚本按本规范执行。

## 行动留痕规范（强制，用户 2026-10-13 指定）

- **每一次行动都必须实时落盘留痕**：执行命令、读取或修改文件、构建、启动或停止服务、测试、监控、清理和失败退出，都必须在行动发生时写入 `/mnt/nvme/LLM/0925/logs` 下对应的日志或 `actions.jsonl`；禁止事后补记、补造、回填或凭记忆重建记录。
- **先记录、后执行**：涉及实机测试、构建、服务启动、缓存读写或任何会改变现场的操作，必须先落盘记录完整命令、工作目录、时间、分支/提交、构建目录、日志路径、GPU 映射、环境变量和预期结果，再执行；执行结束后立即追加真实退出码、停止原因、结果和资源收尾状态。
- **测试数据必须单独记录来源**：每次测试都要实时记录实际读取的 `/mnt/nvme/LLM/0925/测试` 文件路径、文件大小、修改时间、SHA256、编码或解析方式、请求/样本范围及生成的输入清单。禁止先运行测试再补记数据来源，禁止用未记录或其他目录的数据替代。
- **证据只认原始记录**：日志、命令记录、输入哈希、stdout/stderr、退出码和资源快照必须保留原始内容；失败、取消、中断、超时和未完成动作也必须即时记录，不得删除、覆盖或改写以后的历史记录。
- **记录失败即停止相关动作**：如果动作前的留痕写入失败、日志路径不可用、测试数据哈希无法取得或记录与实际命令不一致，必须拒绝执行该动作，先修复记录链路；不得执行后再补救。
## 请求观测任务：唯一权威入口（2026-10-17）

唯一方案、实现范围、验收合同与最新状态：

[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)

- 产品实现 checkpoint：`22611e85`；此前完整回退 checkpoint：`11aa3628`。最新交接文档以当前分支 HEAD 为准。
- 多模态追加图片导致前置文本误走 SSD 的 P0 已修复，受控短跑和用户真实图片请求均已验证。
- 原生推理速度显示的计数、计时和 Python callback 字段分离**尚未实现、尚未验收**；它是待继续工作，不能把多模态阶段的临时范围限制解释为永久取消速度修复。
- SSE 写出测速、reasoning/answer token 分账已按用户要求取消；不得再次要求 A/B 选择，不得自定义边界或伪造数值。
- 本轮仅文档交接；接手工作按新窗口用户指令和唯一方案第 12、14 节进行，不因读到旧说明自动构建、测试或重启。
- 完整原部署命令只在唯一方案第 13 节。保留原 SSD、原 r8 日志、GPU 映射和 8080 端口；直接提供命令，不改为包装脚本，不更换缓存现场。
- 服务状态必须重新只读检查。历史隔离服务停止、用户曾自行启动、当前检查未运行是不同时间的事实；不能混写。
- 禁止修改 `/mnt/nvme/LLM/0925/fastllm/master`、覆盖 `/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`、覆盖历史证据、reset、clean、push 或长跑定位。

当前源码与构建目录分离，构建时必须显式指定当前源码路径，沿用既有 Cache：

```bash
cd /mnt/nvme/LLM/0925/build/request-observability-20261016
cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
make -j36 fastllm_tools
```

任何动作先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl`，源码自审查完成后才构建，失败或预见性失败立即报告并停止，不重试同一失败路径；阶段结束保存中文本地 Git checkpoint。
