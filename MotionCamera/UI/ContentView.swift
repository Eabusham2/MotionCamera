import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var model: CameraModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSettings = false
    @State private var showingClips = false

    private var selectedCamera: CameraOption? {
        model.cameras.first { $0.id == model.selectedCameraID }
    }

    private var statusColor: Color {
        model.isRecording ? .red : (model.isArmed ? .green : .secondary)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                cameraPicker

                ZStack {
                    CameraPreview(
                        session: model.session,
                        isExternal: selectedCamera?.isExternal ?? false,
                        isReady: model.isReady
                    )
                    .accessibilityLabel("Live camera preview")

                    if !model.isReady {
                        unavailableCamera
                    }

                    if model.isRecording {
                        VStack {
                            HStack {
                                Label("Recording", systemImage: "record.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(.red, in: Capsule())
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(14)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: 180)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 20))

                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Circle().fill(statusColor).frame(width: 9, height: 9)
                        Text(model.status)
                            .font(.headline)
                        Spacer(minLength: 8)
                        if model.isArmed {
                            Text(model.motionLevel, format: .percent.precision(.fractionLength(1)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Changed image area")
                        }
                    }
                    Text(model.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.isArmed {
                        ProgressView(value: min(max(model.motionLevel, 0), 1))
                            .tint(statusColor)
                            .accessibilityLabel("Movement in the image")
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                Button {
                    model.setArmed(!model.isArmed)
                } label: {
                    Label(
                        model.isArmed ? "Disarm" : "Arm motion detection",
                        systemImage: model.isArmed ? "stop.fill" : "viewfinder"
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.isArmed ? .red : .accentColor)
                .disabled(!model.isReady)

                Text("Keep the camera still. Monitoring runs while this app stays open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Motion Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.refreshClips()
                        showingClips = true
                    } label: {
                        Image(systemName: "play.rectangle.on.rectangle")
                    }
                    .accessibilityLabel("Recordings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Motion settings")
                }
            }
            .sheet(isPresented: $showingSettings) {
                MotionSettingsView(model: model)
            }
            .sheet(isPresented: $showingClips) {
                ClipsView(model: model)
            }
            .modifier(CameraNotice(model: model, isEnabled: !showingSettings && !showingClips))
            .task { model.start() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.start()
                } else if phase == .background {
                    model.stop()
                }
            }
        }
    }

    private var cameraPicker: some View {
        Menu {
            ForEach(model.cameras) { camera in
                Button {
                    model.selectCamera(id: camera.id)
                } label: {
                    if camera.id == model.selectedCameraID {
                        Label(camera.name, systemImage: "checkmark")
                    } else {
                        Text(camera.name)
                    }
                }
            }
        } label: {
            HStack {
                Image(systemName: selectedCamera?.isExternal == true ? "web.camera" : "camera")
                Text(selectedCamera?.name ?? "Choose a camera")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .disabled(model.cameras.isEmpty || model.isArmed || model.isRecording)
        .accessibilityHint(model.isArmed ? "Disarm before changing cameras" : "Choose from available cameras")
    }

    private var unavailableCamera: some View {
        VStack(spacing: 14) {
            Image(systemName: model.permissionDenied ? "camera.fill" : "camera")
                .font(.system(size: 32))
            Text(model.permissionDenied ? "Camera access is off" : "Waiting for camera")
                .font(.headline)
            Text(model.permissionDenied
                 ? "Allow Camera access in Settings to use motion detection."
                 : "Connect or select a camera to see its live preview.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
            if model.permissionDenied {
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Retry") { model.start() }
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: 400)
    }
}

private struct MotionSettingsView: View {
    @ObservedObject var model: CameraModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Record video on motion", isOn: $model.settings.recordVideo)
                        .disabled(model.isArmed || model.isRecording)
                } footer: {
                    Text("When off, motion is shown on screen without saving a video. Recordings are silent and stay on this device until you share them. Continuous motion is split into clips of up to 60 seconds.")
                }

                Section("Motion") {
                    settingSlider(
                        "Sensitivity",
                        value: $model.settings.sensitivity,
                        range: 0...1,
                        step: 0.05,
                        display: model.settings.sensitivity.formatted(.percent.precision(.fractionLength(0))),
                        help: "Higher values respond to smaller image changes. Lower this in noisy or dim scenes."
                    )
                    settingSlider(
                        "Minimum moving area",
                        value: $model.settings.minimumArea,
                        range: 0.005...0.15,
                        step: 0.005,
                        display: model.settings.minimumArea.formatted(.percent.precision(.fractionLength(1))),
                        help: "A connected area this large must change. Raise this to ignore tiny movements."
                    )
                    settingSlider(
                        "Confirm motion for",
                        value: $model.settings.confirmationSeconds,
                        range: 0.2...2,
                        step: 0.1,
                        display: String(format: "%.1f s", model.settings.confirmationSeconds),
                        help: "Movement must continue this long before an event starts."
                    )
                    if model.settings.recordVideo {
                        settingSlider(
                            "Keep recording after motion",
                            value: $model.settings.quietSeconds,
                            range: 2...20,
                            step: 1,
                            display: String(format: "%.0f s", model.settings.quietSeconds),
                            help: "A quiet period ends the clip. Ongoing movement can create consecutive clips."
                        )
                    }
                }
                .disabled(model.isArmed || model.isRecording)

                Section {
                    Label("Noise filtering is always on", systemImage: "line.3.horizontal.decrease.circle")
                    Text("The app filters isolated grain, compensates for overall brightness changes, and waits for sustained movement. For best results, place the camera on a steady surface with steady lighting.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Fewer false alarms")
                } footer: {
                    Text("No AI, object recognition, or separate motion sensor is used. Noise filtering can reduce false events; it cannot guarantee zero false events in every scene.")
                }

                Section("Cameras") {
                    Text("Choose any built-in camera exposed by the system. Compatible USB cameras also appear on supported USB-C iPads. iPhone does not expose ordinary USB webcams through Apple’s documented camera API.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if model.isArmed || model.isRecording {
                        Text("Disarm to adjust motion settings or switch cameras.")
                            .font(.footnote)
                    }
                    Text("The app keeps the screen awake while armed. Going to the Home Screen or locking the device stops monitoring and ends the current clip.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Motion settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.updateSettings()
                        dismiss()
                    }
                }
            }
            .onDisappear { model.updateSettings() }
            .modifier(CameraNotice(model: model))
        }
    }

    private func settingSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        display: String,
        help: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(display).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(display)
            Text(help).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

/// Present camera errors on the currently visible sheet, not behind a modal.
struct CameraNotice: ViewModifier {
    @ObservedObject var model: CameraModel
    var isEnabled = true

    func body(content: Content) -> some View {
        content.alert("Camera notice", isPresented: Binding(
            get: { isEnabled && model.errorMessage != nil },
            set: { if !$0 && isEnabled { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
