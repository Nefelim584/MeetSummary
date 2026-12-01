import CryptoKit
import Darwin
import Foundation
import NaturalLanguage

public enum Hashing {
    public static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public enum FileHasher {
    public static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty {
                break
            }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum MemoryProbe {
    public static func peakFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    rebound,
                    &count
                )
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let peak = info.ledger_phys_footprint_peak
        return peak >= 0 ? UInt64(peak) : nil
    }
}

public enum LanguageDetector {
    public static func detect(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        return recognizer.dominantLanguage?.rawValue
    }
}

struct RawWord: Sendable, Equatable {
    var text: String
    var startTime: TimeInterval
    var endTime: TimeInterval
    var confidence: Float
}

enum WordBuilder {
    static func words(
        from tokens: [ASRToken],
        chunkStart: TimeInterval,
        timeOffset: TimeInterval
    ) -> [RawWord] {
        var words: [RawWord] = []
        var text = ""
        var start: TimeInterval?
        var end: TimeInterval?
        var confidences: [Float] = []

        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let start {
                let confidence = confidences.isEmpty
                    ? 0
                    : confidences.reduce(0, +) / Float(confidences.count)
                words.append(
                    RawWord(
                        text: trimmed,
                        startTime: start + chunkStart + timeOffset,
                        endTime: (end ?? start) + chunkStart + timeOffset,
                        confidence: confidence
                    )
                )
            }
            text = ""
            start = nil
            end = nil
            confidences = []
        }

        for token in tokens {
            let pieces = token.text.split(separator: " ", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if piece.isEmpty {
                    flush()
                    continue
                }
                if index > 0 {
                    flush()
                }
                if start == nil {
                    start = token.startTime
                }
                text += String(piece)
                end = token.endTime
                confidences.append(token.confidence)
            }
        }
        flush()
        return words
    }
}

enum WordMerger {
    static func deduplicate(_ words: [RawWord]) -> (words: [RawWord], removed: Int) {
        let sorted = words.sorted { $0.startTime < $1.startTime }
        var result: [RawWord] = []
        var removed = 0
        for word in sorted {
            if let last = result.last,
               word.startTime < last.endTime - 0.15,
               normalize(word.text) == normalize(last.text) {
                removed += 1
                continue
            }
            result.append(word)
        }
        return (result, removed)
    }

    private static func normalize(_ text: String) -> String {
        text.trimmingCharacters(
            in: .punctuationCharacters.union(.whitespacesAndNewlines)
        ).lowercased()
    }
}

enum SegmentBuilder {
    static func segments(from words: [RawWord], kind: TrackKind) -> [TranscriptSegment] {
        guard !words.isEmpty else { return [] }

        var groups: [[RawWord]] = []
        var current: [RawWord] = []
        for word in words {
            if let last = current.last, let first = current.first {
                let gap = word.startTime - last.endTime
                let duration = word.endTime - first.startTime
                if gap > 0.9 || duration > 14.0 {
                    groups.append(current)
                    current = []
                }
            }
            current.append(word)
        }
        if !current.isEmpty {
            groups.append(current)
        }

        var segments: [TranscriptSegment] = []
        for (index, group) in groups.enumerated() {
            guard let first = group.first, let last = group.last else { continue }
            let id = "\(kind.rawValue)-\(index)"
            let text = join(group.map(\.text))
            guard !text.isEmpty else { continue }
            let confidence = group.map(\.confidence).reduce(0, +) / Float(group.count)
            var warnings: [TranscriptWarning] = []
            if confidence < 0.5 {
                warnings.append(
                    TranscriptWarning(
                        kind: .lowConfidence,
                        message: "low confidence \(String(format: "%.2f", confidence))",
                        segmentID: id
                    )
                )
            }
            let transcriptWords = group.enumerated().map { wordIndex, word in
                TranscriptWord(
                    id: "\(id)-\(wordIndex)",
                    text: word.text,
                    startTime: word.startTime,
                    endTime: word.endTime,
                    confidence: word.confidence
                )
            }
            segments.append(
                TranscriptSegment(
                    id: id,
                    startTime: first.startTime,
                    endTime: last.endTime,
                    text: text,
                    confidence: confidence,
                    words: transcriptWords,
                    warnings: warnings
                )
            )
        }
        return segments
    }

    private static func join(_ words: [String]) -> String {
        var result = ""
        for word in words {
            if result.isEmpty {
                result = word
            } else if let first = word.first, first.isPunctuation {
                result += word
            } else {
                result += " " + word
            }
        }
        return result
    }
}

enum AudioInspector {
    static func clippedSampleCount(_ samples: [Float], threshold: Float = 0.999) -> Int {
        var count = 0
        for sample in samples where sample.isFinite && abs(sample) >= threshold {
            count += 1
        }
        return count
    }
}

enum ChunkBuilder {
    static func chunks(
        from segments: [SpeechSegment],
        maxDuration: TimeInterval
    ) -> [SpeechSegment] {
        guard maxDuration > 0 else { return segments }
        var result: [SpeechSegment] = []
        for segment in segments {
            var start = max(0, segment.startTime)
            let end = max(start, segment.endTime)
            while start < end {
                let chunkEnd = min(end, start + maxDuration)
                result.append(SpeechSegment(startTime: start, endTime: chunkEnd))
                start = chunkEnd
            }
        }
        return result
    }
}
