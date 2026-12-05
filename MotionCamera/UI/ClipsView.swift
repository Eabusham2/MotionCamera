import AVKit
import Photos
import SwiftUI

struct ClipsView: View {
    @ObservedObject var model: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedClip: Clip?
    @State private var pendingDelete: Clip?

    var body: some View {
        NavigationStack {
            Group {
                if model.clips.isEmpty {
                    ContentUnavailableView(
                        "No recordings yet",
                        systemImage: "video",
                        description: Text("Arm motion detection to save a video when something moves.")
                    )
                } else {
                    List(model.clips) { clip in
                        Button {
                            selectedClip = clip
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "play.circle.fill")
                                    .font(.title)
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(clip.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(ByteCountFormatter.string(fromByteCount: clip.bytes, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { pendingDelete = clip }
                        }
                    }
                    .refreshable { model.refreshClips() }
                }
            }
            .navigationTitle("Recordings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selectedClip) { clip in
                ClipPlayerView(clip: clip)
            }
            .alert("Delete recording?", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )) {
                Button("Delete", role: .destructive) {
                    if let clip = pendingDelete { model.deleteClip(clip) }
                    pendingDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("This removes the recording from this app. Copies you saved or shared are kept.")
            }
            .modifier(CameraNotice(model: model, isEnabled: selectedClip == nil && pendingDelete == nil))
        }
        .onAppear { model.refreshClips() }
    }
}

private struct ClipPlayerView: View {
    let clip: Clip
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var isSaving = false
    @State private var saveMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VideoPlayer(player: player)
                    .background(.black)
                HStack(spacing: 16) {
                    ShareLink(item: clip.url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        Task { await saveToPhotos() }
                    } label: {
                        Label(isSaving ? "Saving…" : "Save to Photos", systemImage: "photo.on.rectangle.angled")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving)
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .navigationTitle(clip.createdAt.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                let newPlayer = AVPlayer(url: clip.url)
                player = newPlayer
                newPlayer.play()
            }
            .onDisappear { player?.pause() }
            .alert("Save to Photos", isPresented: Binding(
                get: { saveMessage != nil },
                set: { if !$0 { saveMessage = nil } }
            )) {
                Button("OK", role: .cancel) { saveMessage = nil }
            } message: {
                Text(saveMessage ?? "")
            }
        }
    }

    @MainActor
    private func saveToPhotos() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        guard FileManager.default.fileExists(atPath: clip.url.path) else {
            saveMessage = "This recording is no longer available. Close the player and refresh the recordings list."
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveMessage = "Allow Photos access in Settings to save a copy. You can still use Share to export the recording."
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: clip.url)
            }
            saveMessage = "A copy was saved to Photos."
        } catch {
            saveMessage = "The video could not be saved: \(error.localizedDescription)"
        }
    }
}
