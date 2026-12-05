import SwiftUI

@main
struct MotionCameraApp: App {
    @StateObject private var camera = CameraModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: camera)
        }
    }
}
