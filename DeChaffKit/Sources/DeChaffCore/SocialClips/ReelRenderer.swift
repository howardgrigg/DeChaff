import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import ImageIO
import VideoToolbox

/// Everything needed to render one portrait reel.
public struct ReelRenderRequest: Sendable {
    /// The service video, on the same timeline as the transcript.
    public var videoURL: URL
    /// The clip's cleaned-up audio, starting at `clip.start`.
    public var audioURL: URL
    public var clip: SocialClip
    public var template: ClipTemplate
    public var outputURL: URL

    public init(videoURL: URL, audioURL: URL, clip: SocialClip, template: ClipTemplate, outputURL: URL) {
        self.videoURL = videoURL
        self.audioURL = audioURL
        self.clip = clip
        self.template = template
        self.outputURL = outputURL
    }
}

/// Renders a clip into SermonForge's reel template with AVFoundation and Core Graphics:
/// speaker video top right, mood-coloured caption box below, the frame overlay on top,
/// then the outro, then the subtitles — the same stacking order as the original ffmpeg
/// filter graph, except that the outro now covers the subtitles.
public final class ReelRenderer: @unchecked Sendable {
    public static let frameRate = 30

    public init() {}

    // MARK: Captions

    /// The caption font and how it lays out text, sized as libass sized SermonForge's ASS style.
    public struct CaptionStyle {
        let font: CTFont
        let ascent: Double
        let descent: Double

        public init(fontURL: URL?) {
            var base: CTFont?
            if let fontURL,
               let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor],
               let first = descriptors.first {
                base = CTFontCreateWithFontDescriptor(first, 100, nil)
            }
            let probe = base ?? CTFontCreateUIFontForLanguage(.emphasizedSystem, 100, nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 100, nil)
            // libass scales a font so ascent + descent equals the style's size.
            let size = 100 * ReelLayout.captionLineHeight / (CTFontGetAscent(probe) + CTFontGetDescent(probe))
            font = CTFontCreateCopyWithAttributes(probe, size, nil, nil)
            ascent = CTFontGetAscent(font)
            descent = CTFontGetDescent(font)
        }

        func width(_ text: String) -> Double {
            let line = CTLineCreateWithAttributedString(attributed(text, color: nil))
            return CTLineGetTypographicBounds(line, nil, nil, nil)
        }

        func attributed(_ text: String, color: CGColor?) -> CFAttributedString {
            var attrs: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font]
            if let color { attrs[.init(kCTForegroundColorAttributeName as String)] = color }
            return NSAttributedString(string: text, attributes: attrs)
        }

        /// Breaks text into lines no wider than the frame, as evenly as possible with the top
        /// line widest (libass's default "smart" wrapping).
        public func lines(_ text: String) -> [String] {
            let words = text.split(separator: " ").map(String.init)
            guard !words.isEmpty else { return [] }
            let maxWidth = ReelLayout.captionMaxWidth
            func greedy(_ limit: Double) -> [String] {
                var lines: [String] = []
                var current = ""
                for w in words {
                    let candidate = current.isEmpty ? w : current + " " + w
                    if !current.isEmpty && width(candidate) > limit {
                        lines.append(current); current = w
                    } else {
                        current = candidate
                    }
                }
                if !current.isEmpty { lines.append(current) }
                return lines
            }
            let natural = greedy(maxWidth)
            guard natural.count > 1 else { return natural }
            // Narrow the limit as far as it goes without adding a line.
            var lo = words.map(width).max() ?? 0, hi = maxWidth
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                if greedy(mid).count > natural.count { lo = mid } else { hi = mid }
            }
            return greedy(hi)
        }

        /// True when the text fits the two-line caption area.
        public func fits(_ text: String) -> Bool { lines(text).count <= 2 }
    }

    /// The subtitles for a clip, timed from its transcript words.
    public static func captions(for clip: SocialClip, words: [TranscriptWord], style: CaptionStyle) -> [CaptionPhrase] {
        guard words.indices.contains(clip.firstWord), words.indices.contains(clip.lastWord) else { return [] }
        return CaptionBuilder.phrases(words: words[clip.firstWord...clip.lastWord],
                                      clipStart: clip.start, clipEnd: clip.end, fits: style.fits)
    }

    // MARK: Render

    public func render(_ request: ReelRenderRequest, captions: [CaptionPhrase], style: CaptionStyle,
                       progress: @escaping @Sendable (Double) -> Void = { _ in },
                       isCancelled: @escaping @Sendable () -> Bool = { false }) async throws {
        let clip = request.clip
        let speechDuration = clip.duration
        let totalDuration = speechDuration + ReelLayout.holdSeconds
        let frameCount = Int((totalDuration * Double(Self.frameRate)).rounded(.up))
        let mood = ClipMood.named(clip.mood, in: request.template.moods)

        // Inputs
        let videoAsset = AVURLAsset(url: request.videoURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw ClipError("The video file has no picture.")
        }
        let videoReader = try AVAssetReader(asset: videoAsset)
        videoReader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, clip.start - 0.5), preferredTimescale: 600),
                                            duration: CMTime(seconds: speechDuration + 1, preferredTimescale: 600))
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: Self.bgra)
        videoOutput.alwaysCopiesSampleData = false
        videoReader.add(videoOutput)

        var outroReader: AVAssetReader?
        var outroStream: FrameStream?
        if let outroURL = request.template.outroVideo {
            let asset = AVURLAsset(url: outroURL)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: Self.bgra)
                reader.add(output)
                outroReader = reader
                outroStream = FrameStream(output: output)
            }
        }

        let audioAsset = AVURLAsset(url: request.audioURL)
        guard let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw ClipError("The clip's audio is missing.")
        }
        let audioDesc = try await audioTrack.load(.formatDescriptions).first
        let asbd = audioDesc.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sampleRate = asbd.map { $0.mSampleRate } ?? 48000
        let channels = min(2, max(1, Int(asbd?.mChannelsPerFrame ?? 2)))
        let audioReader = try AVAssetReader(asset: audioAsset)
        let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        audioReader.add(audioOutput)

        let frameImage = request.template.frameImage.flatMap(Self.loadImage)

        // Output
        try? FileManager.default.removeItem(at: request.outputURL)
        let writer = try AVAssetWriter(outputURL: request.outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: ReelLayout.width,
            AVVideoHeightKey: ReelLayout.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 8_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Self.frameRate,
                AVVideoMaxKeyFrameIntervalKey: Self.frameRate * 2,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: ReelLayout.width,
            kCVPixelBufferHeightKey as String: ReelLayout.height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels == 2 ? 192_000 : 128_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)
        writer.add(audioInput)

        guard videoReader.startReading() else { throw ClipError("Couldn't read the video: \(videoReader.error?.localizedDescription ?? "unknown error")") }
        guard audioReader.startReading() else { throw ClipError("Couldn't read the clip audio: \(audioReader.error?.localizedDescription ?? "unknown error")") }
        if let outroReader, !outroReader.startReading() { outroStream = nil }
        guard writer.startWriting() else { throw ClipError("Couldn't write the clip: \(writer.error?.localizedDescription ?? "unknown error")") }
        writer.startSession(atSourceTime: .zero)

        let videoStream = FrameStream(output: videoOutput)
        let outroStart = speechDuration - ReelLayout.outroLeadSeconds
        let compositor = Compositor(frameImage: frameImage, mood: mood, style: style)

        // Video and audio are fed side by side: a writer with two inputs stops taking one
        // while the other falls behind, so feeding them one after the other can stall.
        let videoQueue = DispatchQueue(label: "dechaff.reel.video")
        let audioQueue = DispatchQueue(label: "dechaff.reel.audio")

        async let videoDone: Void = withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var frame = 0
            var finished = false
            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                guard !finished else { return }
                while videoInput.isReadyForMoreMediaData {
                    if frame >= frameCount || isCancelled() {
                        finished = true
                        videoInput.markAsFinished()
                        done.resume()
                        return
                    }
                    let t = Double(frame) / Double(Self.frameRate)
                    let source = videoStream.image(at: clip.start + min(t, speechDuration))
                    let outro = t >= outroStart ? outroStream?.image(at: t - outroStart) : nil
                    let caption = captions.first { t >= $0.start && t < $0.end }?.text
                    if let pool = adaptor.pixelBufferPool,
                       let buffer = compositor.draw(pool: pool, video: source, outro: outro, caption: caption) {
                        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                                            timescale: CMTimeScale(Self.frameRate)))
                    }
                    frame += 1
                    if frame % 10 == 0 { progress(Double(frame) / Double(frameCount)) }
                }
            }
        }
        async let audioDone: Void = withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                guard !finished else { return }
                while audioInput.isReadyForMoreMediaData {
                    guard !isCancelled(), let sample = audioOutput.copyNextSampleBuffer() else {
                        finished = true
                        audioInput.markAsFinished()
                        done.resume()
                        return
                    }
                    audioInput.append(sample)
                }
            }
        }
        _ = await (videoDone, audioDone)

        videoReader.cancelReading()
        audioReader.cancelReading()
        outroReader?.cancelReading()

        if isCancelled() {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: request.outputURL)
            throw CancellationError()
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw ClipError("Writing the clip failed: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        progress(1)
    }

    static let bgra: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]

    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Frames from a reader

    /// Hands out the frame showing at a given time, holding the last one once the reader
    /// runs out (as ffmpeg's tpad and overlay did).
    final class FrameStream: @unchecked Sendable {
        let output: AVAssetReaderTrackOutput
        private var current: CGImage?
        private var pending: (buffer: CVPixelBuffer, time: Double)?
        private var exhausted = false

        init(output: AVAssetReaderTrackOutput) { self.output = output }

        func image(at time: Double) -> CGImage? {
            while true {
                if pending == nil {
                    guard !exhausted else { break }
                    guard let sample = output.copyNextSampleBuffer() else { exhausted = true; break }
                    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                    pending = (buffer, CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                }
                guard let next = pending, next.time <= time + 0.0005 || current == nil else { break }
                current = Self.cgImage(next.buffer)
                pending = nil
                if next.time > time { break }  // first frame arrives after `time`: show it anyway
            }
            return current
        }

        static func cgImage(_ buffer: CVPixelBuffer) -> CGImage? {
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
            return image
        }
    }

    // MARK: - Drawing

    final class Compositor: @unchecked Sendable {
        let frameImage: CGImage?
        let mood: ClipMood
        let style: CaptionStyle
        private var lineCache: [String: [String]] = [:]

        init(frameImage: CGImage?, mood: ClipMood, style: CaptionStyle) {
            self.frameImage = frameImage
            self.mood = mood
            self.style = style
        }

        func draw(pool: CVPixelBufferPool, video: CGImage?, outro: CGImage?, caption: String?) -> CVPixelBuffer? {
            var out: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let buffer = out else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let W = ReelLayout.width, H = ReelLayout.height
            guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: W, height: H,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            ctx.interpolationQuality = .high

            /// Converts a top-left-origin rect to Core Graphics' bottom-left origin.
            func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: CGFloat(H) - r.maxY, width: r.width, height: r.height) }

            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

            // 1. Speaker, centre-cropped to 9:16.
            if let video {
                let w = Double(video.width), h = Double(video.height), target = 9.0 / 16.0
                let crop = w / h > target
                    ? CGRect(x: ((w - h * target) / 2).rounded(), y: 0, width: (h * target).rounded(), height: h)
                    : CGRect(x: 0, y: ((h - w / target) / 2).rounded(), width: w, height: (w / target).rounded())
                if let cropped = video.cropping(to: crop) {
                    ctx.draw(cropped, in: flip(ReelLayout.videoRect))
                }
            }
            // 2. Caption box.
            ctx.setFillColor(mood.backgroundColor)
            ctx.fill(flip(ReelLayout.captionBoxRect))
            // 3. Frame overlay.
            if let frameImage { ctx.draw(frameImage, in: CGRect(x: 0, y: 0, width: W, height: H)) }
            // 4. Subtitles: centred, the last line's bottom at the template's margin.
            if let caption, !caption.isEmpty {
                let lines = lineCache[caption] ?? style.lines(caption)
                lineCache[caption] = lines
                let lineHeight = style.ascent + style.descent
                for (i, text) in lines.enumerated() {
                    let fromBottom = Double(lines.count - 1 - i)
                    let bottom = ReelLayout.captionBottom - fromBottom * lineHeight   // top-left origin
                    let baseline = Double(H) - bottom + style.descent                 // bottom-left origin
                    let line = CTLineCreateWithAttributedString(style.attributed(text, color: mood.textColor))
                    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                    ctx.textPosition = CGPoint(x: (Double(W) - width) / 2, y: baseline)
                    CTLineDraw(line, ctx)
                }
            }
            // 5. Outro. (SermonForge drew the subtitles over it, which left them floating
            //    over the outro's white end card; under it, the wipe covers them.)
            if let outro { ctx.draw(outro, in: CGRect(x: 0, y: 0, width: W, height: H)) }
            return buffer
        }
    }
}
