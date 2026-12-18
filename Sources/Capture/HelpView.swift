import SwiftUI
import CaptureCore

private typealias GuideState<Value> = SwiftUI.State<Value>

enum GuideTopic: String, CaseIterable {
    case capture = "截图与选区", recording = "录屏与 GIF", editing = "编辑与分享", settings = "设置与权限"
}

struct GuideEntry: Identifiable {
    let topic: GuideTopic
    let title: String
    let keys: String?
    let detail: String
    var id: String { title }

    init(_ topic: GuideTopic, _ title: String, _ keys: String?, _ detail: String) {
        self.topic = topic
        self.title = title
        self.keys = keys
        self.detail = detail
    }

    static func results(for preferences: AppPreferences, topic: GuideTopic, query: String) -> [Self] {
        let recording = preferences.recording ?? RecordingOptions.defaults(captureShortcut: preferences.shortcut)
        let entries: [Self] = [
            .init(.capture, "选中窗口或拖出范围", preferences.shortcut.display,
                  "画面定格后，虚线跟随鼠标。单击或回车锁定窗口，再移动、缩放或标记。也可以直接拖选，快速截图模式下松手即复制，按住 ⌥ 松手可临时调整。"),
            .init(.capture, "切换任务与重选", "1 – 4",
                  "数字键切换截图、提取文字、长截图或录屏，Tab 隐藏或显示任务栏。空格开关窗口预选；初次拖选时按住空格平移，松开继续拉伸；选定后按空格重选，按 Esc 返回上次选区。从截图转录屏会先确认范围。"),
            .init(.capture, "取色与精确尺寸", "Z  /  ⌥ 方向键",
                  "按住 Z 放大，保持按住时按 C 复制色值。点尺寸可设比例、宽高和连续沿用。粗框单个气泡或按钮，点「贴合内容」预览虚线，回车采用或 Esc 保留原框。⌥ 方向键按物理像素移动；拖动工具栏左侧点阵可给选区让位。"),
            .init(.capture, "画箭头、方框或遮挡", "V  指针",
                  "A 箭头、R 方框、L 直线、O 椭圆、P 画笔、T 文字、N 序号、H 高亮、M 像素化、B 实心遮挡。点已有标记改颜色和粗细，选绘图工具改下一笔。按 Delete 删除。"),
            .init(.capture, "移动与复制标记", "⇧ 点选  /  ⌘D",
                  "指向已有线条或箭头，出现端点后直接拖。按住 ⇧ 多选，⌘D 或按住 ⌥ 拖动可创建副本。点工具下方的选项切换聚光、定位标签、水印和涂抹。"),
            .init(.capture, "复制或保存选区", "↩  /  ⌘C",
                  "回车或 ⌘C 复制图片，⌘S 另存 PNG，⌘P 置顶且不改剪贴板。输入文字时回车完成，⇧↩ 换行。分享隐私内容前请用实心遮挡。"),
            .init(.capture, "复制前检查隐私", nil,
                  "在更多截图选项开启，或框选后点「查找敏感信息」。核对文字、二维码，再用「补画遮挡」盖住漏项。部分遮住的码仍可能被读出。开启本地历史时，核对过的记录只存已确认的合并内容。检查不覆盖另存、拖放或编辑后复制。"),
            .init(.capture, "提取文字与二维码", "⇧⌘C",
                  "快捷键只复制正文，只有二维码时先核对。点「提取文字」后可在图上点行或码，也可按 Tab、⇧Tab 逐项定位，再按 ⌘C 复制片段或 ⌥↩ 实心遮挡。校对正文后停止图上定位。Esc 取消定位、返回选区。"),
            .init(.capture, "长截图", nil,
                  "先撤销选区标记，框住正文。开始后可上下慢滚或点「自动下滚」，失配时回滚少许或调整接缝。点「裁头尾」暂停并按像素修边；Esc 保留原图。也能直接「结束并复制」。"),
            .init(.recording, "开始和停止录制", recording.shortcut.display,
                  "快捷键沿用上次格式。菜单栏可直接选「录视频」或「录 GIF」。浮条切换格式时保留选区，录制中可暂停、继续，再按快捷键停止。"),
            .init(.recording, "调整范围与倒计时", nil,
                  "快速录屏默认松手后倒计时，点「调整」可返回选区。「框选调整」允许先拖动框内移动、拖动边角缩放，再回车开始。"),
            .init(.recording, "录一段 GIF 动图", nil,
                  "「轻巧」适合聊天，「清晰」适合文字。选 5、10 或 15 秒自动停止，也可提前停止。GIF 无声循环，不改变视频的声音设置。完成后可复制、拖出或另存。"),
            .init(.recording, "录电脑声音和麦克风", nil,
                  "视频支持独立开启两路声音，麦克风默认关闭。双音源混音会预留音量余量，建议回放确认。GIF 不采集声音。"),
            .init(.recording, "演示与剪辑副本", nil,
                  "录制时可临时画箭头和方框，或静音已开启的声源。录完视频打开「剪辑副本」，调整起止时间，保留原片并输出 MP4 或无声 GIF。"),
            .init(.recording, "找回作品", nil,
                  "停止后可以播放、另存或复制文件。关闭窗口不会删除本地作品。从菜单栏「最近录屏与 GIF」或录屏设置的「最近作品」重新打开。"),
            .init(.editing, "自动美化与默认预设", nil,
                  "打开「自动美化」后，在新截图的编辑器中点选预设，或在选区选好预设并完成截图，下次就会沿用。临时换样式用「仅本图应用」。想固定某一款，可在菜单栏选择固定预设或在预设库点「设为截图默认」。"),
            .init(.editing, "看清原始像素", "100%",
                  "适应窗口可能缩小预览。100% 按屏幕像素显示，超出部分可滚动。1× PNG 保留原始像素；2×、3× 只会放大。原图对比不影响复制和导出。"),
            .init(.editing, "撤销和重做", "⌘Z  /  ⇧⌘Z",
                  "选中标注后可拖动，Delete 删除，手绘每笔可单独撤销。文字输入框仍使用系统的复制、粘贴和撤销。"),
            .init(.editing, "导出成品与保存项目", "⌘S  /  ⇧⌘S",
                  "⌘C 复制成品，⌘S 导出图片，⇧⌘S 保存可编辑项目。.capture 文件含未遮挡的原图，请只分享检查过的 PNG 或 JPEG。系统分享需手动选择目标。"),
            .init(.editing, "补遮挡、去美化与重新复制", nil,
                  "编辑不会自动覆盖剪贴板。修改后再点「复制」才是新版。在截后缩略图的更多菜单或编辑器的「导出」选「复制无美化版」，会保留裁剪、标注、遮挡与倍率。「复制并保存 PNG」只选本次位置；原始截图不含编辑和遮挡。"),
            .init(.editing, "多张截图并排对照或拼图", nil,
                  "到「最近截图」依次勾选 2–6 张。两张默认并排，多张默认纵向。工作台可以重排，也能选择无美化版再统一美化；裁剪、标注和遮挡仍保留。生成的是新图片。"),
            .init(.editing, "恢复置顶图片的鼠标交互", nil,
                  "滚轮缩放，右键还原尺寸。菜单栏「置顶图片」可暂时隐藏全部，显示时保留位置和穿透状态；选「恢复全部交互」取消穿透。置顶只复制当时的成品。"),
            .init(.settings, "更改快捷键", nil,
                  "在「设置 → 通用」点快捷键框再按组合键，至少包含 ⌘、⌥ 或 ⌃。松手完成，Esc 取消。录入时两组快捷键都会暂停。"),
            .init(.settings, "已授权却无法截图", nil,
                  "截图、长截图和录屏需屏幕录制权限。麦克风仅在你开启并开始录视频后收音。授权后退出并重新打开当前版本，在设置中刷新权限。避免同时运行多个版本，更新时请保持签名一致。"),
            .init(.settings, "登录时启动", nil,
                  "在「设置 → 通用」开启后，下次登录 Mac 时自动出现在菜单栏。等待批准时点「打开系统登录项」允许 Capture，返回后自动刷新。关闭开关不会退出当前应用。"),
            .init(.settings, "本地历史与隐私", "⌘W",
                  "关闭窗口后仍驻留菜单栏。历史默认关闭，退出前请保存图片。开启后保留原图和编辑信息 7 或 30 天，最多 32 张或 256 MB，收藏也计入。关闭历史不会删除已有记录。")
        ]
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            if term.isEmpty { return entry.topic == topic }
            return [entry.topic.rawValue, entry.title, entry.detail, entry.keys ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
}

struct HelpView: View {
    @ObservedObject var store: AppStore
    @GuideState private var topic: GuideTopic = .capture
    @GuideState private var query: String

    init(store: AppStore, search: String = "") {
        self.store = store
        _query = GuideState(initialValue: search)
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = GuideEntry.results(for: store.preferences, topic: topic, query: term)
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Text("使用指南").font(.system(size: 20, weight: .semibold))
                Spacer()
                TextField("搜索功能或快捷键", text: $query).textFieldStyle(CaptureFieldStyle(trailingInset: 28))
                    .frame(width: 220).accessibilityLabel("搜索全部主题")
                    .overlay(alignment: .trailing) {
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 28, height: 28)
                            }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                        }
                    }
            }
            if term.isEmpty {
                CaptureSegments("帮助主题", selection: $topic, options: GuideTopic.allCases.map { ($0, $0.rawValue) })
            } else {
                HStack {
                    Text("全部主题 · \(entries.count) 条结果").foregroundStyle(.secondary)
                    Spacer()
                    Button("返回" + topic.rawValue) { query = "" }
                }
            }
            if entries.isEmpty {
                ContentUnavailableView("没有找到相关功能", systemImage: "magnifyingglass",
                                       description: Text("试试「箭头」「麦克风」或「快捷键」。"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { entry in
                            if entry.id != entries.first?.id { Divider() }
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(entry.title).font(.system(size: 14, weight: .semibold))
                                    Spacer()
                                    if let keys = entry.keys {
                                        Text(keys).font(.system(size: 12, weight: .medium, design: .rounded))
                                            .padding(.horizontal, 8).frame(minHeight: 24)
                                            .background(CaptureTheme.canvas, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                                Text(entry.detail).font(.system(size: 13)).lineSpacing(4).textSelection(.enabled)
                                    .foregroundStyle(Color.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
                            }.padding(.vertical, 14)
                        }
                    }.padding(.horizontal, 16).background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }.id(term.isEmpty ? topic.rawValue : term)
            }
        }.font(.system(size: 12)).padding(24).background(CaptureTheme.chrome)
            .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    }
}
