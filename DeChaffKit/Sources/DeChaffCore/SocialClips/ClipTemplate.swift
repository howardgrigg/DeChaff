import Foundation
import CoreGraphics

// MARK: - Moods

/// A clip's colour scheme: the caption box behind the subtitles and the subtitle text.
/// Claude picks the mood that fits each clip's content, so a run of clips from one sermon
/// gets a varied but on-brand set of colours.
public struct ClipMood: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    /// Caption box colour, "#RRGGBB".
    public var background: String
    /// Subtitle colour, "#RRGGBB".
    public var text: String

    public var id: String { name }

    public init(name: String, background: String, text: String) {
        self.name = name
        self.background = background
        self.text = text
    }

    public var backgroundColor: CGColor { Self.color(background) }
    public var textColor: CGColor { Self.color(text) }

    /// "#RRGGBB" (or "RRGGBB") → an sRGB colour; anything unreadable is black.
    public static func color(_ hex: String) -> CGColor {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else {
            return CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        }
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// The 35 brand-colour pairings from SermonForge's reel template.
    public static let defaults: [ClipMood] = [
        ("reverent", "#82334A", "#FFFFFF"), ("passionate", "#82334A", "#FF5280"),
        ("triumphant", "#82334A", "#FFC71A"), ("refreshing", "#82334A", "#5ED0E8"),
        ("hopeful", "#82334A", "#BFE850"), ("vibrant", "#FF5280", "#FFFFFF"),
        ("joyful", "#FF5280", "#FFC71A"), ("exuberant", "#FF5280", "#BFE850"),
        ("warm", "#E59100", "#FFFFFF"), ("grounded", "#E59100", "#82334A"),
        ("bold", "#FFC71A", "#CF300F"), ("confident", "#FFC71A", "#82334A"),
        ("playful", "#FFC71A", "#FF5280"), ("encouraging", "#FFC71A", "#3099A6"),
        ("peaceful", "#FFC71A", "#688233"), ("trustworthy", "#3099A6", "#FFFFFF"),
        ("contemplative", "#3099A6", "#222222"), ("mature", "#3099A6", "#82334A"),
        ("radiant", "#3099A6", "#FFC71A"), ("serene", "#3099A6", "#5ED0E8"),
        ("flourishing", "#3099A6", "#BFE850"), ("gentle", "#5ED0E8", "#FFFFFF"),
        ("reflective", "#5ED0E8", "#222222"), ("compassionate", "#5ED0E8", "#82334A"),
        ("tranquil", "#5ED0E8", "#3099A6"), ("restorative", "#5ED0E8", "#688233"),
        ("stable", "#688233", "#FFFFFF"), ("abundant", "#688233", "#FFC71A"),
        ("refreshed", "#688233", "#5ED0E8"), ("thriving", "#688233", "#BFE850"),
        ("uplifting", "#BFE850", "#222222"), ("dynamic", "#BFE850", "#82334A"),
        ("spirited", "#BFE850", "#FF5280"), ("invigorating", "#BFE850", "#3099A6"),
        ("fertile", "#BFE850", "#688233"),
    ].map { ClipMood(name: $0.0, background: $0.1, text: $0.2) }

    /// The mood with this name (case-insensitive), or the first mood when it's unknown.
    public static func named(_ name: String, in moods: [ClipMood] = defaults) -> ClipMood {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        return moods.first { $0.name == key } ?? moods.first ?? defaults[0]
    }
}

// MARK: - Template

/// The church's branding for social clips: a full-frame overlay image (logo and frame,
/// transparent where the video and captions show through), an outro animation with
/// alpha that plays over the end, and the caption font. The files live in DeChaff's
/// Application Support folder so the app and the MCP server share them.
///
/// Every file is optional: without them a clip still renders, just unbranded.
public struct ClipTemplate: Sendable {
    public var frameImage: URL?
    public var outroVideo: URL?
    public var captionFont: URL?
    public var moods: [ClipMood]

    public init(frameImage: URL? = nil, outroVideo: URL? = nil, captionFont: URL? = nil,
                moods: [ClipMood] = ClipMood.defaults) {
        self.frameImage = frameImage
        self.outroVideo = outroVideo
        self.captionFont = captionFont
        self.moods = moods
    }

    public enum Asset: String, CaseIterable, Sendable {
        case frame, outro, font

        /// File name stem inside the template folder; the extension is the source file's.
        var stem: String { rawValue }

        public var title: String {
            switch self {
            case .frame: return "Frame overlay"
            case .outro: return "Outro animation"
            case .font:  return "Caption font"
            }
        }
    }

    public static var directory: URL {
        YtDlpPaths.supportDirectory.appendingPathComponent("ClipTemplate", isDirectory: true)
    }

    /// The template as installed in Application Support.
    public static var installed: ClipTemplate {
        ClipTemplate(frameImage: installedFile(.frame), outroVideo: installedFile(.outro),
                     captionFont: installedFile(.font))
    }

    public static func installedFile(_ asset: Asset) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.deletingPathExtension().lastPathComponent == asset.stem }
    }

    /// Copies `source` into the template folder as this asset, replacing any earlier one.
    @discardableResult
    public static func install(_ asset: Asset, from source: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try remove(asset)
        let dest = directory.appendingPathComponent(asset.stem).appendingPathExtension(source.pathExtension.lowercased())
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }

    public static func remove(_ asset: Asset) throws {
        while let existing = installedFile(asset) {
            try FileManager.default.removeItem(at: existing)
        }
    }
}

// MARK: - Layout

/// Geometry of the 1080×1920 reel, matching SermonForge's ffmpeg template:
/// the speaker, cropped to portrait, fills the top-right quarter; the mood-coloured
/// caption box fills the bottom half; the frame overlay covers everything; the outro
/// starts three seconds before the speech ends and the picture holds for two seconds
/// after it, under the outro's last frame.
public enum ReelLayout {
    public static let width = 1080
    public static let height = 1920
    /// Speaker video, in top-left-origin pixels.
    public static let videoRect = CGRect(x: 540, y: 0, width: 540, height: 960)
    /// Caption box, in top-left-origin pixels.
    public static let captionBoxRect = CGRect(x: 0, y: 960, width: 1080, height: 960)
    /// How long the last frame holds after the speech ends.
    public static let holdSeconds = 2.0
    /// How long before the speech ends the outro starts.
    public static let outroLeadSeconds = 3.0

    // Captions were styled in ASS at size 18 with MarginV 50 on libass's default
    // 288-line canvas, so everything scales by 1920 / 288.
    static let assScale = Double(height) / 288
    /// Line height (font ascent + descent), as libass sizes fonts.
    public static let captionLineHeight = 18 * assScale            // 120 px
    /// Bottom of the last caption line, from the top.
    public static let captionBottom = Double(height) - 50 * assScale  // ≈ 1587 px
    public static let captionMaxWidth = Double(width)
}
