# 掌桌

随身 Mac。Mac 创建适合手机比例的虚拟屏，手机通过支持显示器切换的远控应用操作其中的 Mac 应用；掌桌提供应用选择、窗口控制和常用快捷键。

需要 M 系列 Mac、macOS 14 或更新版本，以及支持选择 Mac 显示器的远控应用。已实测 OPPO 互联和 iPhone 上 ToDesk 的显示器切换。无需掌桌专用的手机客户端。当前使用同一个 Mac 登录用户和输入会话。

## 下载安装

从 **[GitHub Releases 下载测试版 DMG](https://github.com/ZhaoDay/zhangzhuo/releases)**，打开后把“掌桌.app”拖入 Applications（应用程序）。当前仅提供 M 系列 Mac 版本，旧版 macOS 的兼容性仍在收集实机反馈。

测试版尚未经过 Apple 公证。首次被拦截时，到 **系统设置 → 隐私与安全性 → 仍要打开**，确认后再打开掌桌。随后允许辅助功能；需要本机预览时，再允许屏幕录制。更新前先退出掌桌，用新版替换旧版；签名变化后可能需要重新授权权限。

安装包内附有简短安装说明，完整操作见[使用说明](docs/usage.md)。

## 快速上手

1. 打开掌桌，在“工作区”页启用工作区并选择比例：竖屏推荐 **9:17**，横屏推荐 **17:9**。
2. 允许掌桌使用辅助功能；使用本机预览时，再允许屏幕录制。
3. 在远控应用中连接 Mac，选择 **Zhangzhuo Workspace** 显示器。
4. 在工作区底栏点“应用”选择 App，用“切换”和“最小化”操作窗口。
5. 更换比例、切换设备预设或更新掌桌后，在远控应用中重新选择工作区。

完整说明见 **[使用说明](docs/usage.md)**，包含窗口移动与缩放、固定应用、快捷按钮、截图、设备预设、节能模式和常见问题。安装版也可在控制台 **设置 → 使用说明** 中离线查看。

## 控制台

| 页面 | 用途 |
| --- | --- |
| 工作区 | 启用／停用虚拟屏，选择比例、设备预设、菜单位置和尺寸，返回主屏 |
| 本机预览 | 在电脑上查看和测试工作区，打开独立预览窗口，设置节能模式 |
| 固定应用 | 配置最多 6 个常用 App，拖拽排序 |
| 快捷按钮 | 配置最多 4 个可命名快捷按钮，选择当前应用或系统全局范围 |
| 本机工具 | 查看连接状态，按需重启 OPPO 或 ToDesk 连接 |
| 设置 | 选择外观、查看版本与权限、打开使用说明 |

“回到主屏”带回鼠标和 Dock；“全部送回主屏”移动工作区中的应用窗口并保留最小化状态。关闭控制台不会停用工作区，点击 Dock 或菜单栏中的掌桌可以重新打开。

## 构建和安装

```sh
scripts/build-app.sh
# 正常退出已运行的掌桌/Loupe后执行：
scripts/install-app.sh
open "$HOME/Applications/掌桌.app"
```

需要 Xcode Command Line Tools、Python 3 和 rg。构建固定为 arm64，Swift 和 Objective-C 均以 macOS 14 为最低目标。正式包只包含工作区代码，不包含旧远控服务器、Android工程或Demo helper。

构建默认使用本机已有的“Loupe Dev”签名身份；没有该身份时使用 ad hoc 签名，也可自行指定：

```sh
SIGNING_IDENTITY="你的代码签名身份" scripts/build-app.sh
# 使用 ad hoc 签名：
SIGNING_IDENTITY=- scripts/build-app.sh
```

更新已有安装时应保持原签名身份；更换签名后可能需要重新授予辅助功能和屏幕录制权限。

```sh
scripts/build-app.sh --development
```

开发包位于`build/development/掌桌 Dev.app`，额外编译专用窗口、Demo和Launcher/预览验收。验收方法见[开发验证](docs/development.md)。

生成可下载的测试版安装包：

```sh
scripts/package-dmg.sh
```

脚本重新构建 `build/release/掌桌.app`，采用 ad hoc 签名，检查版本、架构、最低系统版本和包内内容，生成 DMG 与 SHA256 校验文件。输出位于 `output/releases/v0.6.0-beta.1/`，不会安装或替换本机应用。发布步骤见[测试版发布](docs/releasing.md)。

## 工程

工程目录建议使用 `zhangzhuo`（掌桌的拼音）。

- `macos/`：App入口、虚拟屏、窗口与应用管理、浮层、本机预览。
- `assets/branding.json`：统一产品名称、虚拟屏名称、简介、版本；内部Bundle ID和可执行文件名保持原值。
- `assets/MakeIcon.swift`：代码生成图标，导出ICNS和单色菜单栏图标。
- `tests/`：开发专用检查和空窗口，正式构建排除。
- `scripts/`：构建、安装和验收。
- `docs/`：使用说明、架构和开发验收。

仓库包含当前掌桌源码。旧 Android/Gradle、独立推流实验、本机交接、运行日志和历史迁移材料保存在本地备份中。
