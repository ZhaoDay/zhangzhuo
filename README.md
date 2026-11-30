# 掌桌

手机上的 Mac 工作区。Mac 创建适合手机比例的虚拟屏，手机通过 OPPO 互联操作其中的 Mac 应用；掌桌提供应用选择、窗口控制和常用快捷键。

当前需要 macOS 14 或更新版本，以及已经安装并配对的 O+Connect/OPPO 互联。无需自家的 Android APK。当前使用同一个 Mac 登录用户和输入会话。

## 使用

1. 打开掌桌，选屏幕比例，推荐 9:17。
2. 工作区就绪后点“准备 OPPO 连接”，再在手机选择“掌桌”屏幕。准备会短暂中断当前 OPPO 连接。
3. 手机底栏依次为“应用”“切换”“最小化”。点“应用”打开浮层；“切换”切回上一个工作区应用，再点可切回来；“最小化”收起工作区前面的窗口。固定应用最多4个、最近应用最多3个，固定顺序在控制台拖拽配置。
4. “移入当前 App”移入前台窗口，“送回主屏”送回当前工作区窗口。退出应用会作用整个应用，请留意应用自身的保存提示。
5. 开启“节能模式”暂停本机预览，手机与应用栏继续工作。关闭或最小化控制台也会暂停预览。
6. 点击 Dock 或菜单栏的掌桌重新打开控制台。“回到主屏”用于返回鼠标和 Dock；长期不用时退出掌桌释放虚拟屏。

系统设置中需要允许辅助功能；使用本机预览时还需要屏幕录制权限。更新保留原Bundle ID、签名身份及偏好键，固定应用和比例无需重新配置。部分应用的最小窗口宽度可能大于手机虚拟屏宽度。

## 构建和安装

```sh
scripts/build-app.sh
# 正常退出已运行的掌桌/Loupe后执行：
scripts/install-app.sh
open "$HOME/Applications/掌桌.app"
```

需要 Xcode Command Line Tools、Python 3 和 rg。正式包只包含工作区代码，不包含旧远控服务器、Android工程或Demo helper。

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

## 工程

工程目录建议使用 `zhangzhuo`（掌桌的拼音）。

- `macos/`：App入口、虚拟屏、窗口与应用管理、浮层、本机预览。
- `assets/branding.json`：统一产品名称、简介、版本；内部Bundle ID和可执行文件名保持原值。
- `assets/MakeIcon.swift`：代码生成图标，导出ICNS和单色菜单栏图标。
- `tests/`：开发专用检查和空窗口，正式构建排除。
- `scripts/`：构建、安装和验收。
- `docs/`：架构、验收与历史评估。

仓库包含当前掌桌源码。旧 Android/Gradle、独立推流实验、本机交接、运行日志和历史迁移材料保存在本地备份中。
