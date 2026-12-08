# Atlas：Youzi Qwen4 接入

接收：Atlas / Harbor。任务分支 `atlas/youzi-qwen4-support-20261208`，
从 main `fdf42145a` 建立；本地 Mac 执行。

- 接入 `qwen4_moe` / `qwen4_moe_text`，提供 `qwen4-35b` 与
  `qwen4-35b-a3b-4bit` 两个社区文本模型别名。普通解码，MTP 和 SSD offload 未启用。
- 验证：4570 项相邻回归通过、2 项跳过；缩小的合成模型通过真实 Metal 服务的
  非流式和流式 HTTP 检查。发布元数据和 Jinja 模板已作为离线 fixture 验证。
- 来源、复现命令和边界见
  [工程记录](../../docs/engineering/operations/2026-12-08-youzi-qwen4.md)。
- 用户同意先合并。磁盘初查剩余约 7.3 GiB，目标下载约 29.14 GiB，
  因此完整 35B 模型尚未运行；合成模型结果不能外推其输出质量和性能。
- 原目录 20 个既有工作文件须保留，`service/helpers.py` 有同文件不同位置的修改。
  Android 缓存中的 libtorrent4j 有 17 项未提交工作，清理时须保留。
- 下一步：Atlas 在空间充足后验证固定 revision 的真实生成、工具、取消和上下文增长；
  Harbor 在发布请求获得授权后重建完整 sidecar、验收安装包和回退。
