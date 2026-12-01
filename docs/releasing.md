# 测试版发布

掌桌仅提供 M 系列 Mac 的 DMG。测试版采用 ad hoc 签名，未经过 Apple 公证；首次安装说明应明确“隐私与安全性 → 仍要打开”及辅助功能、屏幕录制权限。

## 1. 准备版本

在 `assets/branding.json` 更新 `version`、递增 `build`，设置与版本一致的 `releaseTag`，格式为 `v版本-beta.序号`。当前为 `v0.6.0-beta.1`。更新对应的 `docs/releases/` 发布说明。

## 2. 构建 DMG

```sh
scripts/package-dmg.sh
```

脚本使用独立的 `build/release/`，重新构建 arm64 应用；Swift 与 Objective-C 的最低系统目标均为 macOS 14。默认的本机 production/development 构建仍保留原签名选择，发布脚本固定使用 ad hoc 签名。应用设置页显示测试版标签。

发布前检查 Bundle ID、版本、测试版标签、架构、二进制与 Info.plist 的最低系统版本、签名结构、图标和使用说明；拒绝开发 helper 和测试入口。DMG 含掌桌.app、Applications 拖拽入口和安装说明。

输出：

```text
output/releases/v0.6.0-beta.1/
  Zhangzhuo-0.6.0-beta.1-arm64.dmg
  SHA256SUMS.txt
```

已有同名 DMG 或校验文件时脚本会拒绝覆盖。需要重新打包时先保留或移走旧文件；发布新版本应递增版本／测试序号。失败时不会留下临时 staging。

## 3. 验收

校验磁盘映像与 SHA256，只读挂载后再次检查应用，确认 Applications 指向 `/Applications`，包内没有开发材料；复制到临时目录后再校验签名。更新或安装前正常退出掌桌，避免同时运行多个工作区进程。

```sh
cd output/releases/v0.6.0-beta.1
shasum -a 256 -c SHA256SUMS.txt
```

本地 `codesign --verify` 只验证签名结构，不代表 Apple 公证或首次下载通过 Gatekeeper。测试版被 Gatekeeper 拦截时按安装说明处理，不要求关闭系统整体安全保护。macOS 14 编译通过也不能替代旧系统实机运行测试；发布说明应保留当前验收范围。

## 4. GitHub Release

提交并推送经过验收的源码后，核对版本、提交和安装包对应。到仓库 Releases 创建草稿，标签使用 `v0.6.0-beta.1`，选择本次提交，勾选 **Pre-release**。

上传 DMG 和 SHA256SUMS.txt，将 `docs/releases/v0.6.0-beta.1.md` 的正文放入发布说明。确认附件与说明完整后再公开发布。README 下载入口指向 Releases 列表，避免测试版被 `/releases/latest` 忽略。

也可在登录 GitHub CLI 后创建草稿：

```sh
gh release create v0.6.0-beta.1 \
  output/releases/v0.6.0-beta.1/Zhangzhuo-0.6.0-beta.1-arm64.dmg \
  output/releases/v0.6.0-beta.1/SHA256SUMS.txt \
  --target "$(git rev-parse HEAD)" \
  --title '掌桌 0.6.0 Beta 1' \
  --notes-file docs/releases/v0.6.0-beta.1.md \
  --prerelease --draft
```

构建和打包脚本只生成本地文件，不创建标签、提交代码或发布 Release。
