import FluidAudio
import Foundation

public struct ModelHealth: Sendable, Equatable {
    public var parakeet: Bool
    public var diarization: Bool
    public var vad: Bool
    public var llm: Bool
    public var missing: [String]

    public var isReadyForProcessing: Bool {
        parakeet && diarization && vad
    }

    public var isReadyForSummary: Bool {
        isReadyForProcessing && llm
    }

    public init(
        parakeet: Bool,
        diarization: Bool,
        vad: Bool,
        llm: Bool,
        missing: [String]
    ) {
        self.parakeet = parakeet
        self.diarization = diarization
        self.vad = vad
        self.llm = llm
        self.missing = missing
    }

    public static func check(paths: Paths, llmModelPath: URL?) -> ModelHealth {
        let fileManager = FileManager.default
        var missing: [String] = []

        let parakeetDirectory = paths.models.appendingPathComponent(
            ASRModelInfo.modelFolderName,
            isDirectory: true
        )
        let parakeetFiles = [
            "Encoder.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecision.mlmodelc",
            "Preprocessor.mlmodelc",
            "parakeet_vocab.json",
        ]
        let parakeet = parakeetFiles.allSatisfy {
            fileManager.fileExists(
                atPath: parakeetDirectory.appendingPathComponent($0).path
            )
        }
        if !parakeet {
            missing.append("Parakeet ASR (\(parakeetDirectory.path))")
        }

        let diarizationDirectory = paths.models.appendingPathComponent(
            "speaker-diarization-coreml",
            isDirectory: true
        )
        let diarizationFiles = [
            "Segmentation.mlmodelc",
            "Embedding.mlmodelc",
            "PldaRho.mlmodelc",
            "FBank.mlmodelc",
        ]
        let diarization = diarizationFiles.allSatisfy {
            fileManager.fileExists(
                atPath: diarizationDirectory.appendingPathComponent($0).path
            )
        }
        if !diarization {
            missing.append("pyannote diarization (\(diarizationDirectory.path))")
        }

        let vadDirectory = paths.vadModelDirectory
        let vadModels = (try? fileManager.contentsOfDirectory(
            at: vadDirectory,
            includingPropertiesForKeys: nil
        ))?.filter { $0.pathExtension == "mlmodelc" } ?? []
        let vad = !vadModels.isEmpty
        if !vad {
            missing.append("Silero VAD (\(vadDirectory.path))")
        }

        let llm = llmModelPath.map { fileManager.fileExists(atPath: $0.path) } ?? false
        if let llmModelPath, !llm {
            missing.append("LLM model (\(llmModelPath.path))")
        }

        return ModelHealth(
            parakeet: parakeet,
            diarization: diarization,
            vad: vad,
            llm: llm,
            missing: missing
        )
    }

    /// Downloads (or validates existing) Silero VAD CoreML model into `paths.vadModelDirectory`.
    public static func downloadSileroVAD(paths: Paths) async throws {
        let config = VadConfig.default
        let loaded = try await DownloadUtils.loadModels(
            .vad,
            modelNames: Array(ModelNames.VAD.requiredModels),
            directory: paths.models,
            computeUnits: config.computeUnits
        )
        guard loaded[ModelNames.VAD.sileroVadFile] != nil else {
            throw SpeechSegmentationError.failed(
                "Silero VAD model missing after download in \(paths.vadModelDirectory.path)"
            )
        }
    }
}
