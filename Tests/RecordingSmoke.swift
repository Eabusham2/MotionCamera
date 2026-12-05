import AVFoundation
import CoreVideo
import Foundation

/// Exercises the actual sampler, encoder, file finalization and decoder without camera hardware.
@main
struct RecordingSmoke {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw CameraFailure.message("Recording smoke: \(message)") }
    }

    static func sample(_ index: Int) throws -> CMSampleBuffer {
        var optionalBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        try require(CVPixelBufferCreate(kCFAllocatorDefault, 320, 240,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &optionalBuffer) == kCVReturnSuccess,
            "Could not allocate a 420f frame")
        guard let buffer = optionalBuffer else { throw CameraFailure.message("Missing pixel buffer") }
        try require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess, "Could not lock frame")
        for plane in 0..<2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else {
                CVPixelBufferUnlockBaseAddress(buffer, [])
                throw CameraFailure.message("Missing video plane")
            }
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(base, plane == 0 ? 64 : 128, rowBytes * rows)
            if plane == 0 {
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for y in 60..<140 {
                    for x in (20 + index * 4)..<(80 + index * 4) { bytes[y * rowBytes + x] = 196 }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard let analysis = FrameSampler.luma(from: buffer) else {
            throw CameraFailure.message("The production frame sampler rejected 420f")
        }
        try require(analysis.width == 128 && analysis.height == 96 &&
            analysis.pixels.count == 12_288 && analysis.pixels.min() == 64 && analysis.pixels.max() == 196,
            "Luminance sampling lost dimensions or scene content")
        var description: CMVideoFormatDescription?
        try require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: buffer, formatDescriptionOut: &description) == noErr, "Missing format description")
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 25),
            presentationTimeStamp: CMTime(value: Int64(index), timescale: 25), decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        try require(CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: buffer, formatDescription: description!, sampleTiming: &timing,
            sampleBufferOut: &result) == noErr, "Could not construct sample buffer")
        return result!
    }

    static func finishBlocking(_ recorder: ClipRecorder) throws -> URL {
        let done = DispatchSemaphore(value: 0)
        var result: Result<URL, Error>?
        recorder.finish { result = $0; done.signal() }
        try require(done.wait(timeout: .now() + 15) == .success, "Encoder finalization timed out")
        return try result!.get()
    }

    static func main() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("MotionCamera-smoke-\(UUID().uuidString)")
        defer { try? files.removeItem(at: directory) }
        let first = try sample(0)
        let recorder = try ClipRecorder(firstSample: first, directory: directory, settings: nil)
        defer { recorder.cancel() }
        for index in 0..<25 {
            try recorder.append(index == 0 ? first : sample(index))
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        // Wait off the main executor so AVFoundation completion work can run freely.
        let url = try await Task.detached { try finishBlocking(recorder) }.value
        let visible = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let expectedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let visiblePaths = visible.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        try require(visible.count == 1 && visiblePaths == [expectedPath] && url.pathExtension == "mov",
            "Finalized clip is missing or pending media leaked; expected \(expectedPath), found \(visiblePaths)")
        let pending = try files.contentsOfDirectory(atPath: directory.appendingPathComponent(".pending").path)
        try require(pending.isEmpty, "Pending file was not removed after finalization")
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        try require(playable && duration.seconds >= 0.2 && duration.seconds <= 1.2 && tracks.count == 1,
            "Recorded movie is not a playable video of the expected duration")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings:
            [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        try require(reader.canAdd(output), "Cannot attach video decoder")
        reader.add(output)
        try require(reader.startReading(), "Cannot decode saved movie")
        guard let decoded = output.copyNextSampleBuffer(), let pixels = CMSampleBufferGetImageBuffer(decoded) else {
            throw reader.error ?? CameraFailure.message("No recorded video frame could be decoded")
        }
        try require(CVPixelBufferGetWidth(pixels) == 320 && CVPixelBufferGetHeight(pixels) == 240,
            "Encoder saved analysis-size frames instead of original camera-size frames")
        reader.cancelReading()
        print("PASS: Production luminance sampling → H.264 recording → finalized movie → original-size decoded frame")
    }
}
