import Foundation

/// Bounded per-track buffer. Samples are stored at the capture rate; window
/// extraction and timeout accounting stay in that rate until resampling.
struct LiveAudioBuffer {
    let sampleRate: Double
    let maxSamples: Int

    private(set) var samples: [Float] = []
    private(set) var startSampleIndex: Int = 0
    private(set) var droppedSamples: Int = 0

    init(sampleRate: Double, maxSamples: Int) {
        self.sampleRate = sampleRate
        self.maxSamples = max(1, maxSamples)
    }

    var count: Int { samples.count }

    var startTime: TimeInterval {
        Double(startSampleIndex) / sampleRate
    }

    /// Appends new samples and drops the oldest ones above the bound.
    /// Returns the number of dropped samples.
    @discardableResult
    mutating func append(_ newSamples: [Float]) -> Int {
        guard !newSamples.isEmpty else { return 0 }
        samples.append(contentsOf: newSamples)

        var dropped = 0
        if samples.count > maxSamples {
            dropped = samples.count - maxSamples
            samples.removeFirst(dropped)
            startSampleIndex += dropped
            droppedSamples += dropped
        }
        return dropped
    }

    func peek(count: Int) -> [Float]? {
        guard count > 0, samples.count >= count else { return nil }
        return Array(samples.prefix(count))
    }

    mutating func discard(_ count: Int) {
        let actual = min(max(0, count), samples.count)
        guard actual > 0 else { return }
        samples.removeFirst(actual)
        startSampleIndex += actual
    }

    mutating func removeAll() {
        samples.removeAll(keepingCapacity: true)
    }
}
