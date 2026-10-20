# 请求观测事实与断连生命周期修复（2026-10-20）

记录时间：2026-10-20T15:13:11.267459+00:00。分支feat/inference-per-second-status-20261020，master保持5aeae878，当前服务167197不动。用户已授权修复/新目录构建；用户实际请求和运行切换仍由用户发起。

## 实证触发

- 8dd57a67与30d6bbf5均在断连abort后出现phase unknown/三层capacity unavailable，旧reporter继续运行。
- 30d6bbf5在22:53:09.649断连，约58.885秒；到23:06:59还打印心跳。客户端/代理超时仅为怀疑，发起断连的一方未知。
- 前一全MISS已由保存token证明：系统模型说明被替换、净增加238tokens；不是图片变更。不能放松缓存身份检查以假装修好。

## 候选代码范围

1. 原生handle复用代次、早期状态绑定、阶段转换/采样时间、清理完成与观察者注销分开。
2. Python断连/取消/异常/正常结束保证reporter终态和stop，按request id安全注销，关闭观察不再伪造缓存层故障；原始错误保留。
3. L1同时try-lock全部必要池，独立各层采样范围；SSD stat失败不伪造0。原始写入队列/内存信用与RSS峰值、匿名/文件页、swap数据留debug，user不新增资源噪声。
4. SSD读取/导入/总恢复耗时分口径，user复制匹配分母的总耗时；source capture timestamp优先。
5. 原始token前缀/媒体身份、SSD候选拒绝与配套快照拒绝原因有界留痕，不保存全prompt，不改缓存匹配规则。

## 本阶段状态与验收

候选完整后只做一次联合CPU/T0/API生命周期/旧raw回放 gate；已有source AST/diff检查通过，正式联合尚未执行。包含Disconnect/GeneratorExit/ValueError/一般异常/并发finish/handle复用/短请求先完成后绑定/SSD stat失败/真实finder拒绝分支。CPU/T0可以提前复现，不需要GPU模型请求或长跑。

证据目录 logs/debug-evidence-repair-20261020-r1；新构建根 build/debug-evidence-repair-20261020-r1，生产CMake只进其production子目录，-j36/SM75。联合通过才构建，失败保留并只修具体失败项。无部署、无实测授权继承。

## 联合CPU阶段结果（2026-10-20T15:18:03.626025+00:00）

首轮119项，2failure/1error/2skip；实际原生status/capacity/finder和新增断连API用例通过。已修provider有效数据未标observed的兼容错误；两处旧时间测试改为固定查询时钟/复制source时间。受影响22项定向复核全部通过，无skip，包含此前缺probe导致skip的原生raw用例。剩余1项需新native库的上下文测试待构建后定向验证。实际raw三模式/语言回放全部无损，user无资源内部字段。原始失败和修正结果分别保留，不重新跑无关通过项。新生产构建下一步，无部署/模型请求。

## 并行复核与原生构建

记录时间：2026-10-20T15:33:34.017519+00:00。
- 用户明确允许子代理并行后，独立构建/生命周期审查/部署材料三路执行。
- 原生5a4b2d04全新production构建rc0、error0、编译进程峰值68、仅SM75，依赖与4项ABI通过。库SHA d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d。
- 独立评审CPU复现两条句柄复用边界：容量错误-3原生已释放后API误abort；正常-1后HF尾片yield遇取消也可能误abort。仅Python最小修复：-2/-3统一安全release；原生负终态返回后立即callback释放API所有权，并跳过释放后的裸handle统计采样。
- 四API容量错误回归与尾片真实生产方法AST回归完成，最后受影响29项全部通过0skip。首轮SSE断言未先JSON解码导致两subtest失败，修正夹具后通过，失败原始保留。
- 原生源码未动，不重复编译；最终Python文件须单独同步到新production包，manifest必须记录native_commit与python_commit，不用单一HEAD掩盖来源。
- 部署脚本已syntax通过且未执行；当前用户侧服务PID260000（用户自行切换），助手没有启停。
