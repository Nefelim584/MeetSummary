@preconcurrency import FluidAudio
import Foundation

extension AsrManager: @retroactive @unchecked Sendable {}

public enum ASRModelInfo {
    public static let engineName = "parakeet-tdt-0.6b-v3"
    public static let modelVersion = "v3"
    public static let modelFolderName = "parakeet-tdt-0.6b-v3-coreml"
    public static let sampleRate = 16_000
}

/// FluidAudio Parakeet TDT 0.6B v3, pinned to the multilingual CoreML bundle.
public actor ParakeetUltraEngine: ASREngine {
    public nonisolated let descriptor: ASREngineDescriptor

    private let modelDirectory: URL
    private var manager: AsrManager?

    public init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
        self.descriptor = ASREngineDescriptor(
            engine: ASRModelInfo.engineName,
            modelVersion: ASRModelInfo.modelVersion,
            modelPath: modelDirectory.path,
            sampleRate: ASRModelInfo.sampleRate
        )
    }

    public func loadModels(progress: @escaping @Sendable (String) -> Void) async throws {
        guard manager == nil else { return }

        let alreadyDownloaded = AsrModels.modelsExist(at: modelDirectory, version: .v3)
        if alreadyDownloaded {
            progress("Loading Parakeet v3 models from \(modelDirectory.path)")
        } else {
            progress("Downloading Parakeet v3 models to \(modelDirectory.path) (one-time)")
        }

        do {
            let models = try await AsrModels.downloadAndLoad(
                to: modelDirectory,
                version: .v3
            )
            let manager = AsrManager(config: .default)
            progress("Initializing Parakeet v3 decoder")
            try await manager.initialize(models: models)
            self.manager = manager
            progress("Parakeet v3 ready")
        } catch {
            throw ASREngineError.loadFailed(error.localizedDescription)
        }
    }

    public func transcribe(samples: [Float], source: TrackKind) async throws -> ASRChunkResult {
        guard let manager else {
            throw ASREngineError.notLoaded
        }
        let audioSource: AudioSource = source == .mic ? .microphone : .system
        do {
            let result = try await manager.transcribe(samples, source: audioSource)
            let tokens = (result.tokenTimings ?? []).map {
                ASRToken(
                    text: $0.token,
                    startTime: $0.startTime,
                    endTime: $0.endTime,
                    confidence: $0.confidence
                )
            }
            return ASRChunkResult(
                text: result.text,
                tokens: tokens,
                confidence: result.confidence,
                processingTime: result.processingTime,
                audioDuration: result.duration
            )
        } catch {
            throw ASREngineError.transcriptionFailed(error.localizedDescription)
        }
    }

    public func unload() async {
        manager?.cleanup()
        manager = nil
    }
}
