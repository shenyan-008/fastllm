# 第三批-1 机器验收结论（2026-10-01，一次跑完）

库指纹 `65d7791da88fd83e0829eaede55a537cd57c5bbd70410b3d232d84223e0829ee`；
配置 `SSD_HOST_LIMIT_MB=0`（不传额度 ⇒ 产品启动时自动取 **8192 MiB**）；阶段间自动等 GPU5-9 显存回落。

| 场景 | exit | 丢点 | 独立审计 |
| --- | --- | --- | --- |
| acc-2048（16K/32K × 3 轮） | 0 | **0** | OK ×3（22 live roots/轮，4.20 GB） |
| acc-4096（16K/32K × 3 轮） | 0 | **0** | OK ×3（12 roots，2.97 GB） |
| acc-conc-2（× 3 轮） | 0 | **0** | OK ×3 |
| acc-conc-4（× 3 轮） | 0 | **0** | OK ×3（24 roots，5.93 GB） |
| acc-conc-8（× 3 轮） | 0 | **0** | OK ×3（48 roots，11.86 GB） |
| acc-shutdown（2 轮） | 0 | — | OK ×2 |
| acc-kill9（写入途中强杀 + 重启） | 0 | — | OK（12 roots，catalog_journal_consistent=true） |
| acc-erase（小配额真实淘汰/压缩） | 0 | — | OK（**ERASE=20**、live_roots 24→**4**、目录↔日志一致） |

**审计总计：19/19 目录通过（audit_exit=0）**；全部目录 `missing_refs=0`、`orphan_leaked=0`、
`catalog_journal_consistent=true`。

**结论**：额度自动扩张（2048→8192 MiB）后，**6 类场景、含并发 8，丢点全为 0**——此前旧默认 2048 下
512 档会丢 5–20 个。真实淘汰、强杀恢复、正常停服、独立审计均通过。
**未覆盖**：真·断电、真·多进程争用、256K 上下文、额度打到上限的极端场景。
