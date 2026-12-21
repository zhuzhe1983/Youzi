# 柚子与其他本地推理服务共用端口

Pixel 在本地 Mac 处理，交给 Atlas 审核合入，Harbor 随后验证桌面构建。
分支 `pixel/youzi-qwen4-port-20261221`，基于 `main` 的 `3f87db08b`。

## 复现与恢复

在 macOS 27.2.1、M5 Max、128 GB、桌面版 0.14.6（176）上，oMLX 监听
`*:8000`，柚子随后在 `127.0.0.1:8000` 加载 Qwen4。桌面端复用早先的连接，
检查持续返回 404。此时用新连接请求柚子的 `/healthz` 得到 200，短文本也能正常生成。
仅保留 oMLX 监听 8000 时，同一路径返回 404。将柚子固定到空闲的 8001 并重载后，
界面识别了模型，两轮短对话和流式响应通过。两个服务分别运行，未更新安装包。

## 代码和验证

旧版探测一开始就允许地址复用，因此会把已有通配监听的端口判为空闲。
新逻辑先独占试绑。若地址已占用，只有在启用复用后分别试绑回环和通配地址都成功时，
才允许快速重启。探测套接字从不监听或发送数据，服务仍仅监听回环地址。
未改动进程清理、认证或模型路由。自动模式跳过冲突，固定端口模式给出具体的恢复步骤。

旧实现未通过通配地址测试中的三项断言。修复后，开启和关闭端口清理时均通过通配监听和
快速重启测试。Swift 6.4.4 的相邻回归共 455 项通过。另用隔离的设置渲染中英文模型列表，
检查了 375、430 和 560 点宽度的错误提示，修正了在固定高度列表内显示导致的截断。

在仓库根目录执行以下命令可复测核心路径，测试不依赖清理其他进程。

```sh
RAPID_DESKTOP_NO_PORT_SWEEP=1 swift test --package-path apps/rapid-mac \
  --filter 'PortAllocatorTests|PortSweepTests|ServerManagerHealthDeadlineTests|RuntimeHealthMonitorTests|ModelServiceAuthTests|ModelGenerationDefaultsTests|YouziResidentServiceTests|YouziScenarioModelsTests'
```

## 合入注意事项

端口检查和子进程启动之间仍有时间差。若其他进程恰好在此时抢占端口，
需要另行评估进程身份校验。Atlas 请审核端口探测与提示，Harbor 在下次授权构建时
用已有通配监听分别验证自动和固定端口模式。回退时可恢复原桌面构建，
继续为两套服务使用不同端口，避免重现故障。

## 后续功能 · 冲突提示与端口推荐

Pixel 在本机 Mac 上基于 `d9ec24b89` 完成分支
`pixel/youzi-port-recommendation-20261221`。请 Atlas 一并审核前一项修复和本次功能。
Harbor 可在下次授权构建时复核应用内的保存和重载流程。

模型服务和连接工具共用端口设置。打开页面、编辑、刷新、采用建议和启动模型时会检查端口。
检查和推荐只试绑，不触发进程清理。当前实例有运行中的子进程时，设置页会识别自己的端口。
推荐依次尝试后续十个端口、自动选择范围和备用范围，跳过已失败的端口和重复项。
端口不会被预留。建议失效时保留原设置并更新提示，启动时仍要重新分配。
有效的 `RAPID_DESKTOP_PORT` 优先于本机设置，界面会提示用户更改启动环境。

在三个连续端口被占用的环境下，实测输入 `8000` 会推荐 `8003`。另用临时套接字复现通配监听、
抢占推荐端口和重新推荐。用隔离偏好渲染了中英文的模型加载失败与端口编辑界面，
检查了 330、375、430、560 点宽度以及浅色和深色外观。手动保存测试请同时检查
「保存设置」、回车和「使用推荐端口」三条路径。服务运行时应继续显示当前地址，
下次启动才切换到保存的端口。使用自动模式时应跳过冲突，候选全部占用才提示手动选择。

```sh
RAPID_DESKTOP_NO_PORT_SWEEP=1 swift test --package-path apps/rapid-mac \
  --filter 'ModelServicePortDraftTests|PortAllocatorTests|ModelGenerationDefaultsTests|ConnectToolsConfigGateTests|SettingsRouterTests|SettingsVisualFoundationTests|YouziScenarioModelsTests|YouziResidentServiceTests'
```
