# Youzi：2026-12-08 上游选择性更新

负责人：Atlas；执行环境：本地 Apple Silicon Mac。任务分支：
`atlas/youzi-selective-upstream-20261208`，从 Youzi `origin/main`
`b6e45d86bb2bd853f164fdb7d3df21700bb8b860` 建立独立工作树。
当前 `.agents/roles/` 缺失，按仓库 AGENTS.md 和既有集成记录执行。

## 比较范围与取舍

上游仓库为 [Rapid-MLX](https://github.com/raullenchai/Rapid-MLX)。
本次固定比较点为 `431a5b6b50a065ed8afc9fdd13f739993ed00b93`
（2026-12-08，版本 1.1.5），比前次审查引用 `59dfabfa2` 新增 793 个提交。
已配置只跟踪上游 main 的 `upstream` remote，原审查引用保留。

Youzi 保留 0.14.6 版本、`vllm_mlx` 包名、依赖范围和现有桌面流程。
此次按功能回移以下修复；提交中的其他文件不自动纳入：

| 修复 | 来源 | 本地适配 |
| --- | --- | --- |
| 显式空 API Key 阻止启动 | [#5207 / af920c167](https://github.com/raullenchai/Rapid-MLX/commit/af920c167ddc1ed1eceb3554565bacca388b2ca1) | 校验函数放入现有鉴权模块，保留 `server._resolve_api_key`；两个入口在配置运行时前报错，CLI 校验无需导入 MLX。省略密钥仍按原有匿名策略执行，有效 CLI 值仍优先于环境变量。 |
| Gemma 回合结束标记补全 | [#5185 / fc40fbab9](https://github.com/raullenchai/Rapid-MLX/commit/fc40fbab9dc751f312aafc3d8dcd6603c6137563) | 从真实词表解析 Gemma 3/4 标记，合并已有 EOS 配置，覆盖原生文本加载入口。 |
| Qwen XML 参数歧义拒绝 | [#5636 / 295286684](https://github.com/raullenchai/Rapid-MLX/commit/295286684949f9affff8f612ad2ee000aa7c09cd) | 拒绝吞入未声明同级参数的裸字符串，保留完整 JSON 引号字符串；拒绝状态贯通流式终结和跨格式恢复。 |
| Qwen 整数参数接受精确整数小数 | [#5699 / 7d221d17a](https://github.com/raullenchai/Rapid-MLX/commit/7d221d17a) | 用 Decimal 精确处理 `680.0`、`6.8e2`；小数、非有限值和超出既有浮点指数范围的表示保留给后续校验。 |
| 嵌入输入中的孤立代理码返回 400 | [#5801 / 019d3509a](https://github.com/raullenchai/Rapid-MLX/commit/019d3509a0aa99858bd33eed007e1badb7da79ec) | 复用既有 Unicode 检查器；当前分支没有 rerank 路由，因此只回移 embeddings 部分。 |

Qwen 的引号字符串回归还暴露了已有参数扫描缺陷：字符串内部的
`<parameter=...>` 被误当成新参数。补入
[#4344 / 63db9ba9ca](https://github.com/raullenchai/Rapid-MLX/commit/63db9ba9ca4c184a17898cdc4df4c09b07a520fb)
中跳过完整参数值的扫描逻辑；该依赖早于此次比较起点，但本地尚未包含。
没有整份替换上游解析器。

暂缓上游包名和 Python/MLX 依赖升级、GPU 调度/缓存/推测解码、模型扩展、
桌面重构及发布流程改动。它们涉及现有 Youzi 功能的兼容性和真实推理验收。
上游 trusted-hosts 修复依赖更新的默认浏览器防护策略，未改变本地 opt-in 策略。
原 checkout 已有的提示词缓存、调度和界面工作不属于此次回移。

## 验证

使用 CPython 3.12.13 / pytest 9.2.0；复用已安装 sidecar 的依赖：
MLX 0.32.2、mlx-lm 0.31.3、Transformers 5.15.1、FastAPI 0.153.0、
Pydantic 2.14.1。测试导入的项目模块来自本任务源码工作树。
独立子进程的 Metal 数组计算通过；没有加载模型权重或替换安装的应用。
首次 pytest 导入在依赖中生成了六个新的断言重写字节码缓存，已将这些文件隔离移出，
确认没有测试开始后修改的依赖文件残留，安装应用的 deep/strict 签名复核通过。
复现检查应设置 `PYTHONDONTWRITEBYTECODE=1`，避免在引用的依赖目录生成缓存。

- 新 Qwen 歧义与整数回归在修复前合计 137 项失败、157 项通过，证明能复现问题。
- 五类定向测试首轮修复完成后为 363 项通过、1 项跳过；之后增加非流式恢复和无 MLX 启动校验两项回归。
- 最终相邻回归：**1435 项通过、29 项跳过、6 项取消选择**。跳过项不计作通过。
  其中五项取消选择依赖宿主缓存中的真实 Gemma/Qwen tokenizer，另一项为既有
  slow/integration/needle 筛选结果。
- 首次包含真实缓存测试的运行未全通过：1 项失败、4 项 fixture 错误，均因对应
  Hugging Face tokenizer 不在本机缓存；保留这些测试，最终明确排除 `real_hf_cache`。
  新增 Gemma 回归使用仓库内配置摘录和离线词表，不依赖这些下载。
- Ruff lint、format 和 `git diff --check` 通过。未改动 Swift、依赖或工作流。

复现最终回归（从源码根目录执行，`task_python` 指向装有 pytest 的 Python 3.12 环境）：

```sh
sidecar_site="/Applications/Rapid-MLX Desktop.app/Contents/Resources/rapid-mlx/site-packages"
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD:$sidecar_site" \
  "$task_python" -m pytest -q --tb=short \
  -m 'not slow and not integration and not needle and not real_hf_cache' \
  -o addopts='' --timeout=45 \
  tests/test_qwen3coder_undeclared_parameter.py \
  tests/test_qwen3coder_integer_decimal_5692.py tests/test_gemma_stop_tokens.py \
  tests/test_server_api_key_env_fallback.py tests/test_embeddings_route.py \
  tests/test_tool_call_value_fidelity.py tests/test_tool_call_streaming_parity.py \
  tests/test_tool_call_closer_content_integrity.py tests/test_tool_calling.py \
  tests/test_tool_parsers.py tests/test_tool_parser_wire_formats.py \
  tests/test_postprocessor.py tests/test_qwen3coder_tool_parser_streaming.py \
  tests/test_qwen3coder_bare_wrapper_streaming.py \
  tests/test_qwen3coder_xml_freeform_string_1996.py tests/test_security_hardening.py \
  tests/test_config_and_middleware.py tests/test_context_length_exceeded.py \
  tests/test_generation_config_loader.py tests/test_tokenizer_gemma4_hybrid.py \
  tests/test_gemma4_unified_routing.py tests/test_gemma4_text_import_guard.py \
  tests/test_cli_embeddings_extra.py tests/test_embeddings_extra_guard.py
```

## 集成与后续交接

主目录已有 20 个修改或未跟踪文件，逐文件摘要已在任务外保存并核对。
本次修改与这些文件不重叠；集成采用 fast-forward，保留原工作文件。
任务工作树在确认 main 包含提交、工作树干净且无进程使用后移入系统废纸篓，
保留任务分支；实际废纸篓位置和恢复命令记入本机 cleanup 记录。

接收角色：Atlas / Harbor。若后续要求发布，应基于最终 main 重新构建完整 sidecar，
验收 Gemma 实际生成、工具流式调用及应用打包，再按既有授权流程发布。
本次仅更新 Git 源码，不包含应用安装、版本发布或新的性能结论。
