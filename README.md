# Timetracker

本地优先的 Apple 平台时间账本。所有统计都从 canonical `TimeSegment` 派生,UI、预测、图表和汇总只是可重建的投影。

自用项目,单一维护者;代码、测试与 git 历史即事实来源。

## 平台与能力

| Target | 说明 |
| --- | --- |
| `timetracker` | iPhone / iPad / Mac(Mac Catalyst)主应用(UIKit + SwiftData,可选 iCloud 同步) |
| `timetrackerWidgetExtension` | 桌面小组件(App Group 共享快照) |
| `timetrackerLiveActivityExtension` | Live Activity / 灵动岛 |
| `timetrackerWatchApp` | Apple Watch 三页应用(Active Timers / Quick Start / All Tasks) |

主要功能:任务树与分类、清单进度、多计时器与一分钟内自动续接、手工补录、番茄钟、重复任务(模板 + 当天实例)、Today 时间线与 Heatmap、可解释的预测(显式预计时长优先)、Analytics(gross/wall/overlap)、Inbox 与 AI 建议(OpenAI-compatible endpoint,密钥仅存本机 Keychain)、JSON 导出、App Intents。

## 构建要求

- Xcode 需匹配声明的 SDK:iOS/iPadOS 26.2(Mac Catalyst 对应 macOS 26.2)、watchOS 26.2。
- 自动签名,team `LT98S43NKA`;**不要**用 `CODE_SIGNING_ALLOWED=NO`、空 team 或 ad-hoc 签名让构建"通过"。
- 格式化工具:`brew install swiftformat`。
- clone 后执行一次 `make install-hooks`,安装校验三语种 `.xcstrings` key parity 与 SwiftFormat 的 pre-commit 钩子。

## 常用命令

所有开发命令经 **Makefile** 唯一入口(Xcode `Write Build Info` 构建阶段与 pre-commit 钩子也调用 `make`);Makefile 经系统 `python3`(3.9 即可)调用 `tools/timetracker_tools/` 的纯标准库 Python 模块。

```sh
make help                # 列出全部目标
make test                # Mac Catalyst 单元测试(默认验证入口;TEST_ONLY=timetrackerTests/Suite 聚焦,CONFIGURATION=Release 收集性能证据)
make test-ui-ios         # 在临时 iOS 模拟器中运行界面测试(UI_TEST_ONLY 选择,UI_TEST_DEVICE_TYPE 换机型);make test-ui-macos 在 Mac 上运行
make build-macos         # Mac app 构建(Mac Catalyst)
make build-ios           # iOS app 构建(generic/platform=iOS,含扩展)
make build-install-all   # 构建并安装 iOS+Watch 与 Mac app(默认 Release,复制到 /Applications;.device-install-exclusions 可排除设备)
make export-artifacts    # 归档并导出签名产物(iOS IPA + Mac app/zip,默认到 build/Archives 与 build/Exports)
make localization-check  # 校验三语种 .xcstrings key 一致(也是 pre-commit 闸门,无需 xcodebuild)
make format              # SwiftFormat 原地格式化;make format-check 只读校验
make bump-version        # 发布前手动递增 patch 版本与 build 号(所有 target)
make clean               # 删除 build/ 下的导出、归档与安装产物
```

命令行变量与 shell 环境变量等价(`CONFIGURATION=Release make export-artifacts` 等于 `make CONFIGURATION=Release export-artifacts`);内联构建/测试目标用 `make DEVELOPMENT_TEAM=<team> build-ios`。`make build-info` 由 Xcode 构建阶段自动调用,不是手动门禁。
