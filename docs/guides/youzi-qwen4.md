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
本地开发应用可通过 `RAPID_BIN` 或运行时覆盖目录使用仓库源码。
普通安装包需要包含支持 Qwen4 的运行时。

## 模型占用内存，界面却一直显示未就绪

如果同一台 Mac 也在运行 oMLX 等本地服务，请先检查服务端口。
例如，另一个服务监听 `*:8000`，而柚子监听 `127.0.0.1:8000` 时，
桌面端的旧连接可能一直向另一个服务查询模型状态。此时新开的终端请求仍可能正常生成。

1. 在「设置 → 模型服务」查看端口。如果两个服务共用端口，请为柚子指定一个空闲端口，例如 `8001`。
   如果通过 `RAPID_DESKTOP_PORT` 启动，请改用空闲端口或取消该变量。
2. 停止卡住的请求，等其他任务完成后重启柚子。在「设置 → 模型加载」确认
   `qwen4-35b` 已加载，必要时点「加载」。
3. 新建任务测试对话。其他连接柚子的客户端也要使用新地址，例如 `http://127.0.0.1:8001/v1`。

开发版在模型启动前检查端口。自动模式会跳过已占用的端口。指定端口不可用时，
柚子会提示更换端口，保留原有设置和其他服务。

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

2026 年 12 月 21 日，在 128 GB 的 M5 Max 上使用上述版本的完整 4-bit 权重，
验证了桌面端两轮中文短对话，以及流式和非流式 HTTP 文本生成。
这次检查未评估长上下文、工具调用、输出质量或性能上限。最初的集成来源及复现命令见
[工程记录](../engineering/operations/2026-12-08-youzi-qwen4.md)。
