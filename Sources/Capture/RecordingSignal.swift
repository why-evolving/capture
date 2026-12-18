import AVFoundation
import CaptureCore

/// Keep PCM local to the serial writer. The UI receives a quantized meter, never audio samples.
struct RecordingSignal: Equatable, Sendable {
  var muted = false
  private(set) var level: Int?
  private var lastTime: Double?
  private var resumeAt: Double?

  mutating func setMuted(_ value: Bool, at time: Double) {
    muted = value
    if !value { resumeAt = time }
    level = nil
    lastTime = nil
  }

  func current(at time: Double) -> Self {
    var result = self
    if let lastTime, time - lastTime > 0.6 { result.level = nil }
    return result
  }

  mutating func process(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
    let now = sample.presentationTimeStamp.seconds
    // A buffered packet captured before unmute is still private.
    if muted || now < (resumeAt ?? -.infinity) { return try Self.silent(sample) }
    if let amplitude = Self.peak(sample) {
      lastTime = now
      level = [0.0005, 0.02, 0.12, 0.55].filter { amplitude > $0 }.count
    }
    return sample
  }

  private static func peak(_ sample: CMSampleBuffer) -> Double? {
    guard let format = sample.formatDescription,
      let spec = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
      spec.mFormatID == kAudioFormatLinearPCM,
      spec.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
      let block = sample.dataBuffer
    else { return nil }
    let length = CMBlockBufferGetDataLength(block)
    guard (1...4_194_304).contains(length) else { return nil }
    var atOffset = 0
    var pointer: UnsafeMutablePointer<Int8>?
    guard
      CMBlockBufferGetDataPointer(
        block, atOffset: 0, lengthAtOffsetOut: &atOffset,
        totalLengthOut: nil, dataPointerOut: &pointer) == noErr, let pointer
    else { return nil }
    // CMBlockBuffer may expose individual planes. Use every channel, including right-only audio.
    func measure(_ data: UnsafeRawBufferPointer) -> Double? {
      func absolute<T: BinaryInteger>(_ type: T.Type, divisor: Double) -> Double {
        var peak = 0.0
        for value in data.bindMemory(to: type) { peak = max(peak, abs(Double(value))) }
        return peak / divisor
      }
      switch (spec.mFormatFlags & kAudioFormatFlagIsFloat != 0, spec.mBitsPerChannel) {
      case (true, 32):
        return Double(data.bindMemory(to: Float.self).reduce(Float(0)) { max($0, abs($1)) })
      case (true, 64): return data.bindMemory(to: Double.self).reduce(0.0) { max($0, abs($1)) }
      case (false, 16): return absolute(Int16.self, divisor: 32768)
      case (false, 32): return absolute(Int32.self, divisor: 2_147_483_648)
      default: return nil
      }
    }
    if atOffset == length { return measure(UnsafeRawBufferPointer(start: pointer, count: length)) }
    var data = Data(count: length)
    return data.withUnsafeMutableBytes { bytes in
      guard
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: length,
          destination: bytes.baseAddress!) == noErr
      else { return nil }
      return measure(UnsafeRawBufferPointer(bytes))
    }
  }

  private static func silent(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
    let invalid = RecordingError.message("无法安全静音，已停止录制。")
    guard let format = sample.formatDescription, let data = sample.dataBuffer,
      CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mFormatID
        == kAudioFormatLinearPCM
    else { throw invalid }
    let length = CMBlockBufferGetDataLength(data)
    var zeros: CMBlockBuffer?
    var copy: CMSampleBuffer?
    guard (1...4_194_304).contains(length),
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: length,
        blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: length,
        flags: 0, blockBufferOut: &zeros) == noErr, let zeros,
      CMBlockBufferFillDataBytes(
        with: 0, blockBuffer: zeros, offsetIntoDestination: 0,
        dataLength: length) == noErr,
      CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: zeros,
        formatDescription: format, sampleCount: sample.numSamples,
        presentationTimeStamp: sample.presentationTimeStamp, packetDescriptions: nil,
        sampleBufferOut: &copy) == noErr, let copy
    else { throw invalid }
    return copy
  }
}
