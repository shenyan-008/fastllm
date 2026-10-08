# 第2轮独立短测：L2 A→B→A

用户批准的短测例外：仅把 --tokens 临时设为 8192，L2 保持 on/4 GiB；其余参数、产品库和源码不变。
A→B→A 目标：A/B 各约 5335 tokens，超过 8192-token GPU 池，观察 GPU 页溢出到 L2 后 A 的 L2→GPU 恢复。
独立 SSD cache：/mnt/nvme/LLM/0925/fastllm/evidence/ssd-acceptance-round2-l2on-short-20261008-r7/cache
短测结束后必须停止本实例，恢复 tokens=-1 的原部署。
