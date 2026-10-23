# r10 快照修复证据检查点

本提交只保存 r9→r10 最小补丁、修改前后 SHA 和真实验收引用，不是完整源码基线提交。

修复两项问题：同步 fallback 不再发布 helper attempt generation；snapshot caller/adapter 观测异常不会改变拷贝路径，producer 在写观测前已建立共享所有权。新增共用边界与真实 pin/budget fallback CPU 断言。

新 CUDA SM75、30 jobs 构建成功；CPU-only 真实 Data/helper off/on 各34项，failed0、CUDA初始化0。B对真实CPU raw的primitive A03/A05通过。这些结果仅覆盖构建与CPU helper。

恢复时必须先验证 BEFORE-AFTER-SHA256.json 的 before SHA，并使用远端 before-r10 备份作为补丁基线。四个原生r9文件在Git HEAD不存在，仍未提交；qwen源码历史增量、57项历史删除、构建二进制均未纳入此提交。不得在缺少基线时直接将补丁应用到HEAD。

S04整体未完成。计划runnable=false，缺真实caller全局owner/live-generation归零证据及runtime主审；真实packed/batch图文预填充尚未实现，本轮未运行GPU服务、模型请求、SSD runtime或生产发布。
