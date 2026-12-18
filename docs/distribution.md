# Capture 0.14.0 · 安装与升级 / Installation

**Apple Silicon · macOS 14+ · Public preview · AGPL-3.0-only**

[发行页面 / Release](https://github.com/why-evolving/capture/releases/tag/v0.14.0) · [完整对应源码 / Corresponding Source](https://github.com/why-evolving/capture/archive/refs/tags/v0.14.0.zip) · [更新记录 / Changes](https://github.com/why-evolving/capture/blob/v0.14.0/CHANGELOG.md)

1. 从发行页面下载 `Capture-0.14.0-mac-arm64.zip` 和同名的 `.zip.sha256`。在两份文件所在目录运行下方命令，结果应为 `OK`。来源不明、校验失败或系统提示恶意软件时请停止。
2. 保存未完成的编辑，停止录制并退出旧版。解压后将 `Capture.app` 放进「应用程序」；升级时替换原位置，保留项目与录制原片。不要同时运行两份。
3. 从菜单栏开始。按提示允许屏幕录制；需要麦克风时再授权。系统要求时退出重开。自动滚动和演示组合键提示属于可选能力，见[权限说明](https://github.com/why-evolving/capture/blob/v0.14.0/SECURITY.md)。
4. 新版可读 v1/v2 项目；保存含采集倍率或新效果的项目时可能需要 v3/v4。保留一份旧项目再升级。仅分享成品时请用核对过的 PNG，勿将可编辑项目当作脱敏文件。

```sh
shasum -a 256 -c Capture-0.14.0-mac-arm64.zip.sha256
```

本预览版使用固定的本地签名，**没有 Apple Developer ID 签名，未公证**。校验和可比对下载内容，不能独立证明发布者身份。如果只是开发者无法验证，先核实来源和风险，再参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。不需要安装签名证书或关闭系统防护。受管理设备可能限制安装。

**English.** Download the ZIP and checksum from the release above. Run the command in their directory and expect `OK`. Stop if the source is untrusted, the checksum fails or macOS reports malware. Save edits, stop recording, quit Capture and replace the existing app in Applications. Launch from the menu bar and grant only the permissions you need. Preserve a copy of older projects before saving with new features. Editable projects contain the original image.

This preview uses a local signature, not Apple Developer ID, and is not notarized. A matching checksum alone does not authenticate the publisher. Review [Apple’s guidance](https://support.apple.com/en-us/102445); do not disable security protections or install a signing certificate to run the preview.

## 再分发 / Redistribution

本包附带 LICENSE、NOTICE、中文许可说明和第三方说明。完整对应源码及构建脚本见页首链接。遵照 LICENSE 第 5、6、13 条保留通知、标明修改与日期，在提供二进制时提供对应源码；修改版的远程交互适用第 13 条。允许商业使用。

The complete corresponding source, including build scripts, is linked above. Keep notices and identify changes and dates. Supply corresponding source when distributing a covered binary; see sections 5, 6 and 13 of LICENSE, including the remote interaction requirements for modified versions.
