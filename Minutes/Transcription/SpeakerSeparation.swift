import Foundation
import FluidAudio

/// Tells the people in a recording apart by voice, after the fact, with
/// FluidAudio's offline pipeline (pyannote segmentation, WeSpeaker
/// voiceprints, VBx clustering). The models are small and live in Minutes'
/// own folder.
///
/// FluidAudio has its own `Speaker` type, so this file sticks to
/// `SpeakerAnalysis`/`SpeakerTurn` (see VoiceMatcher.swift).
enum SpeakerSeparation {
    static let root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Minutes/Models/Speakers", isDirectory: true)
    private static var marker: URL { root.appendingPathComponent(".minutes-complete") }
    /// Approximate download size, for progress.
    static let bytes: Int64 = 34_000_000

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: marker.path) }
    static var diskSize: Int64 { FileManager.default.allocatedSize(of: root) }

    static func download(progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in }) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                progress(min(0.99, Double(FileManager.default.allocatedSize(of: root)) / Double(bytes)))
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        defer { poller.cancel() }
        do {
            _ = try await OfflineDiarizerModels.load(from: root)
            try Data().write(to: marker)
        } catch {
            remove()
            throw error
        }
    }

    static func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Who spoke when in an audio file.
    /// - Parameter threshold: clustering distance; lower finds more people.
    static func analyze(_ url: URL, threshold: Double? = nil) async throws -> SpeakerAnalysis {
        guard isInstalled else { throw TranscriptionError.modelMissing("The speaker model") }
        let config = threshold.map { OfflineDiarizerConfig(clusteringThreshold: $0) } ?? .default
        let manager = OfflineDiarizerManager(config: config)
        try await manager.prepareModels(directory: root)
        let result = try await manager.process(url)
        return SpeakerAnalysis(
            turns: result.segments.map {
                SpeakerTurn(speaker: $0.speakerId, start: TimeInterval($0.startTimeSeconds), end: TimeInterval($0.endTimeSeconds))
            },
            voiceprints: result.speakerDatabase ?? [:])
    }
}
