> **【P0 硬规则·2026-10-30 用户指定】当前文件夹 ≠ 干活的工作区，禁止混用**
>
> - **当前文件夹** = 会话工作目录 = `pwd` 的结果 = `/mnt/nvme/LLM/0925`。
>   用户说“当前文件夹 / 这里 / 放这 / 备份到当前文件夹”，**一律指它**。
> - **干活的工作区** = `/mnt/nvme/LLM/0925/worktrees/master-merge-20261027T221839`，**只用于改源码**。
> - 两者是不同目录，**不得互相替代**；不确定时先执行 `pwd` 并写明判断依据，再动手。
> - 备份、临时文件、用户指定“放当前文件夹”的任何东西，**一律落在 `/mnt/nvme/LLM/0925`**。
>
> 已发生事故（登记，不隐瞒）：2026-10-30 备份先放 `logs/`、再放 worktree，两次都不是当前文件夹；
> 原因是把“工作区”误当成“当前文件夹”，且未先确认。**再犯即 P0 违规：立即停止、保留现场、上报。**

> **【硬规则·2026-10-30 用户指定，最高优先级，覆盖下方一切旧授权】唯一允许的源码写入位置**
>
> 所有源码、头文件、构建脚本的修改，**只能**在：
> `/mnt/nvme/LLM/0925/worktrees/master-merge-20261027T221839`
> 分支：`feat/p0-s04-multiconcurrency-fix-20261028`
>
> 禁止：
> - 在 `/mnt/nvme/LLM/0925/fastllm`（主检出，分支 feat/inference-per-second-status-20261020）修改任何文件；
> - 在其他任何 worktree 修改源码；
> - 执行 checkout / switch / merge / rebase / reset / clean / push；
> - 移动或改写 `master` 引用（基线 `2100eff37f6b098865d5b4ae2becfac8525a773b`）。
>
> 允许在其他位置写的只有三类：`/mnt/nvme/LLM/0925/logs/` 下的证据与 RUN 记录；
> `/mnt/nvme/LLM/0925/p0-s04-audit-control-*/` 下的范围与决定文件；本 AGENTS.md 自身。
>
> 违反即越权：立即停止、保留现场、上报用户。

## 落盘文件是唯一交接依据（强制，用户2026-10-22指定）

- 主AI与子AI、不同窗口或不同会话之间，**只以已经落盘且SHA可核验的文件交接**；聊天、自评“已完成/PASS”、工具窗口文字、记忆和START声明不能代替文件证据。
- 执行AI必须实时落盘完整命令/环境/输入与源码SHA、修改前后diff、原始stdout/stderr、退出码、逐case expected/actual、原始事件、失败/取消/超时、资源余额和未决项；先actions fsync后执行，记录失败停止相关动作，不补造历史。
- 每次修正用全新排他RUN和revision，输出/证据标签排他，禁止覆盖旧RESULT、测试证据、日志与失败。不可恢复的历史证据必须明确列为损失，不重演冒充原记录。
- 每次交接必须有HANDOFF-INDEX.json：列任务/卡号/revision、真实状态、全部必需产物路径/大小/SHA、未做/失败/未决、下一步及授权范围；附RESULT、ACCEPTANCE、逐case原始证据、MANIFEST和完整FINAL-REPORT。
- 主审只按交接清单读取并核验实际文件、SHA、前置门禁和原始结果；文件缺失、SHA不符、case缺失/跳过或证据不足不得放行。子AI最终聊天只提供HANDOFF-INDEX路径和SHA，不用聊天补充文件里没有的结果。
- 自评PASS不等主审放行。S01 revision3现已由独立主审落盘ALLOW_S02（见最新门禁GATES.json及其决定SHA），只允许下一位按V2-S02做源码/静态CPU契约；S02未实施/审查，S03及构建/服务/模型/GPU仍未放行。旧revision1/2拒绝记录作为历史保留。
- 本规则只确定交接和验证纪律，不扩大任何源码、构建、服务、模型或GPU运行授权。性能/正确性/生产状态分开，未验证明确写未验证。

> **说明（2026-10-30 用户指示）**：请求观测合同已移出本文件，原文见 /mnt/nvme/LLM/0925/fastllm/docs/request-observability-contract-20261016.md；历史交接横幅、S01-S04 阶段门禁、换AI交接与监控到期记录已删除，原文保存在 /mnt/nvme/LLM/0925/AGENTS.md.worktree.before-abtrim.20261030-2048.bak（只读）。

## Skills

### Available skills

- git-commit-zh-split: 当用户要求提交代码、整理提交、准备 commit、拆分 commit、push，或指定提交与推送规范时使用。默认使用中文提交信息，将差异较大的改动拆分为多个提交；推送前先执行 fetch、stash、rebase、stash pop，再 push。 (file: /mnt/nvme/LLM/0925/fastllm/.codex/skills/git-commit-zh-split/SKILL.md)
- fastllm-triton-ops: 当需要在 FastLLM CUDA 后端添加、扩展、调试、验证或测速 Triton 生成的算子时使用，覆盖 Python 编译服务、cubin 缓存、C++ fallback 接入和验证流程。 (file: /root/github/newgit2/fastllm/.codex/skills/fastllm-triton-ops/SKILL.md)

### How to use skills

- Discovery: 上面列出的 skill 是当前仓库可用的项目级 skill。
- Trigger rules: 当用户直接提到 skill 名称，或请求明显匹配 skill 描述时，必须使用对应 skill。
- Missing/blocked: 如果 skill 文件缺失或无法读取，简短说明后继续采用最佳替代方案。
- Context hygiene: 先读 `SKILL.md`，只在需要时再加载更多上下文。

## 构建 / 编译（强制，用户 2026-10-21 更新）

- 从下一次新启动构建起，全部构建/编译统一默认使用 **30 线程**（`-j30`）；覆盖旧 36 线程和“必须把 CPU 完全利用满”的要求，为其他项目和服务保留资源。已经启动的构建按原配置继续，不因本次规则变更中断。
- **只需要 SM75**：必须显式设置 `-DCMAKE_CUDA_ARCHITECTURES=75`。
  （实测：不设置时 CMake 会为全部架构生成 CUDA 代码，编译极慢；设置后 `CMakeCache.txt` 应为 `CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`。）
- 标准命令：
  ```bash
  cd <build-dir>   # 必须为 /mnt/nvme/LLM/0925/build 下新建的命名子目录
  cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm   # 其余选项参照已核验配置
  make -j30 fastllm_tools
  ```
- 校验：日志 `[100%] Built target fastllm_tools`、`grep -ci 'error:' <log>` = 0；保存编译并发与系统负载快照，核对使用 `-j30`。不要为了吃满 CPU 提高并发或叠加构建；编译器子进程数不等于 make 的 job 数。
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
