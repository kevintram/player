import Foundation
import UniformTypeIdentifiers

enum SupportedMediaFormat: String, CaseIterable, Sendable {
    case mp3
    case m4a
    case m4b
    case aac
    case wav
    case aiff
    case mp4
    case m4v
    case mov

    static var documentPickerContentTypes: [UTType] {
        var types: [UTType] = [
            .mp3,
            .mpeg4Audio,
            .wav,
            .aiff,
            .mpeg4Movie,
            .quickTimeMovie
        ]
        let extraIdentifiers = [
            "com.apple.m4a-audio",
            "com.apple.protected-mpeg-4-audio-b",
            "public.aac-audio",
            "com.apple.m4v-video",
            "public.aifc-audio"
        ]
        for identifier in extraIdentifiers {
            if let type = UTType(identifier), !types.contains(type) {
                types.append(type)
            }
        }
        if let m4bByExt = UTType(filenameExtension: "m4b"), !types.contains(m4bByExt) {
            types.append(m4bByExt)
        }
        return types
    }

    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "mp3": self = .mp3
        case "m4a": self = .m4a
        case "m4b": self = .m4b
        case "aac": self = .aac
        case "wav": self = .wav
        case "aiff", "aif", "aifc": self = .aiff
        case "mp4": self = .mp4
        case "m4v": self = .m4v
        case "mov": self = .mov
        default: return nil
        }
    }

    init?(url: URL) {
        self.init(fileExtension: url.pathExtension)
    }

    var displayLabel: String {
        rawValue.uppercased()
    }

    var isVideo: Bool {
        switch self {
        case .mp4, .m4v, .mov:
            return true
        case .mp3, .m4a, .m4b, .aac, .wav, .aiff:
            return false
        }
    }
}
