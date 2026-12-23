import AVFoundation
import ScreenCaptureKit
import VideoToolbox

enum RecorderError: LocalizedError {
    case noDisplay
    case windowGone
    case finishTimeout
    case emptyFile

    var errorDescription: String? {
        switch self {
        case .noDisplay: "No screen found to record."
        case .windowGone: "That window is no longer open."
        case .finishTimeout: "The recording did not finish saving in time."
        case .emptyFile: "Nothing was recorded."
        }
    }
}

/// How loud the Mac's sound and the microphone are right now (0…1, peak).
struct AudioLevels: Equatable {
    var system: Float = 0
    var microphone: Float = 0
}

/// Which sounds ended up in a recording.
struct SoundReport: Equatable {
    var systemAudio = false
    var microphone = false
    var heardSystem = false
    var heardMicrophone = false
}

/// A window recorded together with the camera bubble: the recorded part of the screen follows it when it moves.
struct WindowFollow {
    let windowID: CGWindowID
    /// The display's frame in global top-left points.
    let displayFrame: CGRect
    /// The window's frame in global top-left points when recording started.
    let frame: CGRect
}

/// Builds the ScreenCaptureKit filter and configuration for a target.
enum CapturePlanner {
    /// `include`: EZ Capture windows that must be in the video anyway (the camera bubble).
    static func make(target: CaptureTarget, options: CaptureOptions, include: [CGWindowID] = [])
        async throws -> (SCContentFilter, SCStreamConfiguration, WindowFollow?) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let myPID = ProcessInfo.processInfo.processIdentifier
        // EZ Capture's own windows (this window, the area border, the menu bar timer) never appear in the video,
        // except the camera bubble.
        let ownApps = content.applications.filter { $0.processID == myPID }
        let included = content.windows.filter { include.contains($0.windowID) }
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        let pointSize: CGSize
        var follow: WindowFollow?

        switch target {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
                throw RecorderError.noDisplay
            }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: included)
            pointSize = filter.contentRect.size
        case .area(let id, let rect, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
                throw RecorderError.noDisplay
            }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: included)
            config.sourceRect = rect
            pointSize = rect.size
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw RecorderError.windowGone
            }
            if included.isEmpty {
                filter = SCContentFilter(desktopIndependentWindow: window)
                pointSize = filter.contentRect.size
                config.scalesToFit = true
                config.preservesAspectRatio = true
            } else {
                // The window plus the camera bubble on top of it: record that part of the screen
                // with only these windows in it.
                let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
                guard let display = content.displays.first(where: { $0.frame.contains(center) })
                        ?? content.displays.first(where: { $0.frame.intersects(window.frame) })
                        ?? content.displays.first else {
                    throw RecorderError.noDisplay
                }
                filter = SCContentFilter(display: display, including: [window] + included)
                let local = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                config.sourceRect = local
                config.preservesAspectRatio = true
                pointSize = local.size
                follow = WindowFollow(windowID: id, displayFrame: display.frame, frame: window.frame)
            }
        }

        let scale = CGFloat(max(filter.pointPixelScale, 1))
        let pixels = OutputSizing.pixelSize(points: pointSize, scale: scale, resolution: options.resolution, codec: options.codec)
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.frameRate.rawValue))
        config.queueDepth = 6
        // Capture from the screen's full pixels (not the smaller "nominal" size) before scaling.
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = options.showCursor
        config.showMouseClicks = options.highlightClicks
        config.capturesAudio = options.systemAudio
        // EZ Capture makes no sound itself. Excluding "this process" also silenced other programs started
        // from the same place (e.g. a terminal), so nothing is excluded.
        config.excludesCurrentProcessAudio = false
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = options.microphone
        if options.microphone, let id = options.microphoneDeviceID {
            config.microphoneCaptureDeviceID = id
        }
        return (filter, config, follow)
    }
}

/// Records one ScreenCaptureKit stream into a movie file with our own encoder settings
/// (high bitrate, so text and fine detail stay sharp).
final class ScreenRecorder: NSObject, SCStreamDelegate, SCStreamOutput {
    /// All samples (screen, system audio, microphone) arrive on this one queue, so the writer is never used from two threads.
    private let queue = DispatchQueue(label: "ezcapture.capture", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: SCStream?
    private var configuration: SCStreamConfiguration?
    private var stoppingOnPurpose = false
    /// Only touched on `queue`.
    private var writer: MovieWriter?

    /// Called on the main queue when capture ends without the user pressing Stop
    /// (the window closed, a screen was unplugged, or macOS stopped the recording).
    var onUnexpectedStop: ((Error) -> Void)?
    /// Sound levels about 12 times a second while recording (called on a background queue).
    var onLevels: ((AudioLevels) -> Void)?

    func start(filter: SCContentFilter, configuration: SCStreamConfiguration, outputURL: URL,
               fileType: AVFileType, codec: VideoCodec, frameRate: Int) async throws {
        let writer = try MovieWriter(
            url: outputURL, fileType: fileType, codec: codec,
            width: configuration.width, height: configuration.height, frameRate: frameRate,
            systemAudio: configuration.capturesAudio, microphone: configuration.captureMicrophone
        )
        writer.onLevels = onLevels
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if configuration.capturesAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        if configuration.captureMicrophone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        }
        queue.sync { self.writer = writer }
        lock.withLock {
            stoppingOnPurpose = false
            self.stream = stream
            self.configuration = configuration
        }
        Log.debug("encoder: \(configuration.width)x\(configuration.height) \(codec.rawValue) \(writer.videoBitRate / 1_000_000) Mbps")
        do {
            try await stream.startCapture()
        } catch {
            lock.withLock { self.stream = nil }
            queue.sync { self.writer = nil }
            writer.cancel()
            throw error
        }
    }

    /// Stops capture and waits until the movie file is complete.
    @discardableResult
    func stop() async throws -> SoundReport {
        let stream = lock.withLock { () -> SCStream? in
            stoppingOnPurpose = true
            defer {
                self.stream = nil
                self.configuration = nil
            }
            return self.stream
        }
        if let stream {
            do { try await stream.stopCapture() } catch { Log.debug("stopCapture: \(error)") }
        }
        return try await finishWriter()
    }

    /// Changes which part of the screen is recorded (used to follow a moving window).
    func updateSourceRect(_ rect: CGRect) async {
        let (stream, configuration) = lock.withLock { (self.stream, self.configuration) }
        guard let stream, let configuration else { return }
        configuration.sourceRect = rect
        do {
            try await stream.updateConfiguration(configuration)
        } catch {
            Log.debug("updateConfiguration: \(error)")
        }
    }

    /// After an unexpected stop: close the file that was already being written.
    @discardableResult
    func finishAfterUnexpectedStop() async throws -> SoundReport {
        try await stop()
    }

    private func finishWriter() async throws -> SoundReport {
        let writer: MovieWriter? = queue.sync {
            let current = self.writer
            self.writer = nil
            return current
        }
        guard let writer else { throw RecorderError.emptyFile }
        return try await writer.finish()
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, let writer else { return }
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer) else { return }
            writer.appendVideo(sampleBuffer)
        case .audio:
            writer.appendAudio(sampleBuffer, microphone: false)
        case .microphone:
            writer.appendAudio(sampleBuffer, microphone: true)
        @unknown default:
            break
        }
    }

    /// ScreenCaptureKit also sends "idle" samples with no picture when nothing changed on screen.
    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus)
        else { return false }
        return status == .complete && sampleBuffer.imageBuffer != nil
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        let unexpected = !stoppingOnPurpose && self.stream === stream
        lock.unlock()
        guard unexpected else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onUnexpectedStop?(error)
        }
    }
}

/// AVAssetWriter wrapper: one video track (H.264 High / HEVC at a high bitrate) plus up to two audio tracks.
/// Every method except `finish`/`cancel` runs on the capture queue.
final class MovieWriter {
    let videoBitRate: Int
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let microphoneInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var lastVideoSample: CMSampleBuffer?
    private var droppedFrames = 0
    private var writtenFrames = 0

    /// About 0.14 bits per pixel per frame: crisp text for screen content without huge files.
    static func bitRate(width: Int, height: Int, frameRate: Int) -> Int {
        let raw = Double(width * height) * Double(frameRate) * 0.14
        return Int(min(max(raw, 8_000_000), 120_000_000))
    }

    init(url: URL, fileType: AVFileType, codec: VideoCodec, width: Int, height: Int, frameRate: Int,
         systemAudio: Bool, microphone: Bool) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true

        videoBitRate = Self.bitRate(width: width, height: height, frameRate: frameRate)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: videoBitRate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
        ]
        compression[AVVideoProfileLevelKey] = codec == .h264
            ? AVVideoProfileLevelH264HighAutoLevel
            : (kVTProfileLevel_HEVC_Main_AutoLevel as String)
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw writer.error ?? RecorderError.emptyFile }
        writer.add(videoInput)

        func audioInput(channels: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 2 ? 192_000 : 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            return input
        }
        systemAudioInput = systemAudio ? audioInput(channels: 2) : nil
        microphoneInput = microphone ? audioInput(channels: 1) : nil
        for input in [systemAudioInput, microphoneInput].compactMap({ $0 }) where writer.canAdd(input) {
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.emptyFile }
    }

    func appendVideo(_ sample: CMSampleBuffer) {
        guard writer.status == .writing else { return }
        if !sessionStarted {
            Log.debug("video starts at pts \(sample.presentationTimeStamp.seconds)")
            writer.startSession(atSourceTime: sample.presentationTimeStamp)
            sessionStarted = true
        }
        guard videoInput.isReadyForMoreMediaData else {
            droppedFrames += 1
            return
        }
        if videoInput.append(sample) {
            lastVideoSample = sample
            writtenFrames += 1
        }
    }

    private var audioStats: [String: Int] = [:]
    private var loggedAudioFormats: Set<String> = []
    var onLevels: ((AudioLevels) -> Void)?
    private var pendingLevels = AudioLevels()
    private var lastLevelReport: CFTimeInterval = 0
    private var report = SoundReport()
    /// About −50 dBFS: anything louder counts as "there was sound".
    private static let heardThreshold: Float = 0.003

    func appendAudio(_ sample: CMSampleBuffer, microphone: Bool) {
        let key = microphone ? "mic" : "sys"
        if !loggedAudioFormats.contains(key), Log.enabled, let format = sample.formatDescription?.audioStreamBasicDescription {
            loggedAudioFormats.insert(key)
            Log.debug("\(key) audio format: \(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch, flags \(format.mFormatFlags), pts \(sample.presentationTimeStamp.seconds)")
        }
        guard sessionStarted else { audioStats["\(key) before video", default: 0] += 1; return }
        guard writer.status == .writing, let input = microphone ? microphoneInput : systemAudioInput else { return }
        guard input.isReadyForMoreMediaData else { audioStats["\(key) not ready", default: 0] += 1; return }
        guard input.append(sample) else {
            audioStats["\(key) failed", default: 0] += 1
            return
        }
        audioStats["\(key) ok", default: 0] += 1
        let peak = Self.peakLevel(sample)
        if microphone {
            pendingLevels.microphone = max(pendingLevels.microphone, peak)
            if peak > Self.heardThreshold { report.heardMicrophone = true }
        } else {
            pendingLevels.system = max(pendingLevels.system, peak)
            if peak > Self.heardThreshold { report.heardSystem = true }
        }
        if Log.enabled { audioStats["\(key) peak‰", default: 0] = max(audioStats["\(key) peak‰", default: 0], Int(peak * 1000)) }
        let now = CACurrentMediaTime()
        if now - lastLevelReport >= 0.08 {
            onLevels?(pendingLevels)
            pendingLevels = AudioLevels()
            lastLevelReport = now
        }
    }

    /// Loudest sample in a PCM buffer, 0…1 (float, 16-bit or 32-bit integer samples).
    static func peakLevel(_ sample: CMSampleBuffer) -> Float {
        guard let format = sample.formatDescription?.audioStreamBasicDescription else { return 0 }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isInteger = format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        let bits = format.mBitsPerChannel
        var peak: Float = 0
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let bytes = Int(buffer.mDataByteSize)
                if isFloat && bits == 32 {
                    let values = data.bindMemory(to: Float.self, capacity: bytes / 4)
                    for i in 0..<(bytes / 4) where values[i].isFinite { peak = max(peak, abs(values[i])) }
                } else if isInteger && bits == 16 {
                    let values = data.bindMemory(to: Int16.self, capacity: bytes / 2)
                    for i in 0..<(bytes / 2) { peak = max(peak, abs(Float(values[i])) / 32768) }
                } else if isInteger && bits == 32 {
                    let values = data.bindMemory(to: Int32.self, capacity: bytes / 4)
                    for i in 0..<(bytes / 4) { peak = max(peak, abs(Float(values[i])) / 2_147_483_648) }
                }
            }
        }
        return min(peak, 1)
    }

    /// Ends the file. The last picture is repeated up to "now" so the video lasts until Stop was pressed,
    /// even when the screen did not change at the end.
    func finish() async throws -> SoundReport {
        guard sessionStarted else {
            writer.cancelWriting()
            throw RecorderError.emptyFile
        }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if let last = lastVideoSample, writer.status == .writing, now > last.presentationTimeStamp,
           let copy = try? CMSampleBuffer(copying: last, withNewTiming: [
               CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: now, decodeTimeStamp: .invalid)
           ]),
           videoInput.isReadyForMoreMediaData {
            videoInput.append(copy)
        }
        lastVideoSample = nil
        Log.debug("frames written \(writtenFrames), dropped \(droppedFrames); audio \(audioStats); writer \(writer.status.rawValue) \(String(describing: writer.error))")
        videoInput.markAsFinished()
        systemAudioInput?.markAsFinished()
        microphoneInput?.markAsFinished()
        writer.endSession(atSourceTime: now)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecorderError.emptyFile }
        var result = report
        result.systemAudio = systemAudioInput != nil
        result.microphone = microphoneInput != nil
        return result
    }

    func cancel() {
        writer.cancelWriting()
    }
}

/// The recording keeps system audio and the microphone as two separate audio tracks.
/// Many players and websites only play the first one, so they are mixed into one track
/// (the video is copied as it is, not re-encoded). Each sound keeps its own loudness; when both are
/// loud at the same moment, a limiter turns the sum down briefly instead of letting it crackle.
enum AudioTrackMerger {
    static func mergeIfNeeded(_ url: URL, fileType: AVFileType) async -> URL {
        do {
            try await merge(url, fileType: fileType)
        } catch {
            NSLog("EZ Capture: audio merge skipped: \(error)")
        }
        return url
    }

    private static func merge(_ url: URL, fileType: AVFileType) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count > 1 else { return }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)

        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".ezcapture-\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: tempURL, fileType: fileType)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = []

        for track in videoTracks {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)
            input.transform = try await track.load(.preferredTransform)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { return }
            reader.add(output)
            writer.add(input)
            pairs.append((output, input))
        }

        let mix = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            // Float keeps the sum of two loud sounds intact (16-bit would cut it off) for the limiter.
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        guard reader.canAdd(mix), writer.canAdd(audioInput) else { return }
        reader.add(mix)
        writer.add(audioInput)
        pairs.append((mix, audioInput))
        let limiter = SoftLimiter(channels: 2)

        guard reader.startReading() else { throw reader.error ?? RecorderError.emptyFile }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.emptyFile }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (index, pair) in pairs.enumerated() {
                let transform: ((CMSampleBuffer) -> CMSampleBuffer?)? = pair.0 === mix ? { limiter.apply(to: $0) } : nil
                group.addTask { await pump(pair.0, into: pair.1, label: "ezcapture.merge.\(index)", transform: transform) }
            }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? RecorderError.emptyFile
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecorderError.emptyFile }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String,
                             transform: ((CMSampleBuffer) -> CMSampleBuffer?)? = nil) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let queue = DispatchQueue(label: label)
            var done = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !done else { return }
                while input.isReadyForMoreMediaData {
                    guard let next = output.copyNextSampleBuffer(),
                          let sample = transform.map({ $0(next) }) ?? next,
                          input.append(sample) else {
                        input.markAsFinished()
                        done = true
                        continuation.resume()
                        return
                    }
                }
            }
        }
    }
}

/// Keeps mixed audio below full scale: when the sum gets too loud the volume drops at once,
/// then comes back up over about 0.2 s, so peaks are turned down instead of cut off (crackling).
final class SoftLimiter: @unchecked Sendable {
    private let channels: Int
    private let ceiling: Float = 0.94
    private let recovery: Float
    private var gain: Float = 1

    init(channels: Int, sampleRate: Double = 48_000, releaseSeconds: Double = 0.2) {
        self.channels = channels
        recovery = Float(1 - exp(-1 / (sampleRate * releaseSeconds)))
    }

    func process(_ samples: inout [Float]) {
        var i = 0
        while i + channels <= samples.count {
            var peak: Float = 0
            for c in 0..<channels where samples[i + c].isFinite { peak = max(peak, abs(samples[i + c])) }
            gain += (1 - gain) * recovery
            if peak * gain > ceiling { gain = ceiling / peak }
            for c in 0..<channels {
                samples[i + c] = samples[i + c].isFinite ? samples[i + c] * gain : 0
            }
            i += channels
        }
    }

    /// A copy of an interleaved 32-bit float PCM buffer with the limiter applied.
    func apply(to sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let block = sample.dataBuffer, let format = sample.formatDescription,
              let asbd = format.audioStreamBasicDescription,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32
        else { return sample }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return sample }
        var data = [Float](repeating: 0, count: length / 4)
        let copied = data.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard copied == kCMBlockBufferNoErr else { return sample }
        process(&data)

        var newBlock: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: length,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &newBlock) == kCMBlockBufferNoErr,
              let newBlock,
              data.withUnsafeBytes({ raw in
                  CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: newBlock,
                                                offsetIntoDestination: 0, dataLength: length)
              }) == kCMBlockBufferNoErr
        else { return sample }
        var out: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: newBlock, formatDescription: format,
            sampleCount: CMSampleBufferGetNumSamples(sample),
            presentationTimeStamp: sample.presentationTimeStamp,
            packetDescriptions: nil, sampleBufferOut: &out)
        return status == noErr ? out : sample
    }
}
