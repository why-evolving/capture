import AVKit
import AppKit
import CaptureCore
import SwiftUI

struct RecordingSetupView: View {
  @ObservedObject var controller: RecordingController

  private var options: RecordingOptions { controller.options }

  var body: some View {
    VStack(spacing: 0) {
      header
      ScrollView {
        if controller.showingRecent {
          recent
            .padding(.horizontal, 24).padding(.bottom, 8)
            .disabled(controller.isBusy || controller.fileBusy)
        } else {
          VStack(spacing: 16) {
            common
            if options.isGIF { gif } else { video }
          }.padding(.horizontal, 24).padding(.bottom, 8)
            .disabled(controller.isBusy || controller.fileBusy)
        }
      }
      .id(controller.showingRecent)
      if let error = controller.error {
        RecordingProblem(controller: controller, message: error)
          .padding(.horizontal, 24).padding(.bottom, 12)
          .disabled(controller.isBusy)
      }
      footer
    }
    .font(.system(size: 12))
    .frame(minWidth: 560, minHeight: 620)
    .background(CaptureTheme.chrome)
    .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
  }

  private var header: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(controller.showingRecent ? "最近作品" : "录制屏幕")
          .font(.system(size: 21, weight: .semibold))
        Text(
          controller.showingRecent
            ? "本机保存的视频、动图和待恢复原片"
            : options.isGIF ? "GIF · 无声循环 · 仅保存在本机" : "MP4 · 最长 60 分钟 · 仅保存在本机"
        )
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      if !controller.showingRecent {
        RecordingFormatPicker(controller: controller).frame(width: 132)
      }
      Button {
        controller.showingRecent.toggle()
        if controller.showingRecent { controller.refreshRecent() }
      } label: {
        StudioLabel(
          controller.showingRecent ? "录屏设置" : "最近作品",
          systemImage: controller.showingRecent ? "arrow.left" : "clock")
      }.disabled(controller.isBusy)
    }.padding(.horizontal, 24).padding(.vertical, 16)
  }

  private var common: some View {
    group {
      row("录制范围", symbol: "viewfinder") {
        CaptureSegments(
          "录制范围", selection: Binding(get: { options.scope }, set: controller.chooseScope),
          options: RecordingScope.allCases.map { ($0, $0.label) })
      }
      VStack(alignment: .leading, spacing: 6) {
        row("开始方式", symbol: "record.circle") {
          RecordingStartPicker(controller: controller)
        }
        Text(RecordingStartPicker.hint(adjusted: options.allowsRecordingAdjustment))
          .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 116)
      }
      row("倒计时", symbol: "timer") {
        CaptureSegments(
          "开始前倒计时", selection: controller.optionBinding(\.countdown),
          options: [(0, "立即"), (3, "3 秒"), (5, "5 秒")])
      }
      row("鼠标指针", symbol: "cursorarrow") {
        HStack {
          RecordingDemoMenu(demo: controller.demo)
          Spacer()
          Toggle("包含鼠标指针", isOn: controller.optionBinding(\.includeCursor))
            .toggleStyle(.switch).controlSize(.small)
        }
      }
    }
  }

  private var video: some View {
    group {
      row("画面质量", symbol: "display") {
        HStack(spacing: 8) {
          CaptureChoice(
            "录屏画质上限", selection: controller.optionBinding(\.quality),
            options: RecordingQuality.allCases.map { ($0, $0.label) })
          CaptureChoice(
            "录屏帧率", selection: controller.optionBinding(\.framesPerSecond),
            options: [(30, "30 fps"), (60, "60 fps")]
          ).frame(width: 112)
        }
      }
      audioRow(
        "电脑声音", symbol: "speaker.wave.2",
        enabled: controller.optionBinding(\.computerAudio),
        volume: controller.optionBinding(\.computerVolume)
      )
      .help("录下电脑播放的声音，可能包含其他应用")
      audioRow(
        "麦克风", symbol: "mic",
        enabled: controller.optionBinding(\.microphone),
        volume: controller.optionBinding(\.microphoneVolume)
      )
      .help("开始录制时才会收音")
      row("输入设备", symbol: "waveform") {
        RecordingDevicePicker(controller: controller)
      }
    }
  }

  private var gif: some View {
    group {
      row("动图画质", symbol: "photo") {
        GIFProfilePicker(controller: controller)
      }
      row("时长上限", symbol: "stopwatch") {
        GIFDurationPicker(controller: controller)
      }
      Divider()
      StudioLabel(
        options.gifProfile == .compact
          ? "轻巧适合聊天分享。到时自动停止，也可提前结束。"
          : "清晰适合演示文字。到时自动停止，也可提前结束。",
        systemImage: "repeat"
      )
      .foregroundStyle(.secondary)
    }
  }

  private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      content()
    }
    .padding(.vertical, 12).padding(.horizontal, 16)
    .background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CaptureTheme.border))
  }

  private func row<Content: View>(
    _ title: String, symbol: String, @ViewBuilder control: () -> Content
  ) -> some View {
    HStack(spacing: 12) {
      StudioLabel(title, systemImage: symbol)
        .font(.system(size: 12, weight: .medium)).frame(width: 104, alignment: .leading)
      control().frame(maxWidth: .infinity)
    }.frame(minHeight: StudioMetrics.height)
  }

  private func audioRow(
    _ title: String, symbol: String, enabled: Binding<Bool>, volume: Binding<Double>
  ) -> some View {
    row(title, symbol: symbol) {
      HStack(spacing: 16) {
        RecordingVolume(title: title + "音量", enabled: enabled.wrappedValue, value: volume)
        Toggle(title, isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
      }
    }
  }

  @ViewBuilder private var recent: some View {
    if controller.recent.isEmpty {
      ContentUnavailableView(
        "还没有录屏", systemImage: "film.stack",
        description: Text("录制完成的视频和 GIF 会保留在这里。")
      )
      .frame(maxWidth: .infinity, minHeight: 280)
    } else {
      LazyVStack(spacing: 0) {
        ForEach(controller.recent) { entry in
          if entry.id != controller.recent.first?.id { Divider().padding(.leading, 60) }
          recentRow(entry)
        }
      }
      .background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CaptureTheme.border))
    }
  }

  private func recentRow(_ entry: RecordingEntry) -> some View {
    HStack(spacing: 12) {
      let icon =
        entry.completed
        ? (entry.options.isGIF ? "repeat" : "play.rectangle") : "arrow.clockwise.circle"
      let color = entry.completed ? CaptureTheme.accent : Color.orange
      Image(systemName: icon)
        .font(.system(size: 15, weight: .medium)).foregroundStyle(color)
        .frame(width: 32, height: 32)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text(entry.fileExtension.uppercased()).fontWeight(.semibold)
            .frame(width: 30, alignment: .leading)
          Text(entry.title).monospacedDigit()
        }
        Text(entry.detail).font(.system(size: 11)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      HStack(spacing: 8) {
        Button(entry.completed ? "预览" : "重试导出") {
          Task { await controller.showResult(entry) }
        }
        Button {
          controller.delete(entry)
        } label: {
          Image(systemName: "trash").frame(width: 12)
        }.accessibilityLabel("删除这段本地录屏").help("删除本地作品")
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
  }

  private var startTitle: String {
    if controller.isBusy { return controller.stateLabel }
    switch options.scope {
    case .display: return options.allowsRecordingAdjustment ? "确认全屏" : "录制全屏"
    case .window: return "选择窗口"
    case .area: return "框选范围"
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      StudioLabel(options.shortcut.display + "  呼出或停止录制", systemImage: "keyboard")
        .foregroundStyle(.secondary)
      Spacer(minLength: 8)
      Button(controller.isBusy ? "取消准备" : "关闭") {
        if controller.isBusy {
          controller.cancelPreparation()
        } else {
          NSApp.keyWindow?.performClose(nil)
        }
      }.disabled(controller.phase == .starting || controller.phase == .finishing)
      if controller.showingRecent {
        Button {
          NSWorkspace.shared.open(controller.root)
        } label: {
          StudioLabel("在 Finder 中打开", systemImage: "folder")
        }.disabled(controller.isBusy || controller.recent.isEmpty)
      } else {
        Button {
          controller.beginQuick()
        } label: {
          StudioLabel(startTitle, systemImage: options.scope.symbol)
        }.buttonStyle(CaptureActionStyle(primary: true))
          .disabled(controller.isBusy || controller.fileBusy).keyboardShortcut(.defaultAction)
      }
    }
    .padding(.horizontal, 24).padding(.vertical, 16)
    .background(CaptureTheme.surface)
    .overlay(alignment: .top) { Divider() }
  }
}

struct RecordingHUD: View {
  @ObservedObject var controller: RecordingController

  var body: some View {
    let options = controller.activeOptions
    let paused = controller.phase == .paused
    let countdown = controller.phase == .countdown
    let status = paused ? Color.orange : (controller.isRecording ? Color.red : CaptureTheme.accent)
    HStack(spacing: 8) {
      ZStack {
        Circle().fill(status.opacity(0.10))
        if options.isGIF {
          Circle().trim(from: 0, to: min(1, controller.seconds / options.durationLimit))
            .stroke(status, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        Image(
          systemName: paused
            ? "pause.fill" : countdown ? "timer" : options.isGIF ? "repeat" : "record.circle"
        )
        .foregroundStyle(status).font(.system(size: 16, weight: .medium))
      }.frame(width: 32, height: 32).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(countdown ? "即将开始" : controller.stateLabel)
          .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        Text(countdown ? "\(controller.countdown) 秒" : controller.elapsedLabel)
          .font(.system(size: 18, weight: .semibold)).monospacedDigit()
      }.frame(width: 78, alignment: .leading)
      Divider().frame(height: 32)
      VStack(alignment: .leading, spacing: 4) {
        if options.isGIF {
          Text("GIF · \(options.gifProfile.label)").fontWeight(.medium)
          Text("无声 · \(options.gifSeconds) 秒自动停止").foregroundStyle(.secondary)
        } else {
          Text("MP4 · \(options.quality == .high ? "4K" : "1080p") · \(options.captureFPS) fps")
            .fontWeight(.medium)
          if controller.isRecording {
            RecordingMeterRow(meters: controller.signals, options: options, paused: paused)
          } else {
            Text(options.audioLabel).foregroundStyle(.secondary)
          }
        }
      }.font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      if controller.isRecording {
        RecordingDrawingButton(demo: controller.demo).disabled(paused).frame(width: 32)
      }
      actions
    }
    .padding(.horizontal, 16).frame(width: 510, height: 72)
    .background(CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(CaptureTheme.border))
    .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
  }

  @ViewBuilder private var actions: some View {
    if controller.isRecording {
      let paused = controller.phase == .paused
      HStack(spacing: 8) {
        Button {
          controller.togglePause()
        } label: {
          StudioLabel(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill")
            .frame(maxWidth: .infinity)
        }
        Button {
          Task { await controller.finish() }
        } label: {
          StudioLabel("停止", systemImage: "stop.fill").frame(maxWidth: .infinity)
        }.buttonStyle(CaptureActionStyle(primary: true, destructive: true))
          .help("停止并保存（\(controller.options.shortcut.display)）")
      }.frame(width: 160)
    } else if controller.phase == .countdown {
      HStack(spacing: 8) {
        Button {
          controller.adjustPreparation()
        } label: {
          StudioLabel("调整", systemImage: "viewfinder").frame(maxWidth: .infinity)
        }
        Button {
          controller.cancelPreparation()
        } label: {
          StudioLabel("取消", systemImage: "xmark").frame(maxWidth: .infinity)
        }
      }.frame(width: 160)
    } else {
      ProgressView().controlSize(.small).frame(width: 32)
    }
  }
}

private typealias RecordingViewState<Value> = SwiftUI.State<Value>

struct RecordingResultView: View {
  @ObservedObject var controller: RecordingController
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  let entry: RecordingEntry
  @RecordingViewState private var playback = RecordingGIFPlayback()

  var body: some View {
    if let clip = controller.editingClip {
      RecordingClipView(controller: controller, entry: entry, clip: Binding(
        get: { controller.editingClip ?? clip },
        set: { updated in
          guard !controller.fileBusy, controller.result == entry, controller.editingClip != nil
          else { return }
          controller.editingClip = updated
        }))
    } else {
      result
    }
  }

  private var result: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 8) {
            Text(entry.isClip ? "剪辑副本已保存" : "已保存到最近作品").font(.system(size: 19, weight: .semibold))
            Text(entry.fileExtension.uppercased()).font(.system(size: 11, weight: .semibold))
              .foregroundStyle(CaptureTheme.accentText).padding(.horizontal, 8).padding(.vertical, 4)
              .background(CaptureTheme.accent.opacity(0.09), in: Capsule())
          }
          Text(controller.resultInfo).font(.system(size: 12)).monospacedDigit().foregroundStyle(
            .secondary)
        }
        Spacer(minLength: 0)
        StudioLabel("拖出文件", systemImage: "arrow.up.forward.square")
          .font(.system(size: 12)).padding(.horizontal, 10).frame(height: 32)
          .foregroundStyle(.secondary).contentShape(Rectangle())
          .overlay(
            RoundedRectangle(cornerRadius: 8).strokeBorder(
              Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
          )
          .help("将文件拖到其他应用或文件夹")
          .onDrag {
            NSItemProvider(contentsOf: entry.url) ?? NSItemProvider(object: entry.url as NSURL)
          }
      }
      Group {
        if entry.options.isGIF {
          RecordingGIFPlayer(
            url: entry.url, store: controller.store, systemReduceMotion: systemReduceMotion,
            playback: playback)
        } else {
          RecordingPlayer(url: entry.url)
        }
      }.frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity)
        .background(CaptureTheme.canvas)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CaptureTheme.border))
      if let error = controller.error {
        Text(error).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        if entry.options.isGIF {
          RecordingGIFTransport(playback: playback)
        }
        Button {
          controller.selectFormat(entry.options.format ?? .mp4)
          controller.beginQuick(forceAdjustment: controller.options.scope == .display)
        } label: {
          StudioLabel("再录一段", systemImage: "record.circle")
        }
        if !entry.options.isGIF {
          Button {
            controller.beginClip(entry)
          } label: {
            StudioLabel("剪辑", systemImage: "scissors")
          }
          .accessibilityLabel("剪辑")
          .disabled(RecordingClip(duration: controller.resultDuration) == nil)
          .help(controller.resultDuration < RecordingClip.minimum
            ? "视频短于 0.1 秒，无法剪辑" : "裁剪视频副本或生成 GIF")
        }
        Spacer(minLength: 4)
        if let feedback = controller.copyFeedback {
          StudioLabel(feedback, systemImage: "checkmark.circle.fill")
            .font(.system(size: 12)).foregroundStyle(CaptureTheme.accentText)
        }
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([entry.url])
        } label: {
          Image(systemName: "folder").frame(width: 12)
        }.accessibilityLabel("在 Finder 中显示").help("在 Finder 中显示")
        Button {
          controller.copyResult(entry)
        } label: {
          StudioLabel(entry.options.isGIF ? "复制 GIF" : "复制文件", systemImage: "doc.on.doc")
        }.keyboardShortcut("c", modifiers: .command)
          .buttonStyle(CaptureActionStyle(primary: entry.options.isGIF))
        Button {
          controller.saveResult(entry)
        } label: {
          StudioLabel("另存为…", systemImage: "square.and.arrow.down")
        }.buttonStyle(CaptureActionStyle(primary: !entry.options.isGIF))
          .keyboardShortcut("s", modifiers: .command)
      }.disabled(controller.fileBusy)
    }
    .padding(24).frame(minWidth: 620, minHeight: 480).background(CaptureTheme.chrome)
    .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
  }
}

struct RecordingPlayer: NSViewRepresentable {
  let url: URL
  func makeNSView(context: Context) -> RecordingPlayerHost { RecordingPlayerHost(url: url) }
  func updateNSView(_ view: RecordingPlayerHost, context: Context) {}
  static func dismantleNSView(_ view: RecordingPlayerHost, coordinator: ()) { view.stop() }
}
final class RecordingPlayerHost: NSView {
  let video = AVPlayerView()
  private let poster = NSImageView()
  private let play = CapturePanelButton(caption: "", target: nil, action: nil)
  private var imageTask: Task<Void, Never>?
  init(url: URL) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = CaptureTheme.canvasNS.cgColor
    video.isHidden = true
    video.controlsStyle = .inline
    video.videoGravity = .resizeAspect
    video.player = AVPlayer(url: url)
    poster.imageScaling = .scaleProportionallyUpOrDown
    play.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
    play.imagePosition = .imageOnly
    play.target = self
    play.action = #selector(startPlaying)
    play.toolTip = "播放录屏"
    play.setAccessibilityLabel("播放录屏")
    play.keyEquivalent = " "
    addSubview(video)
    addSubview(poster)
    addSubview(play)
    imageTask = Task { [weak self] in
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 1600, height: 1000)
      do {
        let frame = try await generator.image(at: .zero)
        guard !Task.isCancelled else { return }
        self?.poster.image = NSImage(cgImage: frame.image, size: .zero)
      } catch {}
    }
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func layout() {
    super.layout()
    video.frame = bounds
    poster.frame = bounds
    play.frame = CGRect(x: bounds.midX - 25, y: bounds.midY - 25, width: 50, height: 50)
  }
  @objc private func startPlaying() {
    poster.isHidden = true
    video.isHidden = false
    play.isHidden = true
    video.player?.play()
    window?.makeFirstResponder(video)
  }
  func stop() {
    imageTask?.cancel()
    imageTask = nil
    video.player?.pause()
    video.player = nil
  }
}
