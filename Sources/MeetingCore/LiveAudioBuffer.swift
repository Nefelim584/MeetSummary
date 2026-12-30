import Foundation

/// Fixed-capacity circular ring buffer per audio track. Avoids O(n) array
/// shifts on audio callbacks while tracking monotonic sample indices.
struct LiveAudioBuffer {
    let sampleRate: Double
    let maxSamples: Int

    private var storage: [Float]
    private var head: Int = 0
    private(set) var count: Int = 0
    private(set) var startSampleIndex: Int = 0
    private(set) var droppedSamples: Int = 0

    init(sampleRate: Double, maxSamples: Int) {
        self.sampleRate = sampleRate
        let bounded = max(1, maxSamples)
        self.maxSamples = bounded
        self.storage = [Float](repeating: 0, count: bounded)
    }

    var startTime: TimeInterval {
        Double(startSampleIndex) / sampleRate
    }

    var endSampleIndex: Int {
        startSampleIndex + count
    }

    /// Appends new samples and drops the oldest ones above `maxSamples`.
    /// Returns the number of dropped samples.
    @discardableResult
    mutating func append(_ newSamples: [Float]) -> Int {
        let incoming = newSamples.count
        guard incoming > 0 else { return 0 }

        if incoming >= maxSamples {
            let overflowFromIncoming = incoming - maxSamples
            let dropped = count + overflowFromIncoming
            newSamples.withUnsafeBufferPointer { src in
                storage.withUnsafeMutableBufferPointer { dst in
                    guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                    dstBase.update(from: srcBase.advanced(by: overflowFromIncoming), count: maxSamples)
                }
            }
            head = 0
            count = maxSamples
            startSampleIndex += dropped
            droppedSamples += dropped
            return dropped
        }

        let overflow = max(0, count + incoming - maxSamples)
        if overflow > 0 {
            head = (head + overflow) % maxSamples
            count -= overflow
            startSampleIndex += overflow
            droppedSamples += overflow
        }

        let tail = (head + count) % maxSamples
        let firstPart = min(incoming, maxSamples - tail)
        let secondPart = incoming - firstPart
        newSamples.withUnsafeBufferPointer { src in
            storage.withUnsafeMutableBufferPointer { dst in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                dstBase.advanced(by: tail).update(from: srcBase, count: firstPart)
                if secondPart > 0 {
                    dstBase.update(from: srcBase.advanced(by: firstPart), count: secondPart)
                }
            }
        }
        count += incoming
        return overflow
    }

    func peek(count requested: Int) -> [Float]? {
        guard requested > 0, count >= requested else { return nil }
        let firstPart = min(requested, maxSamples - head)
        let secondPart = requested - firstPart
        return [Float](unsafeUninitializedCapacity: requested) { dst, initializedCount in
            storage.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                dstBase.initialize(from: srcBase.advanced(by: head), count: firstPart)
                if secondPart > 0 {
                    dstBase.advanced(by: firstPart).initialize(from: srcBase, count: secondPart)
                }
            }
            initializedCount = requested
        }
    }

    /// Returns the available subrange overlapping `[requestedStart, requestedStart + requestedCount)`.
    func slice(
        fromSampleIndex requestedStart: Int,
        count requestedCount: Int
    ) -> (samples: [Float], startSampleIndex: Int)? {
        guard requestedCount > 0, count > 0 else { return nil }
        let availableStart = startSampleIndex
        let availableEnd = startSampleIndex + count
        let lo = max(requestedStart, availableStart)
        let hi = min(requestedStart + requestedCount, availableEnd)
        let length = hi - lo
        guard length > 0 else { return nil }

        let offset = lo - availableStart
        let startPos = (head + offset) % maxSamples
        let firstPart = min(length, maxSamples - startPos)
        let secondPart = length - firstPart
        let samples = [Float](unsafeUninitializedCapacity: length) { dst, initializedCount in
            storage.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                dstBase.initialize(from: srcBase.advanced(by: startPos), count: firstPart)
                if secondPart > 0 {
                    dstBase.advanced(by: firstPart).initialize(from: srcBase, count: secondPart)
                }
            }
            initializedCount = length
        }
        return (samples, lo)
    }

    mutating func discard(_ requested: Int) {
        let actual = min(max(0, requested), count)
        guard actual > 0 else { return }
        head = (head + actual) % maxSamples
        count -= actual
        startSampleIndex += actual
    }

    /// Clears queued audio while keeping the timeline index (used when pausing).
    mutating func clearSamples() {
        startSampleIndex += count
        head = 0
        count = 0
    }

    /// Full reset between recording sessions.
    mutating func reset() {
        head = 0
        count = 0
        startSampleIndex = 0
        droppedSamples = 0
    }
}
