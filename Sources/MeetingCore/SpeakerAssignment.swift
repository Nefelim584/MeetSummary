import Foundation

enum SpeakerAssigner {
    /// Fixed label for microphone (me) or the 1:1 fast path (them).
    static func labelFixed(_ track: TrackTranscript, speaker: String) -> TrackTranscript {
        var updated = track
        updated.warnings = track.warnings.filter {
            $0.kind != .speakerUncertain && $0.kind != .speakerOverlap
        }
        updated.segments = track.segments.map { segment in
            var segment = segment
            segment.speaker = speaker
            segment.speakerConfidence = 1
            segment.overlapRatio = 0
            segment.warnings = segment.warnings.filter {
                $0.kind != .speakerUncertain && $0.kind != .speakerOverlap
            }
            segment.words = segment.words.map { word in
                var word = word
                word.speaker = speaker
                word.speakerConfidence = 1
                word.overlapRatio = 0
                return word
            }
            return segment
        }
        return updated
    }

    static func assign(
        _ track: TrackTranscript,
        turns: [DiarizationTurn],
        fallbackSpeaker: String
    ) -> TrackTranscript {
        let offset = track.startOffsetSeconds
        let meetingTurns = turns
            .map {
                DiarizationTurn(
                    speakerID: $0.speakerID,
                    startTime: $0.startTime + offset,
                    endTime: $0.endTime + offset,
                    confidence: $0.confidence
                )
            }
            .sorted { lhs, rhs in
                if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
                if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
                return lhs.speakerID < rhs.speakerID
            }

        var updated = track
        updated.warnings = track.warnings.filter {
            $0.kind != .speakerUncertain && $0.kind != .speakerOverlap
        }

        var sweep = TurnSweep(turns: meetingTurns, fallbackSpeaker: fallbackSpeaker)
        var segments: [TranscriptSegment] = []
        var segmentCounter = 0

        for original in track.segments {
            let baseWarnings = original.warnings.filter {
                $0.kind != .speakerUncertain && $0.kind != .speakerOverlap
            }

            // Preserve segments that have no word-level timestamps by assigning using the
            // segment's own [startTime, endTime] span instead of dropping them.
            if original.words.isEmpty {
                let id = "\(track.kind.rawValue)-\(segmentCounter)"
                segmentCounter += 1

                let assignment = sweep.assign(
                    startTime: original.startTime,
                    endTime: max(original.startTime, original.endTime)
                )
                let warnings = buildSegmentWarnings(
                    base: baseWarnings,
                    segmentID: id,
                    confidence: original.confidence,
                    speakerConfidence: assignment.confidence,
                    overlap: assignment.overlap
                )
                segments.append(
                    TranscriptSegment(
                        id: id,
                        startTime: original.startTime,
                        endTime: original.endTime,
                        text: original.text,
                        confidence: original.confidence,
                        words: [],
                        warnings: warnings,
                        speaker: assignment.speaker,
                        speakerConfidence: assignment.confidence,
                        overlapRatio: assignment.overlap
                    )
                )
                continue
            }

            var run: [TranscriptWord] = []

            func flush() {
                guard let first = run.first, let last = run.last else {
                    run = []
                    return
                }
                let id = "\(track.kind.rawValue)-\(segmentCounter)"
                segmentCounter += 1

                let speaker = first.speaker ?? fallbackSpeaker
                let text = SegmentBuilder.join(run.map(\.text))
                let confidence = average(run.map(\.confidence))
                let speakerConfidence = average(run.compactMap(\.speakerConfidence))
                let overlap = average(run.compactMap(\.overlapRatio))

                let words = run.enumerated().map { index, word -> TranscriptWord in
                    var word = word
                    word.id = "\(id)-\(index)"
                    word.speaker = speaker
                    return word
                }

                let warnings = buildSegmentWarnings(
                    base: baseWarnings,
                    segmentID: id,
                    confidence: confidence,
                    speakerConfidence: speakerConfidence,
                    overlap: overlap
                )

                segments.append(
                    TranscriptSegment(
                        id: id,
                        startTime: first.startTime,
                        endTime: last.endTime,
                        text: text,
                        confidence: confidence,
                        words: words,
                        warnings: warnings,
                        speaker: speaker,
                        speakerConfidence: speakerConfidence,
                        overlapRatio: overlap
                    )
                )
                run = []
            }

            for word in original.words {
                let assignment = sweep.assign(
                    startTime: word.startTime,
                    endTime: word.endTime
                )
                var assigned = word
                assigned.speaker = assignment.speaker
                assigned.speakerConfidence = assignment.confidence
                assigned.overlapRatio = assignment.overlap

                if let last = run.last, last.speaker != assigned.speaker {
                    flush()
                }
                run.append(assigned)
            }
            flush()
        }

        updated.segments = segments
        return updated
    }

    private static func buildSegmentWarnings(
        base: [TranscriptWarning],
        segmentID: String,
        confidence: Float,
        speakerConfidence: Float,
        overlap: Float
    ) -> [TranscriptWarning] {
        var warnings = base.map { warning -> TranscriptWarning in
            var copy = warning
            if copy.segmentID != nil {
                copy.segmentID = segmentID
            }
            return copy
        }
        if confidence < 0.5, !warnings.contains(where: { $0.kind == .lowConfidence }) {
            warnings.append(
                TranscriptWarning(
                    kind: .lowConfidence,
                    message: "low confidence \(format(confidence))",
                    segmentID: segmentID
                )
            )
        }
        if speakerConfidence < 0.5,
           !warnings.contains(where: { $0.kind == .speakerUncertain }) {
            warnings.append(
                TranscriptWarning(
                    kind: .speakerUncertain,
                    message: "uncertain speaker assignment",
                    segmentID: segmentID
                )
            )
        }
        if overlap > 0.2, !warnings.contains(where: { $0.kind == .speakerOverlap }) {
            warnings.append(
                TranscriptWarning(
                    kind: .speakerOverlap,
                    message: "overlapping speech \(format(overlap))",
                    segmentID: segmentID
                )
            )
        }
        return warnings
    }

    private static func average(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Float(values.count)
    }

    private static func format(_ value: Float) -> String {
        String(format: "%.2f", value)
    }
}

/// Amortized O(W + T) sorted two-pointer sweep over diarization turns with deterministic
/// tie-breaking by `speakerID` for both overlapping and gap-nearest assignments.
private struct TurnSweep {
    private let turns: [DiarizationTurn]
    private let fallbackSpeaker: String

    private var nextIndex = 0
    private var active: [DiarizationTurn] = []
    private var lastEnded: DiarizationTurn?
    private var lastQueryStart: TimeInterval = -.infinity

    init(turns: [DiarizationTurn], fallbackSpeaker: String) {
        self.turns = turns
        self.fallbackSpeaker = fallbackSpeaker
    }

    mutating func assign(
        startTime: TimeInterval,
        endTime: TimeInterval
    ) -> (speaker: String, confidence: Float, overlap: Float) {
        let duration = max(0.001, endTime - startTime)
        guard !turns.isEmpty else {
            return (fallbackSpeaker, 0.1, 0)
        }

        // Guard against any out-of-order timestamps by resetting sweep state only when needed.
        if startTime < lastQueryStart {
            nextIndex = 0
            active.removeAll(keepingCapacity: true)
            lastEnded = nil
        }
        lastQueryStart = startTime

        // Admit every turn that starts at or before this interval ends.
        while nextIndex < turns.count, turns[nextIndex].startTime <= endTime {
            active.append(turns[nextIndex])
            nextIndex += 1
        }

        // Prune turns that ended strictly before this interval starts, tracking the rightmost one.
        if !active.isEmpty {
            var writeIndex = 0
            for readIndex in 0..<active.count {
                let turn = active[readIndex]
                if turn.endTime < startTime {
                    if Self.isBetterLeftCandidate(turn, than: lastEnded) {
                        lastEnded = turn
                    }
                } else {
                    active[writeIndex] = turn
                    writeIndex += 1
                }
            }
            if writeIndex < active.count {
                active.removeSubrange(writeIndex..<active.count)
            }
        }

        var overlaps: [String: TimeInterval] = [:]
        var qualities: [String: Float] = [:]
        for turn in active {
            let overlap = max(
                0,
                min(endTime, turn.endTime) - max(startTime, turn.startTime)
            )
            if overlap > 0 {
                overlaps[turn.speakerID, default: 0] += overlap
                qualities[turn.speakerID] = max(
                    qualities[turn.speakerID] ?? 0,
                    turn.confidence
                )
            }
        }

        if let best = overlaps.min(by: { lhs, rhs in
            if lhs.value != rhs.value {
                return lhs.value > rhs.value
            }
            return lhs.key < rhs.key
        }) {
            let total = overlaps.values.reduce(0, +)
            let confidence = min(1, Float(best.value / duration))
                * max(0.1, qualities[best.key] ?? 0.5)
            let other = max(0, total - best.value)
            return (best.key, confidence, min(1, Float(other / duration)))
        }

        // No positive overlap: choose the nearest turn deterministically (distance, then speakerID).
        var nearest: DiarizationTurn?
        var nearestDistance = TimeInterval.infinity

        func consider(_ candidate: DiarizationTurn) {
            let dist = Self.distance(startTime: startTime, endTime: endTime, turn: candidate)
            if dist < nearestDistance
                || (dist == nearestDistance && candidate.speakerID < (nearest?.speakerID ?? "")) {
                nearestDistance = dist
                nearest = candidate
            }
        }

        for turn in active {
            consider(turn)
        }
        if let lastEnded {
            consider(lastEnded)
        }
        if nextIndex < turns.count {
            consider(turns[nextIndex])
        }

        guard let nearest else {
            return (fallbackSpeaker, 0.1, 0)
        }
        return (nearest.speakerID, 0.2 * max(0.1, nearest.confidence), 0)
    }

    private static func isBetterLeftCandidate(
        _ candidate: DiarizationTurn,
        than current: DiarizationTurn?
    ) -> Bool {
        guard let current else { return true }
        if candidate.endTime != current.endTime {
            return candidate.endTime > current.endTime
        }
        return candidate.speakerID < current.speakerID
    }

    private static func distance(
        startTime: TimeInterval,
        endTime: TimeInterval,
        turn: DiarizationTurn
    ) -> TimeInterval {
        if endTime < turn.startTime {
            return turn.startTime - endTime
        }
        if turn.endTime < startTime {
            return startTime - turn.endTime
        }
        return 0
    }
}

enum SpeakerIDMapper {
    static func canonicalize(
        _ turns: [DiarizationTurn],
        prefix: String,
        track: TrackKind,
        startOffset: TimeInterval = 0
    ) -> (turns: [DiarizationTurn], speakers: [SpeakerInfo]) {
        let sorted = turns
            .filter { $0.endTime > $0.startTime }
            .sorted { lhs, rhs in
                if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
                if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
                return lhs.speakerID < rhs.speakerID
            }

        var order: [String] = []
        var firstSeen: [String: TimeInterval] = [:]
        for turn in sorted {
            if !order.contains(turn.speakerID) {
                order.append(turn.speakerID)
                firstSeen[turn.speakerID] = turn.startTime
            }
        }

        var mapping: [String: String] = [:]
        var speakers: [SpeakerInfo] = []
        for (index, rawID) in order.enumerated() {
            let canonical = "\(prefix)\(index)"
            mapping[rawID] = canonical
            speakers.append(
                SpeakerInfo(
                    id: canonical,
                    displayName: SpeakerStore.defaultDisplayName(for: canonical),
                    color: SpeakerStore.color(forIndex: index),
                    track: track,
                    firstSeen: firstSeen[rawID].map { $0 + startOffset }
                )
            )
        }

        let canonicalTurns = sorted.map {
            DiarizationTurn(
                speakerID: mapping[$0.speakerID] ?? "\(prefix)0",
                startTime: $0.startTime,
                endTime: $0.endTime,
                confidence: $0.confidence
            )
        }
        return (canonicalTurns, speakers)
    }
}

enum SpeakerStatsBuilder {
    static func stats(from transcript: Transcript) -> [SpeakerStats] {
        var talkTime: [String: TimeInterval] = [:]
        var turns: [String: Int] = [:]
        var words: [String: Int] = [:]

        for track in transcript.tracks {
            for segment in track.segments {
                guard let speaker = segment.speaker else { continue }
                turns[speaker, default: 0] += 1
                if segment.words.isEmpty {
                    talkTime[speaker, default: 0] += max(0, segment.endTime - segment.startTime)
                } else {
                    for word in segment.words {
                        talkTime[speaker, default: 0] += max(0, word.endTime - word.startTime)
                        words[speaker, default: 0] += 1
                    }
                }
            }
        }

        return talkTime.keys.map { speaker in
            SpeakerStats(
                speakerID: speaker,
                talkTimeSeconds: talkTime[speaker] ?? 0,
                turns: turns[speaker] ?? 0,
                wordCount: words[speaker] ?? 0
            )
        }.sorted {
            if $0.talkTimeSeconds != $1.talkTimeSeconds {
                return $0.talkTimeSeconds > $1.talkTimeSeconds
            }
            return $0.speakerID < $1.speakerID
        }
    }
}

enum EchoDetector {
    /// O(W_mic + W_sys) echo detector using pre-normalized words and a two-pointer
    /// 1.5-second sliding window.
    static func suspectsEcho(mic: TrackTranscript?, system: TrackTranscript?) -> Bool {
        guard let mic, let system else { return false }
        let micRawCount = mic.segments.reduce(0) { $0 + $1.words.count }
        let sysRawCount = system.segments.reduce(0) { $0 + $1.words.count }
        guard micRawCount >= 5, sysRawCount >= 5 else { return false }

        let micWords = mic.segments
            .flatMap(\.words)
            .compactMap { word -> (text: String, time: TimeInterval)? in
                let normalized = normalize(word.text)
                return normalized.isEmpty ? nil : (normalized, word.startTime)
            }
            .sorted { $0.time < $1.time }

        let systemWords = system.segments
            .flatMap(\.words)
            .compactMap { word -> (text: String, time: TimeInterval)? in
                let normalized = normalize(word.text)
                return normalized.isEmpty ? nil : (normalized, word.startTime)
            }
            .sorted { $0.time < $1.time }

        guard !micWords.isEmpty, !systemWords.isEmpty else { return false }

        let window: TimeInterval = 1.5
        var windowCounts: [String: Int] = [:]
        var left = 0
        var right = 0
        var matches = 0

        for word in micWords {
            let minTime = word.time - window
            let maxTime = word.time + window

            while right < systemWords.count, systemWords[right].time < maxTime {
                windowCounts[systemWords[right].text, default: 0] += 1
                right += 1
            }
            while left < right, systemWords[left].time <= minTime {
                let text = systemWords[left].text
                if let count = windowCounts[text] {
                    if count <= 1 {
                        windowCounts.removeValue(forKey: text)
                    } else {
                        windowCounts[text] = count - 1
                    }
                }
                left += 1
            }

            if (windowCounts[word.text] ?? 0) > 0 {
                matches += 1
            }
        }
        return matches >= max(5, Int(Double(micRawCount) * 0.2))
    }

    private static func normalize(_ text: String) -> String {
        text.trimmingCharacters(
            in: .punctuationCharacters.union(.whitespacesAndNewlines)
        ).lowercased()
    }
}
