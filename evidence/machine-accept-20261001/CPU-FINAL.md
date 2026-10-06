# 最终 CPU 复核（2026-10-01，含真·多进程用例之后）

| 项 | 结果 | 证据 |
| --- | --- | --- |
| `make -j36` 全 7 个目标 | `make_exit=0`、**0 个 `error:`**、Built target=7 | `accept-final-cpu.log` |
| 产品库指纹 | `65d7791da88fd83e0829eaede55a537cd57c5bbd70410b3d232d84223e0829ee` —— **与 P4 冻结完全一致**（本轮只加测试，未动产品 ⇒ 冻结有效） | 同上 |
| `ctest -R disk_prefix`（6 套件） | **5/6（83%）**；唯一失败 = 基线既有 `disk_prefix_cache/packedReadReuse` | `ctest-final2.log` |
| `FASTLLM_TEST_ONLY_B7=1` | **exit=0、0 条 FAIL** | `final-B7.log` |
| `FASTLLM_TEST_ONLY_CANCEL=1` | **exit=0、0 条 FAIL** | `final-CANCEL.log` |
| `FASTLLM_TEST_ONLY_SHARED=1` | **exit=0、0 条 FAIL** | `final-SHARED.log` |
| 全量 `disk_prefix_store_test`（含真·多进程 `twoProcessesShareRoot`） | **PASS**、0 条 FAIL | `mp-run.log` |

**说明**：上一轮（round 20）我重跑这三个专项时因 shell 写法导致 `exit=127`（命令未执行），当时**没有产出新证据**；
本次用绝对路径 + `env` 重新执行，三个专项全部通过，**上述结论以本次为准**。
