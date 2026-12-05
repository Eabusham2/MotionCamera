import Foundation

// Run: swiftc MotionCamera/Core/MotionAnalyzer.swift Tests/main.swift -o /tmp/motion-checks
let width = 96
let height = 72
var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
    checks += 1
    print("PASS: \(message)")
}

func flat(_ brightness: UInt8 = 90) -> [UInt8] {
    [UInt8](repeating: brightness, count: width * height)
}

func block(x: Int, background: UInt8 = 90) -> [UInt8] {
    var pixels = flat(background)
    for y in 25..<45 {
        for column in max(0, x)..<min(width, x + 20) { pixels[y * width + column] = 190 }
    }
    return pixels
}

func feed(_ analyzer: MotionAnalyzer, _ pixels: [UInt8], _ time: Double) -> MotionReading {
    analyzer.process(luma: pixels, width: width, height: height, timestamp: time)
}

func warm(_ analyzer: MotionAnalyzer) {
    for frame in 0..<12 { _ = feed(analyzer, flat(), Double(frame) / 10) }
}

var randomState: UInt64 = 0x43414D455241
func random(_ maximum: Int) -> Int {
    randomState = randomState &* 6364136223846793005 &+ 1442695040888963407
    return Int((randomState >> 32) % UInt64(maximum))
}

do {
    let analyzer = MotionAnalyzer()
    var triggered = false
    for frame in 0..<70 { triggered = feed(analyzer, flat(), Double(frame) / 10).isMotion || triggered }
    check(!triggered, "A static scene stays quiet")
}

do {
    let analyzer = MotionAnalyzer()
    var triggered = false
    for frame in 0..<90 {
        let pixels = (0..<(width * height)).map { _ in UInt8(90 + random(41) - 20) }
        triggered = feed(analyzer, pixels, Double(frame) / 10).isMotion || triggered
    }
    check(!triggered, "Independent sensor grain does not trigger")
}

do {
    let analyzer = MotionAnalyzer()
    warm(analyzer)
    var triggered = false
    for frame in 12..<55 {
        var pixels = flat()
        for _ in 0..<15 { pixels[random(pixels.count)] = 255 }
        triggered = feed(analyzer, pixels, Double(frame) / 10).isMotion || triggered
    }
    check(!triggered, "Scattered hot pixels do not trigger")
}

do {
    let analyzer = MotionAnalyzer()
    warm(analyzer)
    var triggered = false
    for frame in 12..<60 {
        let brightness: UInt8 = frame % 12 < 6 ? 90 : 150
        triggered = feed(analyzer, flat(brightness), Double(frame) / 10).isMotion || triggered
    }
    check(!triggered, "Whole-frame exposure flashes do not trigger")
}

do {
    let analyzer = MotionAnalyzer()
    var triggered = false
    for frame in 0..<80 {
        triggered = feed(analyzer, flat(UInt8(60 + frame)), Double(frame) / 10).isMotion || triggered
    }
    check(!triggered, "Gradual global exposure drift is compensated")
}

do {
    let analyzer = MotionAnalyzer()
    warm(analyzer)
    var firstTrigger: Double?
    for frame in 12..<35 {
        let time = Double(frame) / 10
        let reading = feed(analyzer, block(x: 8 + (frame - 12) * 2), time)
        if reading.isMotion && firstTrigger == nil { firstTrigger = time }
    }
    check(firstTrigger != nil && firstTrigger! >= 1.7, "A moving region triggers after sustained confirmation")
    var last: MotionReading?
    for frame in 35..<50 { last = feed(analyzer, block(x: 52), Double(frame) / 10) }
    check(last?.isMotion == false, "Recording motion indication settles when an object stops")
}

do {
    let analyzer = MotionAnalyzer()
    warm(analyzer)
    var triggered = false
    for frame in 12..<30 {
        let pixels = frame == 12 ? block(x: 10) : flat()
        triggered = feed(analyzer, pixels, Double(frame) / 10).isMotion || triggered
    }
    check(!triggered, "A one-frame transient does not pass confirmation")
}

do {
    let analyzer = MotionAnalyzer()
    warm(analyzer)
    _ = feed(analyzer, block(x: 8), 1.2)
    let afterGap = feed(analyzer, block(x: 35), 4.0)
    check(!afterGap.isMotion && afterGap.state == .warmingUp,
          "Dropped frames reset persistence and recalibrate")
    let bad = analyzer.process(luma: [], width: width, height: height, timestamp: 4.1)
    check(!bad.isMotion && bad.state == .warmingUp, "Invalid input resets safely")
}

do {
    let analyzer = MotionAnalyzer()
    var texture = flat()
    for y in 0..<height {
        for x in 0..<width { texture[y * width + x] = UInt8(45 + ((x / 5 + y / 6) % 2) * 120) }
    }
    var suppressed = false
    var triggered = false
    for frame in 0..<35 {
        var pixels = texture
        let displacement = frame < 12 ? 0 : (frame - 11) % 5
        for y in 0..<height {
            for x in 0..<width { pixels[y * width + x] = texture[y * width + (x + displacement) % width] }
        }
        let result = feed(analyzer, pixels, Double(frame) / 10)
        suppressed = suppressed || result.state == .cameraMoving
        triggered = triggered || result.isMotion
    }
    check(suppressed && !triggered, "Coherent whole-camera shake is suppressed")
}

print("\(checks) deterministic motion checks passed.")
