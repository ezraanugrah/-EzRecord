import AVFoundation
import ScreenCaptureKit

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

/// Builds the ScreenCaptureKit filter and configuration for a target.
enum CapturePlanner {
    static func make(target: CaptureTarget, options: CaptureOptions) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let myPID = ProcessInfo.processInfo.processIdentifier
        // EZ Capture's own windows (this window, the area border, the menu bar timer) never appear in the video.
        let ownApps = content.applications.filter { $0.processID == myPID }
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        let pointSize: CGSize

        switch target {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
                throw RecorderError.noDisplay
            }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            pointSize = filter.contentRect.size
        case .area(let id, let rect, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
                throw RecorderError.noDisplay
            }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            config.sourceRect = rect
            pointSize = rect.size
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw RecorderError.windowGone
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            pointSize = filter.contentRect.size
            config.scalesToFit = true
            config.preservesAspectRatio = true
        }

        let scale = CGFloat(max(filter.pointPixelScale, 1))
        let pixels = OutputSizing.pixelSize(points: pointSize, scale: scale, resolution: options.resolution, codec: options.codec)
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.frameRate.rawValue))
        config.queueDepth = 6
        config.showsCursor = options.showCursor
        config.showMouseClicks = options.highlightClicks
        config.capturesAudio = options.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = options.microphone
        return (filter, config)
    }
}

/// Records one ScreenCaptureKit stream straight to a movie file.
final class ScreenRecorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    private let lock = NSLock()
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var generation = 0
    private var finishResult: Result<Void, Error>?
    private var finishWaiter: CheckedContinuation<Void, Error>?
    private var stoppingOnPurpose = false

    /// Called on the main queue when capture ends without the user pressing Stop
    /// (the window closed, a screen was unplugged, or macOS stopped the recording).
    var onUnexpectedStop: ((Error) -> Void)?

    func start(filter: SCContentFilter, configuration: SCStreamConfiguration, outputURL: URL, fileType: AVFileType, codec: AVVideoCodecType) async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = outputURL
        recordingConfig.outputFileType = fileType
        recordingConfig.videoCodecType = codec
        let output = SCRecordingOutput(configuration: recordingConfig, delegate: self)
        try stream.addRecordingOutput(output)

        lock.withLock {
            generation += 1
            finishResult = nil
            finishWaiter = nil
            stoppingOnPurpose = false
            self.stream = stream
            self.recordingOutput = output
        }

        do {
            try await stream.startCapture()
        } catch {
            lock.withLock {
                self.stream = nil
                self.recordingOutput = nil
            }
            throw error
        }
    }

    /// Stops capture and waits until the movie file is complete.
    func stop() async throws {
        let stream = lock.withLock { () -> SCStream? in
            stoppingOnPurpose = true
            defer { self.stream = nil; self.recordingOutput = nil }
            return self.stream
        }

        // Stopping the stream finishes the file. (Removing the recording output first
        // makes ScreenCaptureKit fail the file and never finish stopCapture.)
        if let stream {
            Log.debug("stopping capture")
            do { try await stream.stopCapture() } catch { Log.debug("stopCapture failed: \(error)") }
        }
        Log.debug("waiting for file")
        try await waitForFinish(timeout: 20)
        Log.debug("file finished")
    }

    /// After an unexpected stop: wait for the file that was already being written.
    func finishAfterUnexpectedStop() async throws {
        let stream = lock.withLock { () -> SCStream? in
            stoppingOnPurpose = true
            defer { self.stream = nil; self.recordingOutput = nil }
            return self.stream
        }
        if let stream { try? await stream.stopCapture() }
        try await waitForFinish(timeout: 8)
    }

    private func waitForFinish(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let (ready, current) = lock.withLock { () -> (Result<Void, Error>?, Int) in
                if finishResult == nil { finishWaiter = continuation }
                return (finishResult, generation)
            }
            if let ready {
                continuation.resume(with: ready)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.complete(.failure(RecorderError.finishTimeout), generation: current)
            }
        }
    }

    private func complete(_ result: Result<Void, Error>, generation expected: Int? = nil) {
        lock.lock()
        if let expected, expected != generation {
            lock.unlock()
            return
        }
        if finishResult == nil { finishResult = result }
        let waiter = finishWaiter
        finishWaiter = nil
        let final = finishResult!
        lock.unlock()
        waiter?.resume(with: final)
    }

    // MARK: SCRecordingOutputDelegate

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Log.debug("recording output started")
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Log.debug("recording output finished")
        complete(.success(()))
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Log.debug("recording output failed: \(error)")
        complete(.failure(error))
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

/// ScreenCaptureKit writes system audio and the microphone as two separate audio tracks.
/// Many players and websites only play the first one, so they are mixed into one track
/// (the video is copied as it is, not re-encoded).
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
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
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

        guard reader.startReading() else { throw reader.error ?? RecorderError.emptyFile }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.emptyFile }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            for (index, pair) in pairs.enumerated() {
                group.addTask { await pump(pair.0, into: pair.1, label: "ezcapture.merge.\(index)") }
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

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let queue = DispatchQueue(label: label)
            var done = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !done else { return }
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer(), input.append(sample) else {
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
