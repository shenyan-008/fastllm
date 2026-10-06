# A/B 参照构建结果（2026-10-01）

- 参照源码：提交 `5e81c371`（"消除清单修复引入的 30ms：只引用对象的逐条 SQLite 查询改为批量校验"），即
  当年 A/B 基线所对应的**源码状态**。
- 构建：worktree `/mnt/nvme/LLM/0925/fastllm-ab-ref`、独立 build 目录、
  `cmake -DCMAKE_CUDA_ARCHITECTURES=75 -DUSE_CUDA=ON -DUSE_NUMAS=ON ..`、`make -j36 fastllm_tools`。
  `cmake_exit=0`、`make_exit=0`、Built target=1、`error:` 0。
- **参照库 sha256**：`48389f70510025b54dac40e1ad9dda7d9f154149713c454e00ad0b7fde83a87a`
- **与历史基线 `2486388a…` 不一致**（如实记录）：说明本项目的构建**不可逐字节复现**（编译器/时间戳/路径等）。
- **因此本参照库的定位**：**"同源码参照版"**，只能用于**同机交替对比**（证"改完是否真的更快"），
  **不能**声称"找回了当年的那把尺子"，也**不能**把它当作 `2486388a` 使用。
