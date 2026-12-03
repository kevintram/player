import Foundation
import Testing
@testable import Player

struct MediaInspectorTests {
    @Test
    func readsDurationAndAudioTypeFromRealWAVFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerInspectorTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("Test Tone.wav")
        try Self.writeSilentWAV(to: wavURL, durationSeconds: 2.0, sampleRate: 16_000)

        let inspector = AVFoundationMediaInspector()
        let metadata = try await inspector.inspect(url: wavURL)

        #expect(metadata.duration >= 1.9 && metadata.duration <= 2.1)
        #expect(metadata.isVideo == false)
    }

    @Test
    func rejectsCorruptNonMediaFile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerInspectorCorrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let corruptURL = tempDir.appendingPathComponent("broken.mp3")
        try Data("not valid audio bytes".utf8).write(to: corruptURL)

        let inspector = AVFoundationMediaInspector()
        await #expect(throws: (any Error).self) {
            _ = try await inspector.inspect(url: corruptURL)
        }
    }

    private static func writeSilentWAV(to url: URL, durationSeconds: Double, sampleRate: UInt32) throws {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples = UInt32(Double(sampleRate) * durationSeconds)
        let dataSize = numSamples * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.appendLE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1)) // PCM
        data.appendLE(numChannels)
        data.appendLE(sampleRate)
        data.appendLE(byteRate)
        data.appendLE(blockAlign)
        data.appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))

        try data.write(to: url, options: .atomic)
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
