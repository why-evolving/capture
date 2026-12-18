# 来源与第三方组件

来源登记：Swift Package清单、源码/资源及图标生成脚本。

| 内容 | 来源与处理 |
| --- | --- |
| 应用及CaptureCore源码 | 本仓库维护的Swift代码；开发过程中使用AI辅助。未发现直接导入的外部项目源码文件 |
| 包依赖 | Package.swift未声明外部Swift包依赖；没有vendored第三方库 |
| 应用图标 | scripts/make-icon.swift通过CoreGraphics生成几何图形，无外部图片素材 |
| 系统符号、字体及框架 | 调用macOS提供的系统符号/字体/AppKit、SwiftUI、ScreenCaptureKit、Vision、AVFoundation、AVKit、VideoToolbox、ServiceManagement、Carbon 等；不将SDK、系统字体或符号资源包作为独立素材分发；适用Apple相应条款 |
| UI设计 | 使用本仓库设计；不包含竞品图标、截图、视频或品牌素材 |
| 示例与测试图像/音频 | 由测试代码生成；公开展示图片仅选应用自身生成的示例界面，不使用真实聊天、个人截图或环境麦克风 |
| README展示资源 | 原创矢量封面与应用生成示例界面；PNG移除附加元数据，未使用私人截图或竞品素材。见[资源来源](https://github.com/why-evolving/capture/blob/v0.14.0/docs/assets/readme/README.md) |
| GitHub Actions | 通过官方actions/checkout获取源码，不将Action源码包含进应用 |

本记录是文件与来源检查结果，不是全网代码相似性检索、商标清查或法律上的不侵权保证。竞品名称仅用于标识研究对象，不表示关联或认可。未来新增依赖、复制代码片段或外部素材时，必须先核对许可、保留来源/通知并更新此表；无法核实的素材不得发布。

只对有权授权的项目代码应用仓库LICENSE，不能以本项目的AGPL许可覆盖第三方权利。AI辅助生成也不免除来源核对义务。
