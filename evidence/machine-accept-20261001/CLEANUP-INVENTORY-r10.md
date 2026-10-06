# 一次性产物清理清单（两栏：将移 / 保留）— 2026-10-02

> 规矩（用户 2026-10-02 死命令）：**禁止永久删除**；只能移入 `/mnt/nvme/LLM/0925/.trash/<YYYY-MM-DD>/`（保留原相对路径 + 追加 `MANIFEST.txt` 行）；移入前须报本清单并获批准；**清空回收站须再单独批准**。
> 本清单只列"我方可动"的路径，**尚未执行任何移动**。

## A. 将移（一次性缓存，移入回收站）
| # | 路径 | 体积 | 说明 |
|---|---|---|---|
| A1 | `fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002g/random-seg-r10/cache/` | **22 GB** | r10 补跑（被我停在第 lane C 开头）的一次性 v4 缓存；同目录证据文件全部保留（见 B3） |

## B. 保留（永不清理；含全部证据）
| # | 路径 | 体积 | 说明 |
|---|---|---|---|
| B1 | `fastllm-ssd-rewrite/evidence/**`（含 `machine-accept-20261001/` 全部 .md/.log/.json、探针源码与日志） | 数十 MB | 证据总目录（`.log/.json/.manifest/审计输出` 永不清理） |
| B2 | `fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002f/`（r9 第二次跑的 run-dir） | 8.9 MB | 含 `manifest.json`、`a-*.json`、`server.log`、`server-restart.log`、`audit.log`、`hit-monitor.*` |
| B3 | `fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002g/`（r10 run-dir，**除 A1 的 cache/**） | 约 9 MB | `manifest.json`/`state.json`/`server.log`/`a-*.json`/审计输出 |
| B4 | `fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002e/`（r9 第一次跑的 run-dir） | 2.8 MB | 含 16 条请求 JSON + 2133 行 server.log（含 13 次 `cancelled_then_still_full` 首个实证） |
| B5 | `fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002[bcd]/`（更早几轮） | 数 MB | 历史 run-dir，未清理 |
| B6 | `fastllm-ssd-rewrite/build-rewrite/*.log`（build-w1/w1b/w1c、run-w1/w2-*、探针日志等） | 数 MB | 编译与测试证据 |

## C. ⚠️ 需你裁决的冲突项：r9 的 39 GB 落在**其他项目树内**
- 路径：`/mnt/nvme/LLM/0925/fastllm/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002f/random-seg-r9/cache/`，**39 GB**。
- 成因：r9 那轮我用了**相对** `--run-dir`，而服务端 cwd 是 `fastllm/`，于是缓存在 `fastllm/` 目录树内被创建（这就是当时审计误报"缺少 v4/FORMAT"的根因）。
- **冲突**：你的死命令⑩"禁止触碰任何其他 fastllm 项目（含 `fastllm`）——不在其目录读写"。因此**我目前不能把它移走**（移动也是写操作）。
- 请你三选一：①**你手动处理**（我不碰）；②**明确授权我只对该精确路径**执行"移入回收站"（我保证只动这一条路径，不碰 `fastllm/` 内其他任何文件/进程）；③**先留着**，本轮不动。
- 说明：即便移入回收站，空间也**不会立即释放**（回收站仍在同一文件系统），真正释放需再批一次"清空回收站"。

## D. 未执行声明
- 未执行任何 `rm`/永久删除；未执行任何移动；未触碰 `fastllm/` 及其他项目。
