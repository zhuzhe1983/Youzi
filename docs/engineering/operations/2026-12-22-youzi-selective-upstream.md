# 柚子 2026-12-22 上游更新和端口分支合并

Atlas 在本机 Apple Silicon Mac 上从 `origin/main` 的 `3f87db08b` 建立
`atlas/youzi-upstream-integration-20261222`，先合并两项端口修复，再验证与现有桌面端和推理引擎兼容的上游改动。这个分支只更新源码，保留柚子 0.14.6、`vllm_mlx` 包名和现有依赖范围。

## 比较范围

[Rapid-MLX 上游](https://github.com/raullenchai/Rapid-MLX) 从
[上次检查](2026-12-08-youzi-selective-upstream.md) 的 `431a5b6b5`
到 [`a6dc14099`](https://github.com/raullenchai/Rapid-MLX/commit/a6dc140991ba41d69582ef3122766e8dbb0eccdf)
共增加 121 个提交，版本号为 1.2.3。柚子与上游的共同祖先为 `8530d6b91`，
本次集成前两侧分别有 146 和 1,781 个独立提交。直接合并上游还会引入包名迁移、
桌面更名、调度器和发布链的改动。这里按功能移植 12 个上游提交中的兼容部分。

## 已合并的本地工作

- `pixel/youzi-qwen4-port-20261221` 的 `d9ec24b89` 修复 macOS 上通配地址和回环地址同时绑定导致的启动误判。
- `pixel/youzi-port-recommendation-20261221` 的 `12d4577bc` 已包含前一提交。端口冲突时显示可用候选，用户确认时再检查一次。固定端口会保存到偏好设置，环境变量 `RAPID_DESKTOP_PORT` 优先。检查和推荐都不会终止占用端口的程序。
- 另有 5 个旧分支共 8 个提交，`git cherry` 逐项显示已有等效补丁。分支涉及运行时文档、更新工具、桌面、内存与音频、更新冒烟测试，均保留原分支引用。
- 两份 9 月的本机快照来自主线祖先。核对源码清单、符号链接及有差异的文件后，确认后续提交已包含相关实现。早期的独立架构图也已有仓库内的[新版](../../plans/youzi-workbuddy-architecture.html)。历史快照、运行记录与旧版应用仅在本机归档。

## 上游修复的取舍

| 范围 | 上游提交 | 本地实现 |
| --- | --- | --- |
| 桌面搜索 | #6269 `a6dc14099` | 拒绝跟随重定向。本机回环服务器验证了同主机和跨主机跳转。 |
| 端口 | #6267 `8d3a2ee1d` | 补充桌面双栈覆盖。命令行在加载权重前检查监听冲突，只推荐探测成功的端口，并处理快速重启和端口上限。 |
| 模型识别 | #6120 `730d936ec`、#6143 `36eff3156` | 忽略文件系统中远层父目录带来的误判，允许唯一的大小写不同的别名，优先保留真实本地目录。 |
| 命令行聊天 | #6145 `8ef40ccd0` | 将显式的 `--think` 传给对话模板。 |
| 常驻模型 | #6160 `f8410c9c9`、#6189 `ffc3a8a18` | 动态加载的文本模型根据自己的工具解析器决定如何保留历史调用，未指定时才沿用主模型设置。 |
| Qwen4 | #6148 `1c3121dbc`、#6244 `2f2695814`、#6245 `8e1896aef` | 按附加权重读取量化参数。批次删行和逐行回退时保持稀疏索引与 KV 缓存对齐。保留柚子的 MTP 默认关闭策略。 |
| Qwen 工具参数 | #6113 `63bb052c8` | 对字符串只去掉首尾各一个协议换行，保留三引号、缩进和文件末尾换行。流式参数只解码一次，无法与已发出的前缀一致时不拼接成错误的可执行参数。 |
| 结构化回答 | #6184 `ff3485f3c` | 聊天在明确关闭思考且支持约束时限制 `json_object` 的根类型。修正提示词和输出检查。`json_schema` 仍可指定数组。 |

推理模式下现有语法约束从首个 token 开始，无法等待思考结束。因此思考开启时沿用提示词路径，校验未通过会记录警告，不能保证所有回复都满足结构。未引入上游其他接口的语法改造。流式输出也无法撤回已发送的内容，调用端仍应在参数完整且校验通过后再执行工具。

本次暂缓自适应 Qwen4、DeepSeek V4.1 Flash 1214、Muse、磁盘前缀缓存、
大范围 GPU 调度调整以及安装和发布流程变更。它们涉及新依赖、设备实测或本地尚在开发的缓存和调度代码。

## 验证与复现

测试机为 arm64 macOS 27.2.1，Swift 6.4.4，CPython 3.12.13，pytest 9.2.0，
MLX 0.32.2，mlx-lm 0.31.3，Transformers 5.15.1。项目代码从独立工作树导入，
Python 只复用已安装应用中的依赖，禁用字节码写入与在线下载。没有为本次验收重新加载模型权重。

- Python 共 51 个文件，2,642 项通过、33 项跳过、6 项取消选择。跳过和取消选择不计入通过数。
- Swift 两个测试目标分别通过 62 和 740 项，合计 802 项。测试期间禁止清理现有监听进程。
- Ruff 0.17.8 对改动的 21 个 Python 文件执行 lint 和格式检查，另执行 `git diff --check`。
- 主目录原有 20 个修改或未跟踪文件，均不与本次改动重叠。使用独立副本检查本机改动的兼容性，未将这些改动纳入提交。

首次推送后，GitHub Actions 在 `_nearby_free_port` 发现一条新增的
`no-any-return`。将端口候选明确标注为整数元组后，用 Python 3.11.18 和
`config/mypy-requirements.txt` 的固定依赖对比 `3f87db08b` 和修正后的源码。
按路径、诊断内容和出现次数比较，忽略行号，未发现新增类型错误。
上面的 Python 回归已在修正后重跑。另在未安装 MLX 的独立环境执行 13 个相关测试文件，
796 项通过、1 项跳过、20 项取消选择，不与前述结果累加。

全仓检查仍有历史问题。更新脚本的导入顺序和 10 个文件的类型检查超额在集成前已经存在。
比较 Swift 控件的路径、控件类型、源码与诊断原因，合并前后均有相同的 51 处缺少无障碍标识。
本次没有放宽测试标准或更改基准。

以下命令从任务源码目录执行。`task_python` 指向已安装 pytest 及 pytest-timeout 的 Python 环境。

```sh
site="/Applications/Rapid-MLX Desktop.app/Contents/Resources/rapid-mlx/site-packages"
PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 \
  RAPID_MLX_TELEMETRY=0 PYTHONPATH="$PWD:$site" \
  "$task_python" -m pytest -q --tb=short -o addopts='' --timeout=70 \
  -m 'not slow and not integration and not needle and not real_hf_cache' \
  tests/test_model_alias_case.py tests/test_model_family_path_scope.py \
  tests/test_cli_chat.py tests/test_serve_host_loopback_default.py \
  tests/test_serve_port_collision.py tests/test_server_load_model_order.py \
  tests/test_qwen4_mtp_sidecar_quant.py tests/test_mtp_ragged_cache.py \
  tests/test_qwen4_exp_vendored.py tests/test_serve_listen_fd.py \
  tests/test_model_aliases.py tests/test_model_auto_config.py \
  tests/test_qwen4_norm_convention.py tests/test_qwen4_moe_loading.py \
  tests/test_qwen4_fused_gdn_decode.py tests/test_qwen4_exp_reference_parity.py \
  tests/test_qwen4_exp_artifact_parity.py tests/test_qwen3coder_leading_quote_payload.py \
  tests/test_qwen3coder_undeclared_parameter.py tests/test_qwen3coder_integer_decimal_5692.py \
  tests/test_tool_call_value_fidelity.py tests/test_tool_call_streaming_parity.py \
  tests/test_tool_call_closer_content_integrity.py tests/test_tool_calling.py \
  tests/test_tool_parsers.py tests/test_tool_parser_wire_formats.py \
  tests/test_postprocessor.py tests/test_qwen3coder_tool_parser_streaming.py \
  tests/test_qwen3coder_bare_wrapper_streaming.py tests/test_qwen3coder_xml_freeform_string_1996.py \
  tests/test_gemma_stop_tokens.py tests/test_server_api_key_env_fallback.py \
  tests/test_embeddings_route.py tests/test_security_hardening.py \
  tests/test_config_and_middleware.py tests/test_context_length_exceeded.py \
  tests/test_generation_config_loader.py tests/test_tokenizer_gemma4_hybrid.py \
  tests/test_gemma4_unified_routing.py tests/test_gemma4_text_import_guard.py \
  tests/test_cli_embeddings_extra.py tests/test_embeddings_extra_guard.py \
  tests/test_json_object_root_6183.py tests/test_structured_output.py \
  tests/test_response_format_json_schema_strict.py tests/test_chat_streaming_guided.py \
  tests/test_response_format_streaming_fence_strip.py tests/test_response_format_invalid_schema_400.py \
  tests/test_response_format_strict_types.py tests/test_r12_4_strict_json_schema_helpers.py \
  tests/test_completions_response_format_json_schema.py

filter='PortAllocatorTests|PortSweepTests|ServerManagerHealthDeadlineTests|RuntimeHealthMonitorTests|'\
'ModelServiceAuthTests|ServerManagerStateTests|YouziResidentServiceTests|YouziScenarioModelsTests|'\
'ChatImageAttachmentTests|ResidentLoadFeedbackTests|ModelReadinessTests|SpawnArgumentsTests|'\
'AutoStartDecisionTests|ModelGenerationDefaultsTests|ModelAPIAccessTests|AutoRespawnTests|'\
'AutoRestartAndRegenRaceTests|ServerManagerBearerLifecycleTests|ServerManagerDownloadStaggerTests|ChatStreamClientDefaultBaseURLTests|'\
'ModelResidencyTests|YouziMediaCoLoadTests|YouziSimpleWorkbenchTests|ModelSurfaceRedesignTests|'\
'LaunchAutoStartMemoryTests|ModelSwitchDecisionTests|MemoryProjectionInvariantTests|FailureDiagnosisTests|'\
'YouziModelAvailabilityTests|ModelPickerAffordanceTests|ChatStreamClientTests|SpawnEnvAllowlistTests|'\
'ServeEnvironmentTests|ModelServicePortDraftTests|PortSweepPortArgTests|SettingsRouterTests|'\
'SettingsVisualFoundationTests|SettingsEnvironmentInjectionTests|SettingsDeepLinkRoutingTests|SettingsWebSearchKeyDraftTests|'\
'YouziCompactSettingsTests|ConnectToolsConfigGateTests|AccessibilityIdentifierInventoryTests|CoreWorkspaceVisualFoundationTests|'\
'ModelPickerBarSectionOrderTests|ModelPickerVisibilityTests|ModelSelectionPurposeTests|ReadinessModelStartTests|'\
'ReadinessRecoveryActionWiringTests|Step2ModelSelectionBehaviorTests|YouziModelSelectionVisualTests|WebSearchRedirectTests|'\
'WebSearchProviderRosterTests|WebSearchRejectedKeyRecoveryTests|WebSearchThrottleTests|WebSearchSettingsCaptionTests|'\
'WebSearchToolTests|WeatherToolTests|TelemetryClientTests'
RAPID_DESKTOP_NO_PORT_SWEEP=1 YOUZI_MODEL_SELECTION_VISUAL_QA=1 \
  swift test --package-path apps/rapid-mac -j 8 --filter "$filter"
```

## 清理与恢复

合并采用快进方式。先确认本机和远端 main 包含两项端口提交及集成提交，再检查各工作树的状态和进程占用。仅将已合并且空闲的工作树移入系统废纸篓，核对待清理的 Git 注册项，保留分支。恢复记录保存在本机，包含原路径、提交、废纸篓位置、工作树注册备份和历史归档校验值。

若某项回移引起回归，可从最新 main 新开工作树，对应上表的本地提交用 `git revert` 逐项回退并重跑测试。端口的两个提交有依赖关系，回退时先处理 `12d4577bc`，再处理 `d9ec24b89`。不要重置含有未提交改动的主工作目录。
