import Foundation
import MeetingCore
import Testing

@Suite("Model health")
struct ModelHealthTests {
    @Test func detectsAllModels() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(
            appSupport: root,
            recordings: root.appendingPathComponent("Recordings", isDirectory: true),
            models: root.appendingPathComponent("Models", isDirectory: true),
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: root.appendingPathComponent("Vault", isDirectory: true)
        )
        let llm = root.appendingPathComponent("model.gguf")
        try FileManager.default.createDirectory(at: paths.models, withIntermediateDirectories: true)
        try writeParakeet(paths.models.appendingPathComponent("parakeet-tdt-0.6b-v3-coreml"))
        try writeDiarization(paths.models.appendingPathComponent("speaker-diarization-coreml"))
        try FileManager.default.createDirectory(
            at: paths.models.appendingPathComponent("silero-vad-coreml"),
            withIntermediateDirectories: true
        )
        try Data().write(
            to: paths.models
                .appendingPathComponent("silero-vad-coreml")
                .appendingPathComponent("silero-vad-unified-256ms-v6.0.0.mlmodelc")
        )
        try Data().write(to: llm)

        let health = ModelHealth.check(paths: paths, llmModelPath: llm)
        #expect(health.parakeet)
        #expect(health.diarization)
        #expect(health.vad)
        #expect(health.llm)
        #expect(health.isReadyForProcessing)
        #expect(health.isReadyForSummary)
        #expect(health.missing.isEmpty)
    }

    @Test func listsMissingModels() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(
            appSupport: root,
            recordings: root.appendingPathComponent("Recordings", isDirectory: true),
            models: root.appendingPathComponent("Models", isDirectory: true),
            logs: root.appendingPathComponent("Logs", isDirectory: true),
            vault: root.appendingPathComponent("Vault", isDirectory: true)
        )
        let health = ModelHealth.check(
            paths: paths,
            llmModelPath: root.appendingPathComponent("missing.gguf")
        )
        #expect(!health.isReadyForProcessing)
        #expect(!health.isReadyForSummary)
        #expect(health.missing.count == 4)
    }

    private func writeParakeet(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in [
            "Encoder.mlmodelc",
            "Decoder.mlmodelc",
            "JointDecision.mlmodelc",
            "Preprocessor.mlmodelc",
            "parakeet_vocab.json",
        ] {
            try Data().write(to: directory.appendingPathComponent(name))
        }
    }

    private func writeDiarization(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["Segmentation.mlmodelc", "Embedding.mlmodelc", "PldaRho.mlmodelc", "FBank.mlmodelc"] {
            try Data().write(to: directory.appendingPathComponent(name))
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetSummaryModelHealth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
