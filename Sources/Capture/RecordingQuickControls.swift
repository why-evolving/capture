import AppKit
import CaptureCore
import SwiftUI

struct RecordingFormatPicker: View {
  @ObservedObject var controller: RecordingController

  var body: some View {
    CaptureSegments(
      "录制格式",
      selection: Binding(get: { controller.options.format ?? .mp4 }, set: controller.selectFormat),
      options: RecordingFormat.allCases.map { ($0, $0.label) }
    )
    .disabled(controller.isBusy && controller.phase != .selecting)
  }
}

/// Keep the quick panel and the recording settings on the same option bindings. A quick
/// change must restore keyboard focus to the selection, including after a native menu.
extension RecordingController {
  func optionBinding<T>(_ key: WritableKeyPath<RecordingOptions, T>) -> Binding<T> {
    Binding(
      get: { self.options[keyPath: key] },
      set: { value in
        if self.phase == .selecting {
          self.setQuickOption(key, value)
        } else if !self.isBusy {
          self.options[keyPath: key] = value
        }
      })
  }
}

struct GIFProfilePicker: View {
  @ObservedObject var controller: RecordingController

  var body: some View {
    CaptureChoice(
      "GIF 画质与帧率",
      selection: Binding(
        get: { controller.options.gifProfile },
        set: { controller.optionBinding(\.gifQuality).wrappedValue = $0 }),
      options: GIFProfile.allCases.map { ($0, $0.detail) })
  }
}

struct GIFDurationPicker: View {
  @ObservedObject var controller: RecordingController

  var body: some View {
    CaptureSegments(
      "自动停止",
      selection: Binding(
        get: { controller.options.gifSeconds },
        set: { controller.optionBinding(\.gifLimit).wrappedValue = $0 }),
      options: RecordingOptions.gifLimits.map { ($0, "\($0) 秒") })
  }
}

struct RecordingDevicePicker: View {
  @ObservedObject var controller: RecordingController

  var body: some View {
    HStack(spacing: 8) {
      CaptureChoice(
        "麦克风设备",
        selection: Binding(
          get: { controller.options.microphoneID ?? "" },
          set: { controller.optionBinding(\.microphoneID).wrappedValue = $0.isEmpty ? nil : $0 }),
        options: [("", "系统默认麦克风")] + controller.devices.map { ($0.uniqueID, $0.localizedName) })
      Button {
        controller.refreshDevices()
      } label: {
        Image(systemName: "arrow.clockwise").frame(width: 12)
      }.help("刷新麦克风设备").accessibilityLabel("刷新麦克风设备")
    }.disabled(!controller.options.microphone)
  }
}

struct RecordingVolume: View {
  let title: String
  let enabled: Bool
  @Binding var value: Double

  var body: some View {
    HStack(spacing: 8) {
      CaptureSlider(value: $value, in: 0...1)
        .accessibilityLabel(title).accessibilityValue("\(Int(value * 100))%")
      Text(enabled ? "\(Int(value * 100))%" : "关闭").font(.system(size: 11)).monospacedDigit()
        .foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
    }.disabled(!enabled)
  }
}

struct RecordingProblem: View {
  @ObservedObject var controller: RecordingController
  let message: String

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width: 16)
      Text(message).font(.system(size: 12)).lineLimit(2).help(message)
        .frame(maxWidth: .infinity, alignment: .leading)
      if message.contains("屏幕录制权限") {
        Button("屏幕权限设置") { controller.store.openPermissionSettings() }
      } else if !controller.options.isGIF && message.contains("麦克风") {
        Button("麦克风权限设置") {
          NSWorkspace.shared.open(
            URL(
              string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
          )
        }
      }
    }
    .padding(.horizontal, 12).frame(height: 48)
    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
  }
}

/// Three common columns anchor the two modes. Changing format only replaces the controls
/// below the format/scope and start-mode selectors; the countdown and cursor stay put.
struct RecordingQuickControls: View {
  @ObservedObject var controller: RecordingController

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 8) {
        columns {
          HStack(spacing: 12) {
            RecordingFormatPicker(controller: controller).frame(width: 116)
            CaptureSegments(
              "录屏范围",
              selection: Binding(
                get: { controller.options.scope }, set: controller.chooseQuickScope),
              options: RecordingScope.allCases.map { ($0, $0.label) })
          }
        } middle: {
          CaptureSegments(
            "录屏开始方式",
            selection: Binding(
              get: { controller.effectiveAdjustment }, set: controller.setQuickAdjustment),
            options: [(false, "快速录屏"), (true, "框选调整")])
          .disabled(controller.fromScreenshot)
          .help(controller.fromScreenshot ? "由截图切换时需要确认开始录制" : "选择录制开始方式")
        } trailing: {
          actions
        }

        columns {
          if controller.options.isGIF {
            HStack(spacing: 8) {
              StudioLabel("无声循环", systemImage: "repeat")
                .foregroundStyle(CaptureTheme.accentText).frame(width: 84, alignment: .leading)
              GIFProfilePicker(controller: controller)
            }
          } else {
            audio
          }
        } middle: {
          HStack(spacing: 8) {
            if controller.options.isGIF {
              Text("最长").foregroundStyle(.secondary).fixedSize()
              GIFDurationPicker(controller: controller)
            } else {
              CaptureChoice(
                "录屏画质", selection: controller.optionBinding(\.quality),
                options: [(.standard, "1080p"), (.high, "4K")]
              ).frame(width: 92)
              CaptureChoice(
                "录屏帧率", selection: controller.optionBinding(\.framesPerSecond),
                options: [(30, "30 fps"), (60, "60 fps")])
            }
          }
        } trailing: {
          CaptureChoice(
            "开始前倒计时", selection: controller.optionBinding(\.countdown),
            options: [(0, "立即开始"), (3, "倒计时 3 秒"), (5, "倒计时 5 秒")])
        }
        HStack(spacing: 12) {
          if controller.fromScreenshot {
            Button("返回截图") { controller.cancelPreparation() }
              .help("取消录制，恢复原来的冻结截图（Esc）")
          }
          StudioLabel(controller.quickLabel, systemImage: controller.options.scope.symbol)
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
          Spacer(minLength: 0)
          RecordingDemoMenu(demo: controller.demo)
          Toggle("包含鼠标指针", isOn: controller.optionBinding(\.includeCursor))
            .frame(height: 28)
        }.frame(height: 28)
      }
      if controller.quickMore && !controller.options.isGIF {
        details.frame(height: 112)
      }
      if let message = controller.error {
        RecordingProblem(controller: controller, message: message).frame(
          height: 64, alignment: .bottom)
      }
    }
    .font(.system(size: 12))
    .padding(.vertical, 12).padding(.horizontal, 16)
    .frame(width: 660, height: controller.quickPanelHeight)
    .background(CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(CaptureTheme.border))
    .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    .onExitCommand { controller.cancelPreparation() }
  }

  private func columns<Leading: View, Middle: View, Trailing: View>(
    @ViewBuilder leading: () -> Leading, @ViewBuilder middle: () -> Middle,
    @ViewBuilder trailing: () -> Trailing
  ) -> some View {
    HStack(spacing: 0) {
      leading().frame(width: 280)
      middle().frame(width: 184).padding(.leading, 12)
      trailing().frame(width: 136).padding(.leading, 16)
    }.frame(height: StudioMetrics.height)
  }

  private var actions: some View {
    HStack(spacing: 8) {
      if controller.quickReady {
        Button {
          controller.confirmQuickSelection()
        } label: {
          StudioLabel("开始录制", systemImage: "record.circle").frame(maxWidth: .infinity)
        }.buttonStyle(CaptureActionStyle(primary: true, destructive: true))
          .keyboardShortcut(.defaultAction)
      } else {
        StudioLabel(controller.options.shortcut.display, systemImage: "keyboard")
          .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
          .lineLimit(1).frame(maxWidth: .infinity)
          .help("录制时按此快捷键停止")
      }
      Button {
        controller.cancelPreparation()
      } label: {
        Image(systemName: "xmark").frame(width: 12)
      }.help("取消本次录屏（Esc）").accessibilityLabel("取消本次录屏")
    }
  }

  private var audio: some View {
    HStack(spacing: 8) {
      switchButton(
        "电脑声音",
        symbol: controller.options.computerAudio ? "speaker.wave.2" : "speaker.slash",
        enabled: controller.optionBinding(\.computerAudio))
      switchButton(
        "麦克风",
        symbol: controller.options.microphone ? "mic" : "mic.slash",
        enabled: controller.optionBinding(\.microphone))
      Button {
        controller.quickMore.toggle()
      } label: {
        Image(systemName: controller.quickMore ? "chevron.up" : "slider.horizontal.3").frame(
          width: 12)
      }
      .help("麦克风设备与音量").accessibilityLabel(controller.quickMore ? "收起声音设置" : "更多声音设置")
    }
  }

  private func switchButton(_ title: String, symbol: String, enabled: Binding<Bool>) -> some View {
    Toggle(isOn: enabled) {
      HStack(spacing: 4) {
        StudioLabel(title, systemImage: symbol)
        Spacer(minLength: 0)
        Text(enabled.wrappedValue ? "开" : "关").fontWeight(.semibold)
      }
      .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: StudioMetrics.height)
      .foregroundStyle(enabled.wrappedValue ? CaptureTheme.accentText : Color.secondary)
      .background(
        enabled.wrappedValue ? CaptureTheme.accent.opacity(0.09) : CaptureTheme.canvas,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }.toggleStyle(.button).buttonStyle(.plain).accessibilityLabel(title)
  }

  private var details: some View {
    VStack(spacing: 12) {
      Divider()
      HStack(spacing: 12) {
        StudioLabel("输入设备", systemImage: "mic")
        RecordingDevicePicker(controller: controller)
      }
      HStack(spacing: 24) {
        HStack(spacing: 12) {
          StudioLabel("电脑音量", systemImage: "speaker.wave.2").fixedSize()
          RecordingVolume(
            title: "电脑音量", enabled: controller.options.computerAudio,
            value: controller.optionBinding(\.computerVolume))
        }
        HStack(spacing: 12) {
          StudioLabel("麦克风音量", systemImage: "mic").fixedSize()
          RecordingVolume(
            title: "麦克风音量", enabled: controller.options.microphone,
            value: controller.optionBinding(\.microphoneVolume))
        }
      }.frame(height: StudioMetrics.height)
    }
  }
}

/// The same two-mode concept as screenshots, independently persisted for recording.
struct RecordingStartPicker: View {
  @ObservedObject var controller: RecordingController
  static func hint(adjusted: Bool) -> String {
    adjusted ? "拖动选区移动，拖动边角缩放，按回车开始。" : "选定范围后自动开始，可设置倒计时。"
  }

  var body: some View {
    CaptureSegments(
      "录屏选区方式",
      selection: Binding(
        get: { controller.options.allowsRecordingAdjustment },
        set: controller.setRecordingAdjustmentDefault),
      options: [(false, "快速录屏"), (true, "框选调整")])
  }
}
