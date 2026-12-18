import CaptureCore
import SwiftUI

/// Only this meter row redraws at 8 Hz. The HUD clock and application menu stay on their own cadence.
@MainActor final class RecordingMeters: ObservableObject {
  typealias Source = RecordingWriter.Source
  @Published private(set) var levels: [Source: Int] = [:]
  @Published private(set) var muted: Set<Source> = []
  private weak var writer: RecordingWriter?
  private var task: Task<Void, Never>?
  func begin(writer: RecordingWriter?, options: RecordingOptions) {
    end()
    guard !options.isGIF, options.computerAudio || options.microphone, let writer else { return }
    self.writer = writer
    task = Task { [weak self, weak writer] in
      while !Task.isCancelled {
        guard let fresh = await writer?.meters(), !Task.isCancelled else { return }
        let levels = fresh.compactMapValues(\.level)
        if self?.levels != levels { self?.levels = levels }
        try? await Task.sleep(for: .milliseconds(125))
      }
    }
  }
  func end() {
    task?.cancel()
    task = nil
    writer = nil
    muted = []
    levels = [:]
  }
  func toggle(_ source: Source) {
    guard let writer, source != .video else { return }
    if !muted.insert(source).inserted { muted.remove(source) }
    writer.setMuted(muted.contains(source), source: source)
  }
  deinit { task?.cancel() }
}

struct RecordingMeterRow: View {
  @ObservedObject var meters: RecordingMeters
  let options: RecordingOptions
  let paused: Bool

  var body: some View {
    HStack(spacing: 6) {
      channel(.computer, enabled: options.computerAudio, gain: options.computerVolume)
      channel(.microphone, enabled: options.microphone, gain: options.microphoneVolume)
    }
  }
  private func channel(_ source: RecordingWriter.Source, enabled: Bool, gain: Double) -> some View {
    let computer = source == .computer
    let title = computer ? "电脑声音" : "麦克风"
    let muted = meters.muted.contains(source)
    let level = meters.levels[source]
    let status =
      !enabled
      ? "关闭"
      : gain == 0
        ? "0%"
        : muted
          ? "静音"
          : paused ? "暂停" : level == nil ? "等待" : level == 0 ? "无声" : ""
    let symbol = computer ? "speaker" : "mic"
    let name =
      muted || !enabled || gain == 0 ? symbol + ".slash" : computer ? "speaker.wave.2" : symbol
    let hint = !enabled ? "录前未开启" : gain == 0 ? "录前音量为 0" : muted ? "点击恢复" : "点击临时静音"
    let value = status == "" ? "有信号，\(level ?? 0) 格" : status == "等待" ? "暂无信号" : status
    return Button {
      meters.toggle(source)
    } label: {
      HStack(spacing: 5) {
        Image(systemName: name).frame(width: 16)
        if status.isEmpty {
          HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { index in
              Capsule().fill(
                index <= (level ?? 0) ? CaptureTheme.accent : Color.secondary.opacity(0.22)
              )
              .frame(width: 4, height: 4 + CGFloat(index) * 2)
            }
          }.frame(width: 24)
        } else {
          Text(status).frame(width: 24)
        }
      }
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(muted ? Color.orange : enabled ? Color.primary : Color.secondary)
      .frame(width: 62, height: 25)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .disabled(!enabled || gain == 0)
      .help(title + " · " + value + " · " + hint)
      .accessibilityLabel(title).accessibilityValue(value).accessibilityHint(hint)
  }
}
