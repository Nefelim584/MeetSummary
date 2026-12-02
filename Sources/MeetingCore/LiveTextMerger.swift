import Foundation

enum LiveTextMerger {
    /// Removes the longest suffix/prefix overlap between two adjacent chunks.
    /// The returned text keeps the original words and spacing of `next`.
    static func merge(previous: String, next: String, maxOverlapWords: Int = 12) -> String {
        let nextTrimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !previous.isEmpty, !nextTrimmed.isEmpty else { return nextTrimmed }

        let previousWords = previous.split(whereSeparator: \.isWhitespace).map(String.init)
        let nextWords = nextTrimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !previousWords.isEmpty, !nextWords.isEmpty else { return nextTrimmed }

        let limit = min(maxOverlapWords, previousWords.count, nextWords.count)
        guard limit > 0 else { return nextTrimmed }

        for size in stride(from: limit, through: 1, by: -1) {
            let tail = previousWords.suffix(size).map(normalize)
            let head = nextWords.prefix(size).map(normalize)
            guard tail == head else { continue }

            let remaining = nextWords.dropFirst(size).joined(separator: " ")
            return remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nextTrimmed
    }

    private static func normalize(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }
}
