# 开发验证

对外名称为“掌桌”。品牌来自 `assets/branding.json`；Bundle ID和可执行文件名保留原值。构建通过 `SIGNING_IDENTITY` 选择签名，默认优先使用本机已有的Loupe Dev身份，否则使用ad hoc签名；更新已有安装时保持同一签名身份。

```sh
scripts/build-app.sh --development
```

开发构建生成 `build/development/掌桌 Dev.app`、包内 Demo helper，以及独立的 `Workspace Fixture.app` 空窗口。正式构建排除 Demo、集成检查和浮层诊断入口。

浮层检查借用当前虚拟屏，不新建屏幕；从控制台或日志确认显示器 ID 后执行：

```sh
scripts/run-tests.sh launcher DISPLAY_ID
```

浮层检查覆盖三个底栏按钮的触控尺寸，以及主屏或搜索框持有焦点时的最小化、快速连点保护、上一个应用往返切换和最小化恢复。窗口移出工作区后，操作和切换历史都必须拒绝该窗口。

预览与固定应用检查需要先正常退出掌桌/Loupe。每项检查创建一个工作区，结束后释放；依次执行，避免多个同身份进程和虚拟屏：

```sh
scripts/run-tests.sh preview
scripts/run-tests.sh pinned
```

这些检查只操作专用空窗口。预览检查设置自己的节能/10 fps基线，再验证采集、编码、解码、最小化、重开控制台和鼠标回主屏；结束时恢复已有预览设置。固定应用检查暂时修改固定和最近列表，结束时恢复。检查会操作本机焦点和鼠标，运行期间请暂时避免操作电脑。

每次输出保存到独立的 `build/validation/` 目录，失败会返回非零状态；不以进程退出成功代替 JSON 中的 `passed`。首次失败证据保留。日志仍在 `~/Library/Logs/Loupe.log`。

自动检查不操作 OPPO 服务或手机。更新应用会更换虚拟屏 ID，手机实测需点击“准备 OPPO 连接”并重新选择“掌桌”屏幕。实际手机触控、OPPO切屏和能耗仍需独立验收。
