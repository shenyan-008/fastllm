# SSD写核心收尾计划

目标是完成P1/P2/P3正确性与集成验证，取得可信的当前库性能证据，建立P4冻结版本，再跑P5七行矩阵和P6交付。计划外的407ms请求线程优化不纳入本轮。

1. 只读核对HEAD、工作区、库SHA、配置、进程、端口、GPU、交接单和ERR。
2. 在当前库上用新目录重放短写/系统调用故障：METADATA、COMMIT、write/fdatasync/fsync、SHORT_NO_ROLLBACK；检查注入实际命中记录类型、root、checkpoint、日志大小、序号、重建和后续追加。
3. 核对独立审计覆盖descriptor-before-COMMIT：无COMMIT的descriptor不可见；有COMMIT的descriptor与root同查；状态引用必须在root清单内。
4. 重编format/storage/coordinator等受影响CPU目标并运行当前ctest -R disk_prefix。packedReadReuse基线失败单列，不能隐藏或擅自豁免。
5. 核对P3模型层TryAdmit、host budget、prep/actor真实排空、coordinator Complete、native Wait/shutdown drain及实际库映射。
6. 产品不再变化后，用当前库重跑interval2048/4096；分母必须使用真实后台持久化完成时刻，并记录增量字节、生产节拍、P95/max、队列高水位和审计。
7. 取得可证明的2486388a基线后做相邻交错A/B；缺基线时保持门禁未通过，不能换库凑对照。
8. P1/P2/P3证据齐备后建立P4 manifest；再跑P5七行矩阵和P6。D1、D2、同root actor、imageStore、多模态必须等用户决定。

固定约束：主方案不覆盖/不提交；SM75、make -j36、同build一个make；TMPDIR和缓存全在项目内；长任务setsid nohup；结果先核对mtime、Built target、make_exit、error:和实际加载映射；不动master、不push、不删证据、不碰权重。
