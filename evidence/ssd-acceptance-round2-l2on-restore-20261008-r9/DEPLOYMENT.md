# 第2轮恢复原部署：L2-on 800K+

恢复获批原部署：删除 --tokens 临时短测参数；保留 --max_context_length 262144、自动共享 KV、L2 on/4 GiB、FP8 E4M3、SSD 等待 100000 ms。
本次使用独立恢复 evidence/cache：/mnt/nvme/LLM/0925/fastllm/evidence/ssd-acceptance-round2-l2on-restore-20261008-r9/cache
短测 r8 证据：/mnt/nvme/LLM/0925/fastllm/evidence/ssd-acceptance-round2-l2on-short-20261008-r8/
