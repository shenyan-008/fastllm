# 当前请求观测状态（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)。问题账第22节；最新P0结果第23节。

| 工作项 | 状态 |
| --- | --- |
| B01追加图前置文本L1错退SSD | 已修复22611e85，原验收保持 |
| B02图片后段prefill无法复用、停在39936 | 已修复f5d11ca4；生产T0、R3三配置及SSD重启通过本批范围 |
| user严格debug/raw子集、native计数来源 | 既有实现保持；本次未改投影/颜色，四组真实终端同源一致 |
| prefill实时进度、decode呈现、SSD共享raw状态、图片可读性 | 仍未完成 |
| L2混合/压力、早期ID/完整生命周期、全字段矩阵 | 仍未完成 |
| 旧严格HTTP性能门禁 | 约+0.734%失败保持，不重试/放宽 |
| SSE测速、reasoning/answer分账 | 已取消 |

固定build新库SHA256：9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb。实现/测试f5d11ca4，文档以HEAD为准。全量证据、失败/取消、真实服务操作和保留现场的完整直接user命令见方案23节。

B02状态修正：绝对分块门修复及隔离R3通过；用户原配置报告第二请求未新增命中、第三请求命中109568，后台发布/查询时序仍待raw核对。
