# SSD 请求恢复修复：构建阶段结果（2026-10-08）

已验证：本轮构建通过。这里只报告构建结果，功能与性能未验收。

- 源码：`/mnt/nvme/LLM/0925/fastllm`，分支 `fix/ssd-request-restore-20261007`，提交 `4d054984a4a4176781baca6e091352ed7cf4db9f`。
- `master` 为 `0ac6b7f4a9bca91e8e97038133fa95f740984080`；本轮未切换分支、未合并到 master、未修改产品源码。
- 构建目录：`build-master-7541-sm75-unit-20261007`。目录名称沿用旧名称；本次源码提交以上述 `4d054984` 为准。
- 环境：`fastllm6`；CUDA、NUMAS、UNIT_TEST 开启；明确指定 SM75；使用 `-j36`。
- `cmake.exit-code.txt` 与 `build.exit-code.txt` 均为 `0`；`build.log` 中忽略大小写的 `error:` 行数为 `0`。
- 五个目标均生成：`fastllm_tools`、`disk_prefix_coordinator_contract_test`、`disk_prefix_store_test`、`disk_prefix_hostlimit_test`、`disk_prefix_format_test`。日志完成标记分别在第 153、157、165、173、177 行。
- 主库大小 `180136904` 字节，SHA256 为 `33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467`；其余产物指纹见 [artifacts.sha256](artifacts.sha256)。
- 构建日志包含 warning；未将 warning 当作 error，也未将编译通过当作运行验证通过。

本轮只生成四个测试程序，未执行它们；未运行其他测试、未启动服务、未执行 GPU 推理或实机验收。运行时 SSD 命中、默认参数和命令覆盖效果、读写速度、请求延迟、输出正确性均未在本轮验证。历史空闲四线程满载现象本轮未复测。

旧库保留在 `baseline/libfastllm_tools.so`，重新计算的 SHA256 与构建前指纹一致：`dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e`。该备份与构建临时目录保留在磁盘，二进制和临时文件不纳入本次证据提交；旧 evidence 与缓存未删除、未移动。

本轮 Git 提交只归档此目录中的明确列出的文本证据。完成后等待用户下一步指令；统一测试和实机验收尚未执行。
