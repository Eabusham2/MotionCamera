import AVFoundation
import Foundation

enum CameraFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

/// Owned exclusively by CaptureService's serial queue. Only original camera frames
/// reach the encoder; the reduced grayscale analysis image is never recorded.
final class ClipRecorder {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let pendingURL: URL
    private let destinationURL: URL
    let startTime: Double
    private var lastTime = -Double.infinity
    private var sampleCount = 0

    init(firstSample: CMSampleBuffer, directory: URL, settings: [String: Any]?) throws {
        guard let format = CMSampleBufferGetFormatDescription(firstSample) else {
            throw CameraFailure.message("The camera supplied a frame without a video format.")
        }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard size.width > 0, size.height > 0 else {
            throw CameraFailure.message("The camera supplied an invalid video size.")
        }
        let pending = directory.appendingPathComponent(".pending", isDirectory: true)
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        let identifier = UUID().uuidString
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        pendingURL = pending.appendingPathComponent(identifier).appendingPathExtension("mov")
        destinationURL = directory.appendingPathComponent("Motion_\(date.string(from: Date()))_\(identifier.prefix(6))").appendingPathExtension("mov")
        writer = try AVAssetWriter(outputURL: pendingURL, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        var outputSettings = settings ?? [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(10_000_000, max(1_500_000, Int(size.width) * Int(size.height) * 4)),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        outputSettings[AVVideoWidthKey] = Int(size.width)
        outputSettings[AVVideoHeightKey] = Int(size.height)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw CameraFailure.message("This camera's video format cannot be recorded.")
        }
        writer.add(input)
        let time = CMSampleBufferGetPresentationTimeStamp(firstSample)
        startTime = CMTimeGetSeconds(time)
        guard startTime.isFinite, writer.startWriting() else {
            throw writer.error ?? CameraFailure.message("Video recording could not start.")
        }
        writer.startSession(atSourceTime: time)
    }

    func append(_ sample: CMSampleBuffer) throws {
        guard writer.status == .writing else {
            throw writer.error ?? CameraFailure.message("Video recording stopped unexpectedly.")
        }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        guard time.isFinite, time > lastTime, CMSampleBufferDataIsReady(sample) else { return }
        // Capture never waits on the encoder; late frames are dropped, not queued.
        guard input.isReadyForMoreMediaData else { return }
        guard input.append(sample) else {
            throw writer.error ?? CameraFailure.message("The video frame could not be saved.")
        }
        lastTime = time
        sampleCount += 1
    }

    func finish(_ completion: @escaping (Result<URL, Error>) -> Void) {
        guard sampleCount > 0, writer.status == .writing else {
            let error = writer.error ?? CameraFailure.message("No video frames were saved.")
            cancel()
            completion(.failure(error))
            return
        }
        input.markAsFinished()
        writer.finishWriting { [self] in
            do {
                guard writer.status == .completed else {
                    throw writer.error ?? CameraFailure.message("The video could not be finalized.")
                }
                try FileManager.default.moveItem(at: pendingURL, to: destinationURL)
                completion(.success(destinationURL))
            } catch {
                try? FileManager.default.removeItem(at: pendingURL)
                completion(.failure(error))
            }
        }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: pendingURL)
    }
}
