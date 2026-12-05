import CoreVideo

enum FrameSampler {
    /// Average a regular 4×4 grid within every analysis cell. Unlike a single
    /// pixel subsample, this suppresses sensor grain before any motion threshold.
    static func luma(from buffer: CVPixelBuffer) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard CVPixelBufferIsPlanar(buffer), CVPixelBufferGetPlaneCount(buffer) >= 1 else { return nil }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let sourceWidth = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let sourceHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard sourceWidth >= 16, sourceHeight >= 16 else { return nil }
        let scale = Double(max(sourceWidth, sourceHeight)) / 128.0
        let width = min(sourceWidth, max(16, Int(Double(sourceWidth) / max(1, scale))))
        let height = min(sourceHeight, max(16, Int(Double(sourceHeight) / max(1, scale))))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var result = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let y0 = y * sourceHeight / height
            let y1 = (y + 1) * sourceHeight / height
            for x in 0..<width {
                let x0 = x * sourceWidth / width
                let x1 = (x + 1) * sourceWidth / width
                var total = 0
                for sy in 0..<4 {
                    let py = min(sourceHeight - 1, y0 + (2 * sy + 1) * (y1 - y0) / 8)
                    for sx in 0..<4 {
                        let px = min(sourceWidth - 1, x0 + (2 * sx + 1) * (x1 - x0) / 8)
                        total += Int(bytes[py * stride + px])
                    }
                }
                result[y * width + x] = UInt8(total / 16)
            }
        }
        return (result, width, height)
    }
}
