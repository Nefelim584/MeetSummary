import Foundation

public struct AudioLevels: Sendable, Equatable {
    public var mic: Float
    public var system: Float

    public init(mic: Float = 0, system: Float = 0) {
        self.mic = mic
        self.system = system
    }

    public static func rms(_ samples: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sum: Double = 0
        for index in 0..<count {
            let value = Double(samples[index])
            sum += value * value
        }
        return Float((sum / Double(count)).squareRoot())
    }

    public static func rms(_ samples: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sum: Double = 0
        for index in 0..<count {
            let value = Double(samples[index]) / 32_768.0
            sum += value * value
        }
        return Float((sum / Double(count)).squareRoot())
    }

    public static func normalized(rms: Float) -> Float {
        min(1, max(0, rms * 4))
    }
}
