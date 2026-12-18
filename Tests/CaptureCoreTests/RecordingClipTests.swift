import Testing

@testable import CaptureCore

@Test func recordingClipRequiresExplicitShorteningAndChecksSource() throws {
  for invalid in [Double.nan, -0.1, .infinity, 0, 0.099, RecordingLimits.maximumSeconds + 31] {
    #expect(RecordingClip(duration: invalid) == nil)
  }
  var clip = try #require(RecordingClip(duration: 258.12))
  clip.move(starting: true, to: 125.75)
  clip.move(starting: false, to: 158.5)
  #expect(clip.isValid(for: 258.12))
  #expect(!clip.isValid(for: 258.0))
  clip.format = .gif
  #expect(clip.needsShorterGIF && !clip.isValid(for: 258.12))
  #expect(clip.start == 125.75 && clip.end == 158.5)
  clip.shortenGIF()
  #expect(clip.start == 125.75 && clip.end == 140.75 && clip.isValid(for: 258.12))
  clip.reset()
  #expect(clip.start == 0 && clip.end == 258.12 && clip.needsShorterGIF)
}

@Test func recordingClipBoundaryNudgesNeverCross() throws {
  var clip = try #require(RecordingClip(duration: 10.3))
  clip.move(starting: true, to: 5)
  clip.move(starting: false, to: 0)
  #expect(abs(clip.length - 0.1) < 0.000001 && clip.isValid(for: 10.3))
  clip.move(starting: false, to: 50)
  clip.move(starting: true, to: 60)
  #expect(clip.end == 10.3 && abs(clip.start - 10.2) < 0.000001)
  clip.move(starting: true, to: -1)
  clip.move(starting: false, to: .nan)
  #expect(clip.start == 0 && clip.end == 10.3)
}
