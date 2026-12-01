import Foundation

enum SpeakerAssigner {
    /// Fixed label for microphone (me) or the 1:1 fast path (them).
    static func labelFixed(_ track: TrackTranscript, speaker: String) -> TrackTranscript {
        var updated = track
        updated.segments = track.segments.map { segment in
            var segment = segment
            segment.speaker = speaker
            segment.speakerConfidence = 1
            segment.overlapRatio = 0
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
        let meetingTurns = turns.map {
            DiarizationTurn(
                speakerID: $0.speakerID,
                startTime: $0.startTime + offset,
                endTime: $0.endTime + offset,
                confidence: $0.confidence
            )
        }

        var updated = track
        var segments: [TranscriptSegment] = []
        var segmentCounter = 0

        for original in track.segments {
            var run: [TranscriptWord] = []
            let originalWarnings = original.warnings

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

                var warnings = originalWarnings
                if confidence < 0.5, !warnings.contains(where: { $0.kind == .lowConfidence }) {
                    warnings.append(
                        TranscriptWarning(
                            kind: .lowConfidence,
                            message: "low confidence \(format(confidence))",
                            segmentID: id
                        )
                    )
                }
                if speakerConfidence < 0.5,
                   !warnings.contains(where: { $0.kind == .speakerUncertain }) {
                    warnings.append(
                        TranscriptWarning(
                            kind: .speakerUncertain,
                            message: "uncertain speaker assignment",
                            segmentID: id
                        )
                    )
                }
                if overlap > 0.2, !warnings.contains(where: { $0.kind == .speakerOverlap }) {
                    warnings.append(
                        TranscriptWarning(
                            kind: .speakerOverlap,
                            message: "overlapping speech \(format(overlap))",
                            segmentID: id
                        )
                    )
                }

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
                let assignment = assignWord(
                    word,
                    turns: meetingTurns,
                    fallbackSpeaker: fallbackSpeaker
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

    private static func assignWord(
        _ word: TranscriptWord,
        turns: [DiarizationTurn],
        fallbackSpeaker: String
    ) -> (speaker: String, confidence: Float, overlap: Float) {
        let duration = max(0.001, word.endTime - word.startTime)
        guard !turns.isEmpty else {
            return (fallbackSpeaker, 0.1, 0)
        }

        var overlaps: [String: TimeInterval] = [:]
        var qualities: [String: Float] = [:]
        for turn in turns {
            let overlap = max(
                0,
                min(word.endTime, turn.endTime) - max(word.startTime, turn.startTime)
            )
            if overlap > 0 {
                overlaps[turn.speakerID, default: 0] += overlap
                qualities[turn.speakerID] = max(
                    qualities[turn.speakerID] ?? 0,
                    turn.confidence
                )
            }
        }

        if let best = overlaps.max(by: { $0.value < $1.value }) {
            let total = overlaps.values.reduce(0, +)
            let confidence = min(1, Float(best.value / duration))
                * max(0.1, qualities[best.key] ?? 0.5)
            let other = max(0, total - best.value)
            return (best.key, confidence, min(1, Float(other / duration)))
        }

        // No temporal overlap: use the nearest turn so no word is left unlabeled.
        guard let nearest = turns.min(by: {
            distance(word, $0) < distance(word, $1)
        }) else {
            return (fallbackSpeaker, 0.1, 0)
        }
        return (nearest.speakerID, 0.2 * max(0.1, nearest.confidence), 0)
    }

    private static func distance(_ word: TranscriptWord, _ turn: DiarizationTurn) -> TimeInterval {
        if word.endTime < turn.startTime {
            return turn.startTime - word.endTime
        }
        if turn.endTime < word.startTime {
            return word.startTime - turn.endTime
        }
        return 0
    }

    private static func average(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Float(values.count)
    }

    private static func format(_ value: Float) -> String {
        String(format: "%.2f", value)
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
            .sorted { $0.startTime < $1.startTime }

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
                for word in segment.words {
                    talkTime[speaker, default: 0] += max(0, word.endTime - word.startTime)
                    words[speaker, default: 0] += 1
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
    static func suspectsEcho(mic: TrackTranscript?, system: TrackTranscript?) -> Bool {
        guard let mic, let system else { return false }
        let micWords = mic.segments.flatMap(\.words)
        let systemWords = system.segments.flatMap(\.words)
        guard micWords.count >= 5, systemWords.count >= 5 else { return false }

        var matches = 0
        for word in micWords {
            let normalized = normalize(word.text)
            guard !normalized.isEmpty else { continue }
            if systemWords.contains(where: {
                normalize($0.text) == normalized
                    && abs($0.startTime - word.startTime) < 1.5
            }) {
                matches += 1
            }
        }
        return matches >= max(5, Int(Double(micWords.count) * 0.2))
    }

    private static func normalize(_ text: String) -> String {
        text.trimmingCharacters(
            in: .punctuationCharacters.union(.whitespacesAndNewlines)
        ).lowercased()
    }
}
