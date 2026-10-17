# 当前任务状态（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)，最新严格子集核验见第21节；历史实现与证据仍保留在原章节。

| 工作项 | 当前状态 |
| --- | --- |
| user友好显示与严格子集 | 已完成当前范围：已有raw事件筛选/标签/终端格式；不独立采集或统计，颜色不变 |
| L1/L2零值与SSD顺序 | native候选真实显示；实测0/0→SSD3072，重放L1=3072 |
| 原生速度与callback分源 | a43dd401已实现；本次32=1prefill+31decode与API一致 |
| 当前host/T0 | 28投影含native emitter+8颜色通过；原生用probe单独完成 |
| 当前实机 | 两HTTP200，实际ANSI终端与同源raw投影逐字一致；server/raw完整无ANSI |
| L2混合/压力及完整观测矩阵 | 未完成；旧+0.734%性能门禁仍失败，不重试/放宽 |
| SSE测速、reasoning/answer分账 | 已取消 |

实现2727f5df/3028a522；测试ee2077c9；规则f615f3eb；最新文档以HEAD为准。
固定build、库SHA256、完整构建/证据/输入清单/直接user命令见方案21节。
当前原配置user server419532/colorizer419533保留8080运行，GPU0–4、原SSD/r8日志、818688池；这是时点快照，接手重新检查。

当前新增P0与完整问题账以唯一方案第22节为准：已完成后段prefill续聊仍只复用39936；prefill实时进度、SSD后台落盘和多模态可读性尚未修复。当前只读服务快照server466617/colorizer466618，不能沿用第21节旧PID；接手重新检查。第21节子集通过不等于这些问题已修。

严重等级以唯一方案第22.4节为准：已确认P0为B01（已修）与B02（未修）；B12/R01/R02仅在实际提交/账本错误证实后升级。
