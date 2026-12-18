import AVKit
import CaptureCore
import SwiftUI

/// Preview applies the same half-open range as the export. No free scrubber can escape its bounds.
@MainActor final class RecordingClipPreview: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var playing = false
  @Published private(set) var failed = false
  @Published private(set) var still: CGImage?
  private var imageRequest: Task<Void, Never>?
  private var generation = 0
  private var ended: NSObjectProtocol?

  func open(_ url: URL, clip: RecordingClip) {
    close()
    let item = AVPlayerItem(url: url)
    player.replaceCurrentItem(with: item)
    ended = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.stop() }
    }
    position(clip)
  }
  func position(_ clip: RecordingClip, ending: Bool = false, play: Bool = false) {
    stop()
    guard let item = player.currentItem else { return }
    let token = generation
    let scale: CMTimeScale = 60_000
    item.forwardPlaybackEndTime = CMTime(seconds: clip.end, preferredTimescale: scale)
    player.isMuted = clip.format == .gif
    // Show the final included image, never a frame from the following scene.
    let point = ending ? max(clip.start, clip.end - 1 / Double(scale)) : clip.start
    let moment = CMTime(seconds: point, preferredTimescale: scale)
    imageRequest?.cancel()
    if !play {
      // Keep continuous drags responsive: decode just the latest position, at preview resolution.
      imageRequest = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(35))
          let generator = AVAssetImageGenerator(asset: item.asset)
          generator.maximumSize = CGSize(width: 1600, height: 1000)
          generator.requestedTimeToleranceBefore = .zero
          generator.requestedTimeToleranceAfter = .zero
          let image = try await generator.image(at: moment)
          guard !Task.isCancelled, token == self?.generation else { return }
          self?.still = image.image
          self?.failed = false
        } catch {
          guard !Task.isCancelled, token == self?.generation else { return }
          self?.still = nil
          self?.failed = true
        }
      }
      return
    }
    player.seek(
      to: moment,
      toleranceBefore: .zero, toleranceAfter: .zero
    ) { [weak self] ok in
      Task { @MainActor in
        guard let self, token == self.generation else { return }
        self.failed = !ok || item.status == .failed
        if !self.failed {
          self.still = nil
          self.playing = true
          self.player.play()
        }
      }
    }
  }
  func stop() {
    generation += 1
    player.pause()
    playing = false
  }
  func close() {
    stop()
    imageRequest?.cancel()
    still = nil
    if let ended { NotificationCenter.default.removeObserver(ended) }
    ended = nil
    player.replaceCurrentItem(with: nil)
  }
}

private struct RecordingClipSurface: NSViewRepresentable {
  let player: AVPlayer
  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .none
    view.videoGravity = .resizeAspect
    view.player = player
    return view
  }
  func updateNSView(_ view: AVPlayerView, context: Context) {}
  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

struct RecordingClipView: View {
  @ObservedObject var controller: RecordingController
  let entry: RecordingEntry
  @Binding var clip: RecordingClip
  @StateObject private var preview = RecordingClipPreview()

  var body: some View {
    VStack(spacing: 14) {
      HStack(spacing: 12) {
        StudioLabel("剪辑副本", systemImage: "scissors").font(.system(size: 18, weight: .semibold))
        Text("选中 " + time(clip.length)).monospacedDigit().foregroundStyle(.secondary)
        Spacer()
        CaptureSegments("副本格式", selection: $clip.format, options: [(.mp4, "MP4"), (.gif, "GIF")])
          .frame(width: 136)
      }.disabled(controller.fileBusy)
      RecordingClipSurface(player: preview.player)
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, minHeight: 156, maxHeight: .infinity)
        .background(CaptureTheme.canvas)
        .overlay {
          if let image = preview.still {
            ZStack {
              CaptureTheme.canvas
              Image(image, scale: 1, label: Text("选段边界预览")).resizable().scaledToFit()
            }
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CaptureTheme.border))
        .overlay {
          if preview.failed {
            CaptureTheme.canvas.overlay {
              Text("无法预览，请重新打开原片").padding().background(.regularMaterial)
            }
          }
        }
      VStack(spacing: 6) {
        edge(starting: true)
        edge(starting: false)
        HStack(spacing: 8) {
          Button {
            if preview.playing { preview.stop() } else { preview.position(clip, play: true) }
          } label: {
            StudioLabel(
              preview.playing ? "停止预览" : "播放选段",
              systemImage: preview.playing ? "stop.fill" : "play.fill")
          }.keyboardShortcut(.space, modifiers: [])
          Button("重置") {
            clip.reset()
            preview.position(clip)
          }
          Spacer(minLength: 0)
          if clip.format == .gif {
            if clip.needsShorterGIF {
              Button("取选段前 15 秒") {
                clip.shortenGIF()
                preview.position(clip, ending: true)
              }
            } else {
              Text("无声 · 最长 15 秒").foregroundStyle(.secondary)
            }
            CaptureChoice(
              "GIF 画质与帧率", selection: $clip.profile,
              options: GIFProfile.allCases.map { ($0, $0.detail) }
            ).frame(width: 175)
          } else {
            Text("原片保留在最近作品").foregroundStyle(.secondary)
          }
        }.padding(.top, 4)
      }.disabled(controller.fileBusy)
      Divider()
      HStack(spacing: 12) {
        Button(controller.fileBusy ? "取消生成" : "返回原片") {
          controller.cancelClip()
        }.keyboardShortcut(.cancelAction)
        if let issue = controller.clipProblem {
          Text(issue).lineLimit(2).help(issue).foregroundStyle(.orange)
        } else if controller.fileBusy {
          ProgressView().controlSize(.small)
          Text("正在生成副本…").foregroundStyle(.secondary)
        } else if clip.needsShorterGIF {
          Text("请将 GIF 选段缩短至 15 秒以内").foregroundStyle(.orange)
        }
        Spacer(minLength: 0)
        Button(clip.format == .gif ? "生成 GIF" : "生成 MP4 副本") {
          preview.stop()
          controller.exportClip(clip, from: entry)
        }.keyboardShortcut(.defaultAction)
          .buttonStyle(CaptureActionStyle(primary: true)).fixedSize()
          .disabled(controller.fileBusy || clip.needsShorterGIF)
      }
    }
    .padding(22).frame(minWidth: 620, minHeight: 480)
    .background(CaptureTheme.chrome)
    .font(.system(size: 12)).buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    .onAppear { preview.open(entry.url, clip: clip) }
    .onChange(of: clip.format) { _, _ in preview.position(clip) }
    .onDisappear { preview.close() }
  }

  private func edge(starting: Bool) -> some View {
    let title = starting ? "起点" : "终点"
    let seconds = starting ? clip.start : clip.end
    let value = Binding<Double>(
      get: { starting ? clip.start : clip.end },
      set: {
        clip.move(starting: starting, to: $0)
        preview.position(clip, ending: !starting)
      })
    return HStack(spacing: 10) {
      Text(title).foregroundStyle(.secondary)
      Text(time(seconds)).fontWeight(.medium).monospacedDigit().frame(
        width: 72, alignment: .leading)
      CaptureSlider(value: value, in: 0...clip.duration)
        .accessibilityLabel(title).accessibilityValue(time(seconds))
      Stepper(
        title, value: value, in: 0...clip.duration, step: 1 / Double(entry.options.captureFPS)
      )
      .labelsHidden().fixedSize().help("以一帧为步长调整" + title)
    }.frame(height: 25)
  }

  private func time(_ seconds: Double) -> String {
    let ticks = Int((seconds * 100).rounded())
    return String(format: "%02d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
  }
}
