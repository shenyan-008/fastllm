# CUDA恢复后的产品默认压缩验收

用户目标：“SSD不应该影响缓存,不应该让用户干等”。严格保持SSD全程后台并行写入、GPU热缓存优先、GPU放不下进入RAM、GPU/RAM缺失才后台SSD读取和预热；请求不等待SSD。

产品根因修复59479c73，验收脚本4eb2f9dc，当前HEAD d1839005，库SHA256857342f4e79ff4f53e02ae13a2a508da42650c5de36950fc3ad4a9a5b54de983。上一轮归档提交9d0db1e3、d1839005；本轮产品未改、未重建。CUDA健康日志CUDA-HEALTH-AFTER-REBOOT-20261006.log.txt：cuInit及物理GPU5–9设备调用均0，主机boot_id已变化；恢复操作非本AI执行。

跑前判定：T0只验证默认入口/身份分类/存储状态，不能覆盖真实CUDA KV及线性/DFlash tensor、GPU/RAM传输和生成结果。8192页池压缩组已真实复现并覆盖此状态链，旧d255fcb4曾27/27通过；新版固定归约需要同一压缩组覆盖，定位不跑147456/256000。

单一新run unify-matrix-20261006-r7-default-reduction，一次完成off/on/restart、512-token重复输出、logits、多模态、并发、spill/restore/预取和drain，结束后对同一缓存做独立磁盘审计。不设测试侧NCCL覆盖，不用禁用缓存cold预热，保留全部27门。

本轮开跑前尚未测新GPU窗口，X=Y；旧d255fcb4最终16K的3.940→0.106199741秒结果含restart失败，不能代表新版验收。新版压缩全部通过后，使用用户明确批准的额外一次16K最终验收，同时采样全五卡和CUDA时间线。

## 实测结果

27/27门禁全部通过，all_pass=true。SSD off/on、on两次512-token生成及重启输出一致；off/on和on重复logits最大绝对差均0.0。多模态首/中/尾及32-token双并发对照通过。

默认GPU→RAM真实路径：on_record_page=55808、spill_success_pages=20096、lru_evicted_pages=3712、RAM池峰值536870912字节、restore_hit_pages=1408、queue_dropped_tasks=0。后台落盘drain durable=12 reused=3 failed=0，degraded=0；重启后台预取warmed=2，首请求命中4736/4842。

冷请求off/on=3.429703/3.572468秒；热请求0.245643/0.264032秒；RAM再访1.910362/0.267919秒；重启首请求0.390030秒、热请求0.241307秒。数据按原门禁判定，不声称每次请求耗时都绝对下降。

100ms采样（四张target卡，非全五卡）冷/热窗口0.000秒；重启首请求最长零busy跨度0.105000秒。不能拿压缩语料替代历史16K的新Y。相同压缩旧d255fcb4的重启采样0.000→本轮0.105；新版历史16K尚未测，X=Y。

独立磁盘审计：12 roots、158块、846对象，catalog/journal一致，published_refs_unreadable=0，全部通过。原始结果、日志与logits保留在run，字节一致副本在SSD-REDUCTION-RAW-20261006-r7。

下一步执行用户已明确批准的新版额外一次16K最终验收，使用历史16009-token语料、32768页池，不要求此性能组强制spill。脚本仅补请求monotonic边界，并用独立审计脚本复算全五卡采样和CUDA时间线；不改变任何输出或性能门禁。
