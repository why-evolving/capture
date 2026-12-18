import Foundation

/// A half-open selection in seconds. The source duration is read from the asset, never the player.
public struct RecordingClip: Equatable, Sendable {
  public static let minimum = 0.1
  public let duration: Double
  public private(set) var start: Double
  public private(set) var end: Double
  public var format = RecordingFormat.mp4
  public var profile = GIFProfile.compact

  public init?(duration: Double) {
    guard duration.isFinite,
      (Self.minimum...(RecordingLimits.maximumSeconds + 30)).contains(duration)
    else { return nil }
    self.duration = duration
    start = 0
    end = duration
  }
  public var length: Double { end - start }
  public var needsShorterGIF: Bool {
    format == .gif && length > RecordingGIF.maximumDuration + 0.000001
  }

  public mutating func move(starting: Bool, to seconds: Double) {
    guard seconds.isFinite else { return }
    if starting {
      start = max(0, min(end - Self.minimum, seconds))
    } else {
      end = min(duration, max(start + Self.minimum, seconds))
    }
  }

  public mutating func shortenGIF() {
    guard needsShorterGIF else { return }
    end = start + RecordingGIF.maximumDuration
  }
  public mutating func reset() {
    start = 0
    end = duration
  }
  public func isValid(for actualDuration: Double) -> Bool {
    actualDuration.isFinite && abs(actualDuration - duration) < 0.000_01
      && start >= 0 && end <= duration && length >= Self.minimum - 0.000_001 && !needsShorterGIF
  }
}
