@preconcurrency import FluidAudio
import Foundation

extension OfflineDiarizerManager: @retroactive @unchecked Sendable {}

public enum DiarizationModelInfo {
    public static let engineName = "pyannote-community-1-offline"
    public static let modelVersion = "community-1"
    public static let sampleRate = 16_000
}

public actor FluidOfflineDiarizerEngine: DiarizationEngine {
    public nonisolated let descriptor: DiarizationEngineDescriptor

    private let modelDirectory: URL
    private var manager: OfflineDiarizerManager?

    public init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
        self.descriptor = DiarizationEngineDescriptor(
            engine: DiarizationModelInfo.engineName,
            modelVersion: DiarizationModelInfo.modelVersion,
            modelPath: modelDirectory.path,
            sampleRate: DiarizationModelInfo.sampleRate
        )
    }

    public func loadModels(progress: @escaping @Sendable (String) -> Void) async throws {
        guard manager == nil else { return }

        progress("Loading pyannote community-1 diarization models...")
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        do {
            try await manager.prepareModels(directory: modelDirectory)
            self.manager = manager
            progress("Diarization models ready")
        } catch {
            throw DiarizationEngineError.loadFailed(error.localizedDescription)
        }
    }

    public func diarize(samples: [Float]) async throws -> DiarizationOutput {
        guard let manager else {
            throw DiarizationEngineError.notLoaded
        }

        do {
            let result = try await manager.process(audio: samples)
            let turns = result.segments.map {
                DiarizationTurn(
                    speakerID: $0.speakerId,
                    startTime: TimeInterval($0.startTimeSeconds),
                    endTime: TimeInterval($0.endTimeSeconds),
                    confidence: $0.qualityScore
                )
            }
            return DiarizationOutput(
                turns: turns,
                speakerCount: Set(turns.map(\.speakerID)).count,
                processingTime: result.timings?.totalProcessingSeconds ?? 0
            )
        } catch {
            throw DiarizationEngineError.processingFailed(error.localizedDescription)
        }
    }

    public func unload() async {
        manager = nil
    }
}
