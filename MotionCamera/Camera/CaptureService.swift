import AVFoundation
import Foundation

/// Session configuration, sample delivery, motion state and writer ownership all
/// live on one queue. UI updates are immutable snapshots delivered to CameraModel.
final class CaptureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    var onUpdate: ((CaptureState) -> Void)?
    private let queue = DispatchQueue(label: "MotionCamera.capture", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private let analyzer = MotionAnalyzer()
    private let directory: URL
    private var input: AVCaptureDeviceInput?
    private var recorder: ClipRecorder?
    private var settings = CameraSettings()
    private var state = CaptureState()
    private var wantsRunning = false
    private var lastAnalysisTime = -Double.infinity
    private var lastMotionTime = -Double.infinity
    private var lastDiskCheck = -Double.infinity
    private var lastFrameArrival = ProcessInfo.processInfo.systemUptime
    private var eventOpen = false
    private var wasAdjustingFocus = false
    private var lastFocusReset = -Double.infinity
    private var finishingCount = 0
    private var finishWaiters: [() -> Void] = []
    private var observers: [NSObjectProtocol] = []
    private var watchdog: DispatchSourceTimer?

    init(directory: URL) {
        self.directory = directory
        super.init()
        observe(AVCaptureDevice.wasConnectedNotification, object: nil) { service, _ in service.refreshCameras() }
        observe(AVCaptureDevice.wasDisconnectedNotification, object: nil) { service, _ in service.refreshCameras() }
        observe(AVCaptureSession.wasInterruptedNotification, object: session) { service, _ in
            service.suspend(reason: "Camera interrupted", detail: "Monitoring stopped. Return to the app and arm again when the camera is ready.")
        }
        observe(AVCaptureSession.interruptionEndedNotification, object: session) { service, _ in
            if service.wantsRunning { service.startOnQueue() }
        }
        observe(AVCaptureSession.runtimeErrorNotification, object: session) { service, notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError
            service.suspend(reason: "Camera unavailable", detail: error?.localizedDescription ?? "The camera stopped.")
            if error?.code == .mediaServicesWereReset, service.wantsRunning { service.startOnQueue() }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, self.wantsRunning, self.state.ready,
                  ProcessInfo.processInfo.systemUptime - self.lastFrameArrival > 3 else { return }
            self.suspend(reason: "Waiting for camera", detail: "The camera stopped sending frames. Monitoring is disarmed.")
        }
        timer.resume()
        watchdog = timer
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        watchdog?.cancel()
    }

    private func observe(_ name: Notification.Name, object: Any?, action: @escaping (CaptureService, Notification) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] notification in
            self?.queue.async { [weak self] in
                guard let self else { return }
                action(self, notification)
            }
        })
    }

    func configure(settings: CameraSettings) {
        queue.async {
            guard !self.state.armed else { return }
            self.settings = settings.normalized
            self.analyzer.configuration = MotionConfiguration(
                sensitivity: self.settings.sensitivity, minimumArea: self.settings.minimumArea,
                confirmationSeconds: self.settings.confirmationSeconds)
            self.analyzer.reset()
        }
    }

    func start() { queue.async { self.wantsRunning = true; self.startOnQueue() } }

    private func startOnQueue() {
        guard wantsRunning else { return }
        refreshCameras()
        guard input != nil else { return }
        if !session.isRunning {
            lastFrameArrival = ProcessInfo.processInfo.systemUptime
            analyzer.reset()
            session.startRunning()
        }
        if !state.armed && !state.ready {
            state.status = "Starting camera"
            state.detail = "Waiting for live camera frames."
            emit()
        }
    }

    func stop(completion: @escaping () -> Void) {
        queue.async {
            self.wantsRunning = false
            self.state.armed = false
            self.state.ready = false
            self.eventOpen = false
            self.finishRecording()
            if self.session.isRunning { self.session.stopRunning() }
            self.analyzer.reset()
            self.state.status = "Paused"
            self.state.detail = "Return to the app and arm to monitor again."
            self.emit()
            if self.finishingCount == 0 { completion() }
            else { self.finishWaiters.append(completion) }
        }
    }

    func setArmed(_ armed: Bool) {
        queue.async {
            guard !armed || (self.state.ready && self.wantsRunning && self.session.isRunning) else { return }
            self.state.armed = armed
            self.analyzer.reset()
            self.lastAnalysisTime = -Double.infinity
            self.lastMotionTime = -Double.infinity
            self.eventOpen = false
            self.state.motionLevel = 0
            if !armed { self.finishRecording() }
            self.state.status = armed ? "Calibrating" : "Ready"
            self.state.detail = armed ? "Keep the camera still while the scene settles." : "Choose a camera, then arm motion recording."
            self.emit()
        }
    }

    func selectCamera(id: String) {
        queue.async {
            guard !self.state.armed, self.recorder == nil,
                  let camera = self.devices().first(where: { $0.uniqueID == id }) else { return }
            self.changeCamera(camera)
        }
    }

    private func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera,
            .builtInTelephotoCamera, .external], mediaType: .video, position: .unspecified).devices
    }

    private func refreshCameras() {
        let available = devices()
        state.cameras = available.map { CameraOption(id: $0.uniqueID, name: $0.localizedName, isExternal: $0.deviceType == .external) }
        if let input, available.contains(where: { $0.uniqueID == input.device.uniqueID }) {
            emit()
            return
        }
        state.armed = false
        eventOpen = false
        finishRecording()
        if let fallback = available.first(where: { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }) ?? available.first {
            changeCamera(fallback)
        } else {
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            if let input { session.removeInput(input) }
            input = nil
            session.commitConfiguration()
            state.selectedCameraID = ""
            state.ready = false
            state.status = "No camera available"
            state.detail = "Connect a supported camera or allow the built-in camera to become available."
            emit()
        }
    }

    private func changeCamera(_ device: AVCaptureDevice) {
        do {
            let newInput = try AVCaptureDeviceInput(device: device)
            let oldInput = input
            let oldPreset = session.sessionPreset
            session.beginConfiguration()
            if let oldInput { session.removeInput(oldInput) }
            // External devices may not support common iPhone resolution presets.
            session.sessionPreset = .inputPriority
            guard session.canAddInput(newInput) else {
                if let oldInput, session.canAddInput(oldInput) { session.addInput(oldInput) }
                session.sessionPreset = oldPreset
                session.commitConfiguration()
                throw CameraFailure.message("This camera could not be opened. The previous camera has been restored.")
            }
            session.addInput(newInput)
            if !session.outputs.contains(output) {
                guard session.canAddOutput(output) else {
                    session.removeInput(newInput)
                    if let oldInput, session.canAddInput(oldInput) { session.addInput(oldInput) }
                    session.sessionPreset = oldPreset
                    session.commitConfiguration()
                    throw CameraFailure.message("Camera video output is unavailable.")
                }
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: queue)
                session.addOutput(output)
            }
            for preset: AVCaptureSession.Preset in [.hd1920x1080, .hd1280x720, .vga640x480, .high] {
                if device.supportsSessionPreset(preset), session.canSetSessionPreset(preset) {
                    session.sessionPreset = preset
                    break
                }
            }
            let supported = output.availableVideoPixelFormatTypes
            if let format = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange].first(where: { supported.contains($0) }) {
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
            } else {
                session.removeInput(newInput)
                if let oldInput, session.canAddInput(oldInput) { session.addInput(oldInput) }
                session.sessionPreset = oldPreset
                session.commitConfiguration()
                throw CameraFailure.message("This camera cannot supply a supported grayscale video format.")
            }
            if let connection = output.connection(with: .video) {
                let angle: CGFloat = device.deviceType == .external ? 0 : 90
                if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
                if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
            }
            session.commitConfiguration()
            input = newInput
            state.selectedCameraID = device.uniqueID
            state.ready = false
            state.status = "Starting camera"
            state.detail = "Waiting for live camera frames."
            analyzer.reset()
            wasAdjustingFocus = false
            lastFocusReset = -Double.infinity
            lastAnalysisTime = -Double.infinity
            lastFrameArrival = ProcessInfo.processInfo.systemUptime
            // Optional controls must not leave the UI describing the previous
            // device after the input swap has already succeeded.
            do { try configureDevice(device) }
            catch { state.error = "The camera is open, but some automatic controls could not be configured: \(error.localizedDescription)" }
            if wantsRunning, !session.isRunning { session.startRunning() }
            emit()
        } catch { fail(error) }
    }

    private func configureDevice(_ device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        if device.activeFormat.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
        if let range = device.activeFormat.videoSupportedFrameRateRanges.first(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 15 }) {
            let fps = min(30, range.maxFrameRate)
            let duration = CMTime(seconds: 1 / fps, preferredTimescale: 60_000)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard wantsRunning, !session.isInterrupted else { return }
        lastFrameArrival = ProcessInfo.processInfo.systemUptime
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        guard time.isFinite else { return }
        if !state.ready {
            state.ready = true
            state.status = "Ready"
            state.detail = "Choose a camera, then arm motion recording."
            emit()
        }
        guard state.armed else { return }
        if time - lastAnalysisTime >= 0.1 || time < lastAnalysisTime {
            lastAnalysisTime = time
            if let pixels = CMSampleBufferGetImageBuffer(sample), let frame = FrameSampler.luma(from: pixels) {
                let focusing = input?.device.isAdjustingFocus == true
                // Rebaseline a new autofocus sweep, but never reset on every
                // frame: continuous AE/WB flags can otherwise suppress motion
                // forever. Exposure and white balance use the image filters.
                if focusing && !wasAdjustingFocus && time - lastFocusReset >= 2 {
                    analyzer.reset()
                    lastFocusReset = time
                }
                wasAdjustingFocus = focusing
                let reading = analyzer.process(luma: frame.pixels, width: frame.width, height: frame.height, timestamp: time)
                state.motionLevel = reading.changedFraction
                if reading.isMotion {
                    lastMotionTime = time
                    if !eventOpen {
                        eventOpen = true
                        state.eventCount += 1
                        state.lastEvent = Date()
                    }
                    if settings.recordVideo, recorder == nil {
                        do { try beginRecording(sample) }
                        catch { fail(error); return }
                    }
                }
                updateAnalysisStatus(reading)
            } else {
                fail(CameraFailure.message("The camera's video frames could not be analyzed."))
                return
            }
            if time - lastMotionTime >= settings.quietSeconds { eventOpen = false }
            emit()
        }
        // After a length-limited segment, continue the same event on the very
        // next frame, including its quiet tail. Do not wait for a new trigger.
        if recorder == nil && eventOpen && settings.recordVideo && time - lastMotionTime < settings.quietSeconds {
            do { try beginRecording(sample); emit() }
            catch { fail(error); return }
        }
        if let recorder {
            do {
                if time - lastDiskCheck >= 2 { try checkDiskSpace(); lastDiskCheck = time }
                try recorder.append(sample)
                if time - lastMotionTime >= settings.quietSeconds || time - recorder.startTime >= 60 {
                    finishRecording()
                }
            } catch { fail(error) }
        }
    }

    private func beginRecording(_ sample: CMSampleBuffer) throws {
        try checkDiskSpace()
        recorder = try ClipRecorder(firstSample: sample, directory: directory,
            settings: output.recommendedVideoSettings(forVideoCodecType: .h264, assetWriterOutputFileType: .mov))
        state.recording = true
        state.status = "Recording"
        state.detail = "Saving original camera video. Stops after \(Int(settings.quietSeconds)) seconds without motion."
    }

    private func updateAnalysisStatus(_ reading: MotionReading) {
        if recorder != nil {
            state.status = "Recording"
            state.detail = "Saving original camera video. Stops after \(Int(settings.quietSeconds)) seconds without motion."
            return
        }
        switch reading.state {
        case .warmingUp: state.status = "Calibrating"; state.detail = "Keep the camera still while the scene settles."
        case .quiet: state.status = "Armed"; state.detail = "Watching for sustained movement."
        case .candidate: state.status = "Checking movement"; state.detail = "Waiting for motion to persist."
        case .motion: state.status = "Motion detected"; state.detail = settings.recordVideo ? "Starting a recording." : "Visual alerts only; video saving is off."
        case .lightingChange: state.status = "Lighting changed"; state.detail = "Recalibrating instead of triggering on the exposure change."
        case .cameraMoving: state.status = "Camera moved"; state.detail = "Hold the camera still. Broad scene changes are ignored."
        }
    }

    private func checkDiskSpace() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < 200_000_000 {
            throw CameraFailure.message("Recording stopped because storage is low. Free at least 200 MB, then arm again. Existing clips are kept.")
        }
    }

    private func finishRecording() {
        guard let clip = recorder else { return }
        recorder = nil
        state.recording = false
        finishingCount += 1
        clip.finish { [weak self] result in
            guard let self else { return }
            self.queue.async {
                self.finishingCount -= 1
                switch result {
                case .success: self.state.clipsRevision += 1
                case .failure(let error):
                    self.state.armed = false
                    self.eventOpen = false
                    // A previous segment can fail while the next one is active.
                    // Finalize that segment too before disarming capture.
                    self.finishRecording()
                    self.state.error = error.localizedDescription
                    self.state.status = "Recording could not be saved"
                    self.state.detail = "Monitoring stopped. Check storage and arm again."
                }
                self.emit()
                if self.finishingCount == 0 {
                    let waiters = self.finishWaiters
                    self.finishWaiters.removeAll()
                    waiters.forEach { $0() }
                }
            }
        }
        if state.armed { state.status = "Armed"; state.detail = "Watching for sustained movement." }
        emit()
    }

    private func suspend(reason: String, detail: String) {
        state.armed = false
        state.ready = false
        eventOpen = false
        finishRecording()
        analyzer.reset()
        state.status = reason
        state.detail = detail
        emit()
    }

    private func fail(_ error: Error) {
        state.armed = false
        eventOpen = false
        finishRecording()
        state.error = error.localizedDescription
        state.status = "Monitoring stopped"
        state.detail = error.localizedDescription
        emit()
    }

    private func emit() {
        onUpdate?(state)
        state.error = nil
    }
}
