import AppKit
import CaptureCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A completed recording was checked before presentation. Keep decoding serial
/// and off the UI thread; at most one frame is waiting to be displayed.
private actor RecordingGIFDecoder {
  struct Frame: Sendable {
    let image: CGImage
    let duration: Duration
    let next: Int
  }

  private let url: URL
  private var source: CGImageSource?

  init(url: URL) { self.url = url }

  private func open() throws -> CGImageSource {
    if let source { return source }
    guard url.isFileURL else { throw CocoaError(.fileReadInvalidFileName) }
    let attrs = try url.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
      let size = attrs.fileSize, (1...RecordingGIF.maximumBytes).contains(size),
      let opened = CGImageSourceCreateWithURL(url as CFURL, nil),
      CGImageSourceGetType(opened) as String? == UTType.gif.identifier,
      (2...RecordingGIF.maximumFrames).contains(CGImageSourceGetCount(opened))
    else { throw CocoaError(.fileReadCorruptFile) }
    source = opened
    return opened
  }

  func frame(at index: Int) throws -> Frame {
    try Task.checkCancellation()
    let source = try open()
    return try autoreleasepool {
      let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
      let decode = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
      defer { CGImageSourceRemoveCacheAtIndex(source, index) }
      guard let width = properties?[kCGImagePropertyPixelWidth] as? Int,
        (1...RecordingGIF.maximumDimension).contains(width),
        let height = properties?[kCGImagePropertyPixelHeight] as? Int,
        (1...RecordingGIF.maximumDimension).contains(height),
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any],
        let delay = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double,
        (RecordingGIF.minimumDelay...RecordingGIF.maximumDuration).contains(delay),
        let image = CGImageSourceCreateImageAtIndex(source, index, decode)
      else { throw CocoaError(.fileReadCorruptFile) }
      return Frame(
        image: image, duration: .seconds(delay), next: (index + 1) % CGImageSourceGetCount(source))
    }
  }
}

@MainActor
final class RecordingGIFPlayback: ObservableObject {
  @Published private(set) var image: CGImage?
  @Published private(set) var playing = false
  @Published private(set) var failed = false
  private var decoder: RecordingGIFDecoder?
  private var task: Task<Void, Never>?
  private var index = 0

  deinit { task?.cancel() }

  func open(_ url: URL, autoplay: Bool) {
    close()
    decoder = RecordingGIFDecoder(url: url)
    display(autoplay: autoplay)
  }

  func close() {
    pause()
    decoder = nil
    index = 0
    image = nil
    failed = false
  }

  func pause() {
    task?.cancel()
    task = nil
    playing = false
  }

  func toggle() {
    guard image != nil else { return }
    if playing { pause() } else { display(autoplay: true) }
  }

  private func display(autoplay: Bool) {
    guard let decoder else { return }
    playing = autoplay
    task = Task { [weak self] in
      var deadline = ContinuousClock.now
      do {
        while let index = self?.index {
          let frame = try await decoder.frame(at: index)
          try Task.checkCancellation()
          self?.image = frame.image
          self?.index = frame.next
          guard autoplay else { return }
          // The encoded delay can include a long stationary interval. Do not
          // add decoding time to every frame or restart the delay on each tick.
          deadline = max(.now, deadline + frame.duration)
          try await Task.sleep(until: deadline, clock: .continuous)
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.failed = true
        self?.playing = false
        self?.image = nil
      }
    }
  }
}

struct RecordingGIFPlayer: View {
  let url: URL
  @ObservedObject var store: AppStore
  let systemReduceMotion: Bool
  @Environment(\.displayScale) private var displayScale
  @ObservedObject var playback: RecordingGIFPlayback

  private var appReduceMotion: Bool { store.preferences.presentation?.reduceMotion == true }
  private var autoplay: Bool { !(appReduceMotion || systemReduceMotion) }
  var body: some View {
    ZStack {
      CaptureTheme.canvas
      if let image = playback.image {
        Image(image, scale: displayScale, label: Text("GIF 动图预览"))
          .resizable().scaledToFit()
          .frame(
            maxWidth: CGFloat(image.width) / displayScale,
            maxHeight: CGFloat(image.height) / displayScale
          )
          .accessibilityValue(playback.playing ? "正在播放" : "已暂停")
      } else if playback.failed {
        Label("无法播放动图，请确认文件仍在本机", systemImage: "exclamationmark.triangle")
          .font(.callout).foregroundStyle(.secondary)
      } else {
        ProgressView("加载动图").controlSize(.small)
      }
    }
    .onAppear { playback.open(url, autoplay: autoplay) }
    .onChange(of: url) { _, newURL in playback.open(newURL, autoplay: autoplay) }
    // Either preference may be enabled after a user-initiated play. Return to
    // the first frame, and never restart a paused preview on preference changes.
    .onChange(of: appReduceMotion) { _, enabled in
      if enabled { playback.open(url, autoplay: false) }
    }
    .onChange(of: systemReduceMotion) { _, enabled in
      if enabled { playback.open(url, autoplay: false) }
    }
    .onDisappear { playback.close() }
  }
}

// Keep playback controls outside the frame, including when the animation fills its preview.
struct RecordingGIFTransport: View {
  @ObservedObject var playback: RecordingGIFPlayback
  var body: some View {
    Button {
      playback.toggle()
    } label: {
      StudioLabel(
        playback.playing ? "暂停" : "播放",
        systemImage: playback.playing ? "pause.fill" : "play.fill")
    }.keyboardShortcut(.space, modifiers: [])
      .disabled(playback.image == nil)
      .accessibilityLabel(playback.playing ? "暂停动图" : "播放动图")
      .help("空格键播放或暂停")
  }
}
