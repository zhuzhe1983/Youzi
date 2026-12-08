# 在柚子中使用 Qwen4

开发版新增 Qwen4-35B-A3B 的实验性本地文本支持，模型别名为：

| 别名 | 对应模型 |
| --- | --- |
| `qwen4-35b` | `mlx-community/Qwen4-35B-A3B-4bit-text` |
| `qwen4-35b-a3b-4bit` | 同上 |

这两个入口采用上游最初的社区文本版本。总参数约 35B、每 token 激活约 3B；
声明的内存起点为 48GB，模型及 tokenizer 下载约 **29.14 GiB**。
下载前还应为系统、缓存和临时文件预留空间。128GB 是此次开发主机的总内存，
不代表所有机器或上下文长度均已实测通过。

在模型管理中搜索 `Qwen4`，可找到这两个入口。下载并加载完成后，才能开始对话。
当前打开的本地开发应用通过 `RAPID_BIN` 使用仓库源码；普通安装包需要重新构建
或更新完整运行时，才能获得这些新增模块。

## 命令行

在包含本次代码和兼容依赖的 Python 环境中运行：

```sh
python -m vllm_mlx.cli serve qwen4-35b --no-thinking
```

省略 `--no-thinking` 可使用模型思考模式。原生 `reasoning_effort` 支持
`xhigh`、`high`、`low`、`off`；`off` 会关闭思考。工具调用使用
`qwen3_coder_xml` 解析器，推理内容使用 `qwen3` 解析器。

本次测试元数据来自固定版本
`a273992c21ffb7ce7fdfd67c360a6497d5bb364f`。需要精确复现时，可先下载该版本，
再将返回的 snapshot 目录交给服务；直接使用别名仍沿用当前通用 Hub 下载策略：

```sh
hf download mlx-community/Qwen4-35B-A3B-4bit-text \
  --revision a273992c21ffb7ce7fdfd67c360a6497d5bb364f
python -m vllm_mlx.cli serve /path/to/snapshots/a273992c21ffb7ce7fdfd67c360a6497d5bb364f \
  --enable-auto-tool-choice --tool-call-parser qwen3_coder_xml \
  --reasoning-parser qwen3 --no-thinking
```

## 当前边界

此次提供普通自回归文本解码、原生工具协议和思考参数适配；MTP、SSD 卸载、
循环适配器及新 GPU 加速路径暂不启用。现有 `qwen4_exp` / Qwen3.8-Flash-Next
入口保留，其他模型的默认参数和依赖范围保持原有规则。

发布配置和原生模板、缩小模型的真实 MLX 加载及流式/非流式 HTTP 路径已验证。
开发主机磁盘空间不足，尚未下载并运行完整 35B 权重；不据此宣称正式模型的
回答质量、速度、长上下文或内存占用已通过验收。集成来源及复现命令见
[工程记录](../engineering/operations/2026-12-08-youzi-qwen4.md)。
