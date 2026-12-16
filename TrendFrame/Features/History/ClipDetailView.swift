import SwiftData
import SwiftUI

/// Replay, re-share, save or delete a clip from History.
struct ClipDetailView: View {
    let clip: Clip

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("tf.showSafeZones") private var showSafeZones = true
    @State private var confirmDelete = false

    /// True once the clip was deleted elsewhere (e.g. Settings → Clear History).
    /// Reading a deleted SwiftData model's properties would crash, so check first.
    private var isGone: Bool {
        clip.isDeleted || clip.modelContext == nil
    }

    var body: some View {
        if isGone {
            ContentUnavailableView(
                "Clip deleted",
                systemImage: "trash",
                description: Text("This clip is no longer in your history.")
            )
        } else {
            content
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 18) {
                if FileManager.default.fileExists(atPath: clip.videoURL.path) {
                    // A definite height: inside a ScrollView a max-only frame lets the
                    // aspect-fit card size itself from the full width and overflow.
                    ClipPlayerCard(clip: clip, showSafeZones: showSafeZones)
                        .frame(height: 500)

                    Toggle(isOn: $showSafeZones.animation(.easeInOut)) {
                        Label("Safe-zone guides", systemImage: "rectangle.dashed")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(.accentColor)

                    ShareRow(url: clip.videoURL, title: "\(clip.templateName) · TrendFrame", thumbnailURL: clip.thumbnailURL)
                    SaveToPhotosButton(url: clip.videoURL)
                } else {
                    ContentUnavailableView(
                        "Video file missing",
                        systemImage: "exclamationmark.triangle",
                        description: Text("This clip's file was removed. You can delete it from History.")
                    )
                }

                details
            }
            .padding(20)
        }
        .navigationTitle(clip.templateName)
        .navigationBarTitleDisplayMode(.inline)
        // Full height for the video and its actions; iOS's floating tab bar would
        // otherwise sit over Save to Photos.
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete clip")
            }
        }
        .confirmationDialog("Delete this clip?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Clip", role: .destructive, action: delete)
        } message: {
            Text("The video is removed from TrendFrame. Copies saved to Photos stay.")
        }
    }

    private var details: some View {
        VStack(spacing: 0) {
            row("Template", clip.templateName)
            Divider()
            row("Created", clip.createdAt.formatted(date: .abbreviated, time: .shortened))
            Divider()
            row("Resolution", "\(clip.pixelWidth)×\(clip.pixelHeight)")
            Divider()
            row("Length", clip.durationLabel)
            Divider()
            row("Watermark", clip.hasWatermark ? "Yes" : "No")
        }
        .padding(.horizontal, 16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
        }
        .font(.subheadline)
        .frame(minHeight: 44)
    }

    /// Pop first, then delete: touching a deleted SwiftData model while this view is
    /// still on screen would crash.
    private func delete() {
        let clip = clip
        let context = modelContext
        let files = (clip.videoFileName, clip.thumbnailFileName)
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            ClipStorage.remove(files.0, files.1)
            context.delete(clip)
            try? context.save()
        }
    }
}
