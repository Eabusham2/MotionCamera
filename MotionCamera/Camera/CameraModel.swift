import AVFoundation
import Combine
import UIKit

struct CameraOption: Identifiable {
    let id: String
    let name: String
    let isExternal: Bool
}

struct Clip: Identifiable {
    var id: URL { url }
    let url: URL
    let createdAt: Date
    let bytes: Int64
}

struct CameraSettings: Codable {
    var sensitivity = 0.5
    var minimumArea = 0.015
    var confirmationSeconds = 0.5
    var quietSeconds = 5.0
    var recordVideo = true

    var normalized: CameraSettings {
        var value = self
        value.sensitivity = min(1, max(0, sensitivity.isFinite ? sensitivity : 0.5))
        value.minimumArea = min(0.25, max(0.003, minimumArea.isFinite ? minimumArea : 0.015))
        value.confirmationSeconds = min(3, max(0.2, confirmationSeconds.isFinite ? confirmationSeconds : 0.5))
        value.quietSeconds = min(30, max(2, quietSeconds.isFinite ? quietSeconds : 5))
        return value
    }
}

struct CaptureState {
    var cameras: [CameraOption] = []
    var selectedCameraID = ""
    var ready = false
    var armed = false
    var recording = false
    var status = "Starting camera"
    var detail = "Preparing the camera preview."
    var motionLevel = 0.0
    var eventCount = 0
    var lastEvent: Date?
    var error: String?
    var clipsRevision = 0
}

@MainActor
final class CameraModel: ObservableObject {
    @Published var cameras: [CameraOption] = []
    @Published var selectedCameraID = ""
    @Published var isReady = false
    @Published var isArmed = false
    @Published var isRecording = false
    @Published var status = "Starting camera"
    @Published var detail = "Preparing the camera preview."
    @Published var motionLevel = 0.0
    @Published var eventCount = 0
    @Published var lastEvent: Date?
    @Published var errorMessage: String?
    @Published var permissionDenied = false
    @Published var clips: [Clip] = []
    @Published var settings: CameraSettings
    let session: AVCaptureSession
    private let service: CaptureService
    private let directory: URL
    private var wantsActive = false
    private var requestingPermission = false
    private var clipsRevision = -1
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        let saved = UserDefaults.standard.data(forKey: "cameraSettings")
        settings = (saved.flatMap { try? JSONDecoder().decode(CameraSettings.self, from: $0) } ?? CameraSettings()).normalized
        directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Clips", isDirectory: true)
        service = CaptureService(directory: directory)
        session = service.session
        service.onUpdate = { [weak self] state in
            Task { @MainActor in self?.apply(state) }
        }
        service.configure(settings: settings)
        refreshClips()
    }

    func start() {
        wantsActive = true
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            permissionDenied = false
            service.start()
        case .notDetermined:
            guard !requestingPermission else { return }
            requestingPermission = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.requestingPermission = false
                    if self.wantsActive { self.start() }
                }
            }
        default:
            permissionDenied = true
            isReady = false
            status = "Camera access is off"
            detail = "Allow camera access in Settings to show a preview and detect motion."
        }
    }

    func stop() {
        guard wantsActive else { return }
        wantsActive = false
        isArmed = false
        UIApplication.shared.isIdleTimerDisabled = false
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish motion clip") { [weak self] in
                Task { @MainActor in self?.endBackgroundTask() }
            }
        }
        service.stop { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func setArmed(_ value: Bool) {
        guard wantsActive else { return }
        service.setArmed(value)
    }

    func selectCamera(id: String) { service.selectCamera(id: id) }

    func updateSettings() {
        settings = settings.normalized
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "cameraSettings")
        }
        service.configure(settings: settings)
    }

    func refreshClips() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            clips = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.creationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])
                .filter { ["mov", "mp4"].contains($0.pathExtension.lowercased()) }
                .compactMap { url in
                    guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey]) else { return nil }
                    return Clip(url: url, createdAt: values.creationDate ?? .distantPast, bytes: Int64(values.fileSize ?? 0))
                }
                .sorted { $0.createdAt > $1.createdAt }
        } catch { errorMessage = "Recordings could not be loaded: \(error.localizedDescription)" }
    }

    func deleteClip(_ clip: Clip) {
        guard clip.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                directory.resolvingSymlinksInPath().standardizedFileURL.path else { return }
        do {
            try FileManager.default.removeItem(at: clip.url)
            refreshClips()
        } catch { errorMessage = "The recording could not be deleted: \(error.localizedDescription)" }
    }

    private func apply(_ value: CaptureState) {
        cameras = value.cameras
        selectedCameraID = value.selectedCameraID
        isReady = value.ready && wantsActive
        isArmed = value.armed && wantsActive
        isRecording = value.recording
        status = value.status
        detail = value.detail
        motionLevel = value.motionLevel
        eventCount = value.eventCount
        lastEvent = value.lastEvent
        UIApplication.shared.isIdleTimerDisabled = isArmed && wantsActive
        if let error = value.error { errorMessage = error }
        if clipsRevision != value.clipsRevision {
            clipsRevision = value.clipsRevision
            refreshClips()
        }
    }
}
