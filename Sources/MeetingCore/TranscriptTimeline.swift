import Foundation

public struct TimedTranscriptSegment: Sendable, Equatable {
    public var track: TrackKind
    public var segment: TranscriptSegment

    public init(track: TrackKind, segment: TranscriptSegment) {
        self.track = track
        self.segment = segment
    }
}

public extension Transcript {
    /// Both tracks merged into one chronological read order.
    var chronologicalSegments: [TimedTranscriptSegment] {
        tracks
            .flatMap { track in
                track.segments.map {
                    TimedTranscriptSegment(track: track.kind, segment: $0)
                }
            }
            .sorted {
                if $0.segment.startTime != $1.segment.startTime {
                    return $0.segment.startTime < $1.segment.startTime
                }
                return $0.track.rawValue < $1.track.rawValue
            }
    }
}
