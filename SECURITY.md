# 安全与隐私 / Security

## 分享前看最后一张图

- 截图、识别、编辑和录制在本机处理。系统分享、拖出、复制和另存会把内容交给所选目标；剪贴板、云同步目录和其他应用可能继续传递内容。
- 识别可能漏掉文字或二维码。局部盖住的码仍可能被读出。使用不透明实心遮挡，覆盖整块内容，重新复制并复核最终 PNG。**无美化版保留遮挡；原始截图和可编辑项目包含未遮挡原图。**
- 核对后保存的自动历史使用合并图；这不会清除之前的版本、已有项目、原片或其他应用收到的内容。录屏不会继承静态截图的遮挡。请仅采集有权处理或分享的内容。

## 什么时候会用到系统权限

| 能力 | 权限与限制 |
| --- | --- |
| 截图、长图、视频、GIF | 按用户操作采集屏幕；视频的电脑声音可单独选择。GIF 无声 |
| 视频解说 | 仅在启用麦克风时使用麦克风权限。开始前检查音源和目标 |
| 长截图自动下滚 | 可选。需要辅助功能事件发送权限，目标窗口或前台应用改变时停止自动操作；也可手动滚动 |
| 演示提示 | 可选。点击波纹使用鼠标点击位置；组合键提示需输入监控，仅检测 ⌘C / V / S / Z 和 ⇧⌘Z 的状态，不录入文字，安全输入时不显示快捷键。提示会成为录制画面的一部分 |
| 登录时启动 | 在设置中主动切换，状态由系统管理 |

## 报告问题

请用应用生成的样例复现，提供版本号、操作和脱敏错误。不要向 Issue 或 PR 上传真实截图、录屏、项目、配置、日志原件、授权数据库、令牌或签名材料。

疑似安全漏洞请使用 [GitHub 私密报告](https://github.com/why-evolving/capture/security/advisories/new)。不要公开尚未修复的漏洞、第三方数据或凭据。常规 CI 不接收签名私钥，不采集真实桌面或环境麦克风。

**English:** Use [private vulnerability reporting](https://github.com/why-evolving/capture/security/advisories/new). Reproduce with synthetic examples. Never attach secrets, user media or editable projects. Check the final export: originals and project files can reveal redacted pixels. Auto-scroll and recording shortcut hints are optional and require additional system permissions. GIFs are silent; recordings do not inherit screenshot redactions.
