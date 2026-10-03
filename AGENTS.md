# 项目技能

## Skills

### Available skills

- git-commit-zh-split: 当用户要求提交代码、整理提交、准备 commit、拆分 commit、push，或指定提交与推送规范时使用。默认使用中文提交信息，将差异较大的改动拆分为多个提交；推送前先执行 fetch、stash、rebase、stash pop，再 push。 (file: /home/tf/codexworkspace/fastllm3/fastllm/.codex/skills/git-commit-zh-split/SKILL.md)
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

