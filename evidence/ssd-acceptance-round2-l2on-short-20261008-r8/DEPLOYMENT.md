# 第2轮短测 r8：L2 A→B→A

仅短测参数：--tokens 8192、--max_context_length 8192；L2 on、4 GiB。其它参数与产品库不变。
A/B/A 控制请求约 5335 tokens，用于制造 GPU 池压力并验证 spill_success_pages 与 tier=L2(HOST)。
短测结束后停止本实例，恢复 tokens=-1 原部署。
