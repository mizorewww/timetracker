<p align="center">
  <img src="DesignAssets/AppIcon.svg" width="96" alt="">
</p>

# Timetracker

iPhone、iPad、Mac 和 Apple Watch 上的计时应用：给任务计时，然后看清时间花在了哪里。

数据存在本机，可以用自己的 iCloud 在设备之间同步。没有账号，也没有服务器。界面支持简体中文、繁体中文和英文。

![Mac 上的“今日”页](DesignAssets/Screenshots/mac-today.png)

| 今日 | 任务 | 专注 | 分析 |
| --- | --- | --- | --- |
| ![今日](DesignAssets/Screenshots/iphone-today.png) | ![任务](DesignAssets/Screenshots/iphone-tasks.png) | ![专注](DesignAssets/Screenshots/iphone-focus.png) | ![分析](DesignAssets/Screenshots/iphone-analytics.png) |

截图里是演示数据。

## 功能

- **计时**：可以同时跑多个计时器。停止后一分钟内重新开始同一个任务，会接着上一条记录。忘了计时可以事后补录。
- **任务**：任务可以分类、嵌套，带清单、备注、预计时长、截止日期和数量目标，也可以每天重复。
- **专注**：番茄钟，专注时长、休息和轮数由自己的计划决定。
- **分析**：按日、周、月查看时间分布、专注轮次和热力图。同时跑几个计时器时，“累计时间”把它们加起来，“实际时间”只算一次。
- **预测**：根据预计时长或清单进度，估算任务还要多久。
- **收件箱**：先记下来，以后再整理。
- **AI 助手**（可选）：为收件箱里的内容推荐去处，或者按一句话生成任务计划，确认后才会写入。需要自己填写兼容 OpenAI 的端点和 API 密钥，密钥只存在本机的钥匙串里。
- **系统集成**：小组件、实时活动与灵动岛、Apple Watch 应用、快捷指令。
- **导出**：所有记录可以导出为 JSON。

## 安装

没有现成的安装包，需要自己用 Xcode 构建。

### 要求

- 带有 iOS 26.2 和 watchOS 26.2 或更新 SDK 的 Xcode
- 系统版本：iOS / iPadOS 26.2、macOS 26.2、watchOS 26.2 或更新
- Apple 开发者账号（iCloud、App Group 和推送需要签名）

### 步骤

```sh
git clone https://github.com/mizorewww/timetracker.git
cd timetracker
open timetracker.xcodeproj
```

在 Xcode 里选择 `timetracker` scheme 和目标设备，然后运行。依赖由 Swift Package Manager 自动下载。

工程里的团队、bundle ID、App Group 和 iCloud 容器属于维护者的账号。用别的账号构建时，要把它们换成自己的，包括 `*.entitlements`、`AppCloudSync.swift` 和 `WidgetSnapshotStore.swift` 里的标识符。

维护者可以用一条命令装到所有已连接的 iPhone、iPad 和这台 Mac：

```sh
make build-install-all
```

## 使用

1. 在“任务”页新建一个任务。
2. 点任务旁的 ▶ 开始计时，再点一次停止。小组件、手表和快捷指令里也可以。
3. 在“今日”看当天的时间线，在“分析”看一段时间的分布。

想先看看有数据的样子，可以在 Debug 构建的启动参数（Scheme → Run → Arguments）里加上：

```
-TimeTrackerAutomaticDemoDataModeOverride replaceOnLaunch
```

演示数据存在单独的文件里，不碰真实记录，也不会同步。

快捷指令提供这些操作：开始计时、停止计时、停止全部计时、查看正在运行的计时、添加到收件箱、打开应用。

iCloud 同步默认开启，可以在“设置 → 数据与同步”里关闭，下次启动时生效。

## 开发

```sh
brew install swiftformat
make install-hooks   # clone 之后执行一次：提交前检查翻译和代码格式
```

| 命令 | 作用 |
| --- | --- |
| `make test` | 单元测试，在 Mac 上运行 |
| `make test-ui-ios` | 界面测试，使用临时模拟器 |
| `make test-ui-macos` | 在 Mac 上运行界面测试，期间会占用鼠标和键盘 |
| `make build-ios` / `make build-macos` | 构建 |
| `make format` | 格式化代码 |
| `make localization-check` | 检查三种语言的翻译是否齐全 |
| `make export-artifacts` | 导出签名后的 IPA 和 Mac 应用 |

`make help` 列出全部命令。只跑一部分测试：`make test TEST_ONLY=timetrackerTests/<测试类>`。

主应用用 UIKit 编写，Mac 版是 Mac Catalyst；小组件、实时活动和手表应用用 SwiftUI；数据存储用 SwiftData。给编码代理的规则在 [AGENTS.md](AGENTS.md)。

## 支持与贡献

这是一个人维护的自用项目。发现问题可以开 [issue](https://github.com/mizorewww/timetracker/issues)。

## 致谢

- [SnapKit](https://github.com/SnapKit/SnapKit)、[MarkdownView](https://github.com/Lakr233/MarkdownView)、[OpenAI](https://github.com/MacPaw/OpenAI)
- [FlowDown](https://github.com/Lakr233/FlowDown)：界面与动画的设计参考

## 许可

仓库目前没有附带开源许可证。
