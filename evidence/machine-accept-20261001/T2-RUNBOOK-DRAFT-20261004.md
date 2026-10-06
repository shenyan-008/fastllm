# T2（256K 唯一一次验收）RUNBOOK 草稿

- 日期：2026-10-04（跑中起草，**未提交**）
- 状态：**草稿**；所有"⬜ 待办/待拍板"项未完成前不得开跑
- 依据：`ONE-RUN-CONTRACT.md` §1（八门）/§5（T2 口径与前置）/§8（批0 修订）
- 事实/推断分离：每条标注「已验证」或「（投影）」；未读到的一律写"未取得"

---

## §1 口径对照：合同要求 × 包装器默认值

| 项 | 合同 §5:59 要求 | 包装器默认（`run_one_session.sh`） | 差异 |
|---|---|---|---|
| `--interval` | 256 | `ONE_SESSION_INTERVAL:-256` ✅ | 无 |
| `--final-tokens` | 256000 | `ONE_SESSION_FINAL_TOKENS:-256000` ✅ | 无 |
| `storage_version` | 4 | 驱动硬传 4 ✅ | 无 |
| `SSD_HOST_LIMIT_MB` | **2048** | `SSD_HOST_LIMIT_MB:-0`（＝**不设置** ⇒ 引擎自动 clamp(可用内存−4GiB, 2048MiB, 8192MiB)） | ⚠️**有差异** ⇒ 见 §4 拍板项 1 |
| GPU pin | **用默认（不设 `FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB`）** | 包装器不设 ✅ | 无（注意：T1 配方用过 `=29`，**T2 绝不能带**） |
| `FASTLLM_PREFIX_CACHE_SELFCHECK` | 1 | 包装器 `export ...:-1` ✅ | 无 |
| `--disk-gb` | 未在 §5:59 写死；`run-dir` 需磁盘余量 ≥60 GB | `ONE_SESSION_DISK_GB:-128` | 见 §2 容量投影 |
| `--traffic` / `--concurrency` | 未在 §5:59 写死 | 16 / 3 | T2 的"正式口径"按此默认 |
| `--final-250k` | §5 checklist 要求 `--cpu-green` 生成冻结 manifest | **包装器不传该 flag**（已验证：阶段 1 命令行无它） | ⇒ 不会被 `require_prerequisites` 硬卡；但与 §5 checklist 精神冲突 ⇒ 见 §4 拍板项 2 |

---

## §2 前置检查清单（逐项 + 现状）

| # | 检查项 | 判据/来源 | 现状 |
|---|---|---|---|
| 1 | 冻结 manifest 现场一致 | `make_baseline_manifest.py --check <manifest>` ⇒ `BASELINE OK` | 当前 HEAD `39f5e862` 时 ✅；**改动 #1~#5 提交后必须重冻并重新 `--check`** |
| 2 | `run-dir` 不存在（绝对路径） | 包装器用 `$PWD/...` 绝对路径 | ⬜ 开跑前确认目标目录不存在 |
| 3 | 磁盘余量 ≥60 GB | 合同 §5:56 | ✅ 已验证：`/mnt/nvme` 1.6T 可用（`df -h`） |
| 4 | 唯一日志名（不复用旧文件） | 合同 §5:58 | ⬜ 用新 tag（建议 `t2-256k-a1`）+ `date` |
| 5 | 编译完成、库＝冻结指纹 | 合同 §5:61 | ✅ 库 sha `fe2105529d9c57cf476d89bab6b644f6e95a9c35aeb9029ea256927ffda39d94`（本批只改 Python/shell，未动源码） |
| 6 | CPU 全绿（`--cpu-green`） | 合同 §5:61 | ❌ **未满足**：CPU 套件 5/6，红#2 `packedReadReuse`；故 live manifest `prerequisites_all_pass=false`（已验证） |
| 7 | 输出一致性脚本 `--help` 正常 | 合同 §5:60 | ⬜ 未核 |
| 8 | GPU 组空闲（R6） | `nvidia-smi --query-compute-apps` + GPU5–9 显存 + 8081 + `pgrep -x ftllm` | ⬜ 开跑前必查；**他人进程只报告不处置** |
| 9 | 门④ 两层判据脚本已就绪 | `ssd_output_ab.py`（D6 两层）+ `--gate4-sample-min 300` | ✅ 已落地（sha `c1bc7ff7…`，自检 11/11） |
| 10 | 门⑤ routeb 探针可用 | 包装器阶段 3 调 `build-rewrite/routeb_probe` | ⬜ 未核（本轮 `t1-i256-a4` 会给出实测） |
| 11 | 门③ 判据口径已定 | C 方案（对齐零缺口）+ G | ✅ driver 已改；⬜ G 取值待本轮探针结论（§4 拍板项 3） |
| 12 | `extract_verdict.py` 与 driver 判据一致 | `PARALLEL-READONLY-FINDINGS-20261004.md` §1 | ❌ **未对齐**（改动 #2，跑完做） |

### 容量与时间投影（算术，非实测）

- **KV 容量**：实测 `92,207 B/token`（`EXPERIENCE.md:432`，interval=2048 下恒定）⇒ `256,026 token × 92,207 B/token = 23.61 GB`（去重后的前缀链）；`--disk-gb 128` 余量充足（验证：算术）。
- **门⑦ 自检成本**（投影）：实测 `≈3.46 s/检查点`（合同 §5:88）
  - 若粒度＝**2048**（现状）：检查点数 ≈ `256026/2048 ≈ 125` ⇒ 自检 ≈ **7 分钟**
  - 若粒度＝**256**（A1 若成立）：检查点数 ≈ `1000` ⇒ 自检 ≈ **58 分钟**（与合同 §5:88 的估算一致）
  - ⇒ **粒度选择直接改变 T2 的时间预算**，见 §4 拍板项 3。

---

## §3 开跑命令（草稿；**需"批准"才执行**）

前置：§2 的 ⬜ 项全部核完；改动 #1~#5 已提交并**重冻 + `--check` OK**。

```bash
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite
TAG="t2-256k-$(date +%Y%m%d-%H%M)"          # 唯一日志名
RUN_DIR="$PWD/build-rewrite/ssd-throughput-v4/one-session-$TAG"
LOG_DIR="$PWD/evidence/machine-accept-20261001/$TAG"
mkdir -p "$LOG_DIR"

# R6 环境确认（三项，任一有他人占用即停）
nvidia-smi --query-compute-apps=pid,used_memory --format=csv,noheader
nvidia-smi --query-gpu=index,memory.used --format=csv,noheader | sed -n '6,10p'
ss -ltn | grep ':8081 ' ; pgrep -x ftllm

# 口径：其余全部走包装器 T2 默认值；只显式补 host 额度（见 §4 拍板项 1）
SSD_HOST_LIMIT_MB=2048 \
ONE_SESSION_GRAIN_PROBE=1 ONE_SESSION_GRANULARITY="${G:-2048}" SSD_CHUNKED_PREFILL="${CP:-}" \
setsid nohup bash evidence/tools/run_one_session.sh "$TAG" "$RUN_DIR" "$LOG_DIR" \
  > "$LOG_DIR/nohup.log" 2>&1 &
```

> 说明：`CP` 仅在拍板项 3 选"用细粒度"且本轮探针已证明可行时才设为 `256`；否则**留空**（不导出，模块按默认 2048）。

---

## §4 开放拍板项（未定前不得开跑）

1. **`SSD_HOST_LIMIT_MB`**：合同 §5:59 写 **2048**；我 D5 把包装器默认改成 **0＝不设置**（让引擎按 `clamp(可用内存−4GiB, 2048MiB, 8192MiB)` 自动扩张，用户 2026-10-04 批准过）。
   - 选项 A：T2 显式 `SSD_HOST_LIMIT_MB=2048`（严格照合同字面）；
   - 选项 B：沿用 0（自动扩张，与 T1 一致）；
   - 选项 C：先各跑一次极小规模对照，看 host 额度是否影响"重启恢复命中"（按 `EXPERIENCE.md:451` 第④条：**压缩额度不参与"已落盘检查点的重启恢复"** ⇒ 预期不影响门③，只影响丢点/淘汰路径）。
   - **推荐 C→A**（先验证不影响，再按合同字面定死），理由：合同是验收依据，能动合同就不要动；但 D5 的自动扩张是用户批准过的修正，不能悄悄回退。
2. **`--cpu-green` / 红#2 `packedReadReuse`**：合同 §5 checklist 要求 CPU 全绿才生成冻结 manifest；现状 5/6。
   - 选项 A：T2 前修红#2，补 `--cpu-green`（最正统，但要动产品读路径）；
   - 选项 B：T2 照跑但不声明 `--cpu-green`（`prerequisites_all_pass=false`，包装器不传 `--final-250k` ⇒ 不硬卡），并在报告里**显式披露**该前置未满足；
   - 选项 C：把红#2 记为"已文档化的已知失败"并请用户裁定是否接受。
   - **推荐 B + 显式披露**（理由：红#2 是读路径优化项，不挡八门中的任何一门；但必须如实写进报告，不能装作全绿）。
3. **粒度 G（T2 用 2048 还是 256）**：取决于本轮 `t1-i256-a4` 阶段 0 探针结论。
   - 若探针证明可细化为 256：**推荐 256**（门③ 在 99% 比率口径下也同时达标；代价＝自检时间约 7→58 分钟，见 §2）。
   - 若探针证明不可细化：**只能用 2048**，此时门③ 按 C 口径（零缺口）判，并如实报告"末尾 ≤2047 token 必然重算"。

---

## §5 跑后动作（清单）

1. 核数据齐：门①②③⑥⑦⑧（阶段 1）+ 门④（阶段 2 compare verdict）+ 门⑤（阶段 3 `routeb-probe.log`）；缺项明写"未取得"。
2. **R7b 释放**：**等 wrapper 整体结束**再核对 `pgrep -x ftllm`／GPU5–9／compute-apps；用 `pgrep -x`（**禁止 `pgrep -f` 自匹配**）。
3. 跑 `extract_verdict.py` 出八门成绩单（**先做改动 #2**，否则门③ 两份判据会矛盾）。
4. 数据落盘 → 逐笔提交 → 重冻基线 → `--check` OK（若还要再跑）。

## §6 未核 / 不确定

- 包装器对 `boot_env` 是否还有其它 `setdefault` 会覆盖调用方显式给出的 env（本次只核了 §1 表内各项）——**未逐项核**。
- T2 全程时长：T1（40000 token）实测约 8.5 分钟（阶段 1）；**不能**按 token 线性外推（预填/解码/落盘成本不同）⇒ **不外推，跑完以实测为准**。
- `routeb_probe` 的 `rc=0` 是否等于门⑤ 成立：按 `EXPERIENCE.md:410` —— 探针证明的是"库级 Route B 读写等价"，**不等于**"本轮恢复的 KV 与写入时逐字节相同"，门⑤ 口径仍需按合同 §8 第 3 条执行并在报告中说明边界。
