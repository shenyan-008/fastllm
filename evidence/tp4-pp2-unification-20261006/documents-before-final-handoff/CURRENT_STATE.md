# 当前成品：Qwen3.8-27B-FP8 + DFlash2（2026-10-05）

当前最快已验 ready **65106ms**；原基线74036ms、同组基线74015ms、上版68703ms。新代码同库两轮66202/65106ms；较原始省8930ms（12.06%）、较上版省3597ms（5.24%）。数字来源：evidence/qwen38-27b-load-speedup-20261005/best-version.json 与各轮report.json。

当前库：build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so，SHA256 1d4869ecb5273e4e139f9882dc994539c7509e585d601ffe46f845cad98f410e。分支feat/qwen38-tp5-pp2-mtp；性能提交43bc2492，八并发验收工具提交bd18486b；最新文档提交以git log为准。未push/rebase/master合并，历史证据不删。

采用FP8 Marlin按设备准备锁 + 单个下一层精确raw窗口（4读取线程、真实最大382730240B、原4GiB预算、读取缓冲所有权直接接管）。63窗口/394源张量/23944232960B全命中；模型回调/转换/布局/采样/通信/部署参数不变。互访复用70056ms、单读取预读74020ms均较慢拒绝，完整证据保留。

两次真实服务均四固定请求与baseline content/usage/finish相同，另各8并发短请求PASS。蛇17/529/512，短391，prompt.txt严格GBK的8000token输入正确中文校验句（14输出），repeat cached6144，DFlash正接受。新模型蛇为1227字符，不能混用Qwen4的1560字符。

主机原始预算peak3937574912B（limit4294967296）不变；RSS采样峰9908364KiB（比上版9752924稍增155440KiB）、Swap0。GPU5-9峰14619/14429/14429/14427/5323MiB；CUDA/外部抢卡/采样错误0。只SIGTERM本轮进程，现无常驻服务/自有GPU占用。

完整报告/速度历史/采用索引/源码和二进制快照在evidence/qwen38-27b-load-speedup-20261005/{FINAL-RESULT.md,speed-history.jsonl,best-version.json,best-raw-layer-overlap4/}。门禁实测入口tools/qwen38_27b_load/run.py，常驻部署入口deploy.py。物理0-4或5-9整组计算进程/显存/利用率全部0才启动；逻辑TP0-3/draft4。实际PYTHONPATH首位用本副本build-sm75/fastllm-defense/tools，fastllm5依赖不改。编译make -j36 fastllm_tools，仅SM75，不跑cmake ..；运行/排队时禁重建或换库。

验证边界：2秒资源采样、温缓存条件、仅两次同库启动及有限固定/短并发样本；没有长期压力、8路长输入混合并发、图像/tool-call全面验收、全logits或TSan。自动归约仍auto：r2 FP32 small与基线不同但样本一致，r3六项与基线相同；未保证任意自动选择都位一致，不声称全局速度极限。

历史Qwen4 TP5×PP2成果119758ms、库8372adbda...及三请求验收保留在evidence/pp2-load-speedup-20261005/；源码已本地提交da5c8955/62050e70。本轮27B库是最新活动成品，不把旧Qwen4 SHA/预算/速度当27B证据。
