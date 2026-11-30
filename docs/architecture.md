# 掌桌的维护边界

正式入口是`WorkspaceApp → AppDelegate → WorkspaceController`。控制台管理`PortraitWorkspace`与`WorkspaceLauncher`；前者拥有虚拟显示器，后者只在已有屏幕上绘制触摸友好的普通WindowServer浮层。

手机画面和远控输入由OPPO互联负责。`OPPOConnection.prepare`只在用户点击时重启已安装的OPPO后台，让它在虚拟屏创建后重新枚举屏幕。预览失败或重新打开控制台不会自动重启OPPO。

本机预览独立复用该显示器。`PreviewStreamer`负责采集和编码，`PreviewTransport`只监听127.0.0.1，`DesktopClient`解码，`PreviewCanvas`显示最新帧。节能、控制台关闭或最小化停止这条链，虚拟屏与应用栏继续存在。窗口与快捷键操作不依赖预览开关。

窗口归属与危险操作校验由`DesktopApps.swift`管理。固定与最近应用共用偏好存储，固定最多4个、最近最多3个且去重。

`WorkspaceControllerChecks`、`WorkspaceDemo`和`WorkspaceLauncherProbe`只参与WORKSPACE_TESTING构建。旧Android/Tailscale服务与独立CLI已经移出主工程，生产App不打包测试helper。

显示名称来自`assets/branding.json`；构建时生成Swift常量、虚拟屏名称宏和Info.plist。保留`com.kozono.loupe.host`、原签名身份、Loupe可执行文件名、日志与偏好路径，避免此次展示名迁移连带改变用户设置。
