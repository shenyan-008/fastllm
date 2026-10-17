# 请求观测交接（2026-10-17）

唯一方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。完整问题账22节，B02最新修复与证据23节；本文件不重复方案正文。

实现/测试f5d11ca4，库SHA256 9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb。生产门槛T0、snapshot source T0、R3三配置/换图/SSD重启13个HTTP200通过当前范围；早期R1取消、R2无效，不混作验收。

仍待实时prefill进度、SSD共享raw状态、图片文案、L2压力和生命周期全矩阵、旧性能门禁。user从debug/raw取值，颜色不动。固定目录、中文checkpoint、行动先留痕、接手先查Git与服务现场；不自动启停用户8080，不重试旧性能路径或长跑定位。完整直接user部署命令见方案23节。

第24节新增原配置第二→第三请求延迟命中观察；R3隔离通过不等于原配置时序已闭环，需先取得第二/第三raw事件。
