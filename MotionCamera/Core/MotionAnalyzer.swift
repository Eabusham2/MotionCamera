import Foundation

struct MotionConfiguration {
    var sensitivity: Double = 0.5
    var minimumArea: Double = 0.015
    var confirmationSeconds: Double = 0.5
}

enum MotionAnalysisState: Equatable {
    case warmingUp, quiet, candidate, motion, lightingChange, cameraMoving
}

struct MotionReading {
    var isMotion: Bool
    var changedFraction: Double
    var noiseLevel: Double
    var state: MotionAnalysisState
}

/// Frame arithmetic only: no object recognition, machine learning, or motion sensors.
/// Call serially, with box-averaged luminance frames and monotonic timestamps.
final class MotionAnalyzer {
    var configuration = MotionConfiguration()

    private struct Frame {
        let pixels: [Float]
        let timestamp: Double
    }

    private var frames: [Frame] = []
    private var frameWidth = 0
    private var frameHeight = 0
    private var warmUntil = 0.0
    private var noise: Float = 1
    private var candidateSince: Double?
    private var lastCandidate = -Double.infinity

    func reset() {
        frames.removeAll(keepingCapacity: true)
        frameWidth = 0
        frameHeight = 0
        noise = 1
        candidateSince = nil
        lastCandidate = -.infinity
    }

    func process(luma: [UInt8], width: Int, height: Int, timestamp: Double) -> MotionReading {
        guard width >= 8, height >= 8, width <= 512, height <= 512,
              luma.count == width * height, timestamp.isFinite else {
            reset()
            return reading(.warmingUp)
        }
        let pixels = smooth(luma, width: width, height: height)
        if width != frameWidth || height != frameHeight || frames.last.map({
            timestamp <= $0.timestamp || timestamp - $0.timestamp > 0.75
        }) == true {
            reset()
        }
        guard let previous = frames.last else {
            frameWidth = width
            frameHeight = height
            warmUntil = timestamp + 1
            frames = [Frame(pixels: pixels, timestamp: timestamp)]
            return reading(.warmingUp)
        }

        let immediateShift = medianDifference(pixels, previous.pixels)
        let temporalNoise = medianResidual(pixels, previous.pixels, shift: immediateShift)
        // The median ignores localized moving objects; cap adaptation to preserve sensitivity.
        noise = max(0.75, min(16, noise * 0.9 + temporalNoise * 0.1))
        let sensitivity = min(1, max(0, configuration.sensitivity))
        let threshold = max(Float(18 - 12 * sensitivity), noise * 4 + 2)

        if abs(immediateShift) > 18 && temporalNoise < 5 {
            return settle(pixels, at: timestamp, state: .lightingChange)
        }

        // A short rolling baseline detects slow movement without treating a newly
        // stationary object as motion forever. Nothing is learned or classified.
        let reference = frames.last(where: { $0.timestamp <= timestamp - 0.4 }) ?? frames[0]
        let shift = medianDifference(pixels, reference.pixels)
        var mask = [Bool](repeating: false, count: pixels.count)
        var rawChanged = 0
        for index in pixels.indices {
            if abs(pixels[index] - reference.pixels[index] - shift) > threshold {
                mask[index] = true
                rawChanged += 1
            }
        }
        let rawFraction = Double(rawChanged) / Double(pixels.count)
        if rawFraction > 0.65 {
            return settle(pixels, at: timestamp, state: .cameraMoving)
        }
        if rawFraction > 0.18 && isImageTranslation(pixels, previous.pixels,
                                                   width: width, height: height,
                                                   shift: immediateShift, threshold: threshold) {
            return settle(pixels, at: timestamp, state: .cameraMoving)
        }

        append(pixels, at: timestamp)
        guard timestamp >= warmUntil else { return reading(.warmingUp) }

        let minimumPixels = max(6, Int(ceil(Double(pixels.count) *
            min(0.5, max(0.001, configuration.minimumArea)))))
        let components = coherentArea(mask, width: width, height: height,
                                      minimumComponent: max(4, minimumPixels / 5))
        let fraction = Double(components.total) / Double(pixels.count)
        guard components.largest >= minimumPixels else {
            if timestamp - lastCandidate > 0.22 { candidateSince = nil }
            return reading(.quiet, fraction: fraction)
        }
        if candidateSince == nil { candidateSince = timestamp }
        lastCandidate = timestamp
        let confirmed = timestamp - (candidateSince ?? timestamp) >=
            max(0.1, min(5, configuration.confirmationSeconds))
        return reading(confirmed ? .motion : .candidate, fraction: fraction)
    }

    private func reading(_ state: MotionAnalysisState, fraction: Double = 0) -> MotionReading {
        MotionReading(isMotion: state == .motion, changedFraction: fraction,
                      noiseLevel: Double(noise), state: state)
    }

    private func settle(_ pixels: [Float], at timestamp: Double,
                        state: MotionAnalysisState) -> MotionReading {
        frames = [Frame(pixels: pixels, timestamp: timestamp)]
        candidateSince = nil
        lastCandidate = -.infinity
        warmUntil = timestamp + 0.6
        return reading(state)
    }

    private func append(_ pixels: [Float], at timestamp: Double) {
        frames.append(Frame(pixels: pixels, timestamp: timestamp))
        while frames.count > 2 && (frames[1].timestamp < timestamp - 0.7 || frames.count > 32) {
            frames.removeFirst()
        }
    }

    private func smooth(_ source: [UInt8], width: Int, height: Int) -> [Float] {
        var output = source.map(Float.init)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                var sum = 0
                for row in (y - 1)...(y + 1) {
                    let offset = row * width + x
                    sum += Int(source[offset - 1]) + Int(source[offset]) + Int(source[offset + 1])
                }
                output[y * width + x] = Float(sum) / 9
            }
        }
        return output
    }

    private func medianDifference(_ a: [Float], _ b: [Float]) -> Float {
        var histogram = [Int](repeating: 0, count: 511)
        for index in a.indices {
            histogram[min(510, max(0, Int((a[index] - b[index]).rounded()) + 255))] += 1
        }
        return Float(medianBin(histogram, count: a.count) - 255)
    }

    private func medianResidual(_ a: [Float], _ b: [Float], shift: Float) -> Float {
        var histogram = [Int](repeating: 0, count: 511)
        for index in a.indices {
            histogram[min(510, Int(abs(a[index] - b[index] - shift).rounded()))] += 1
        }
        return Float(medianBin(histogram, count: a.count))
    }

    private func medianBin(_ histogram: [Int], count: Int) -> Int {
        var accumulated = 0
        for index in histogram.indices {
            accumulated += histogram[index]
            if accumulated >= (count + 1) / 2 { return index }
        }
        return histogram.count - 1
    }

    private func coherentArea(_ input: [Bool], width: Int, height: Int,
                              minimumComponent: Int) -> (largest: Int, total: Int) {
        var mask = [Bool](repeating: false, count: input.count)
        // Require neighboring changes, discarding single noisy pixels and thin sparkles.
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) where input[y * width + x] {
                var neighbors = 0
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        if input[(y + dy) * width + x + dx] { neighbors += 1 }
                    }
                }
                mask[y * width + x] = neighbors >= 3
            }
        }
        var largest = 0
        var total = 0
        var queue: [Int] = []
        for start in mask.indices where mask[start] {
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            mask[start] = false
            var next = 0
            while next < queue.count {
                let index = queue[next]
                next += 1
                let x = index % width
                let y = index / width
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                        let neighbor = ny * width + nx
                        if mask[neighbor] {
                            mask[neighbor] = false
                            queue.append(neighbor)
                        }
                    }
                }
            }
            largest = max(largest, queue.count)
            if queue.count >= minimumComponent { total += queue.count }
        }
        return (largest, total)
    }

    private func isImageTranslation(_ current: [Float], _ previous: [Float],
                                    width: Int, height: Int, shift: Float,
                                    threshold: Float) -> Bool {
        func difference(dx: Int, dy: Int) -> Float {
            var total: Float = 0
            var count = 0
            for y in stride(from: 4, to: height - 4, by: 3) {
                for x in stride(from: 4, to: width - 4, by: 3) {
                    total += abs(current[(y + dy) * width + x + dx] -
                                 previous[y * width + x] - shift)
                    count += 1
                }
            }
            return total / Float(max(1, count))
        }
        let unshifted = difference(dx: 0, dy: 0)
        guard unshifted > threshold * 0.65 else { return false }
        for dy in -3...3 {
            for dx in -3...3 where dx != 0 || dy != 0 {
                if difference(dx: dx, dy: dy) < unshifted * 0.45 { return true }
            }
        }
        return false
    }
}
