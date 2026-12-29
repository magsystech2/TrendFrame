import SwiftData
import SwiftUI

/// Replay, re-share, save, edit or delete a clip from History.
///
/// Edit opens the finish editor (text and look) from the row under the player, or from the
/// toolbar. While an edit renders the card plays it live and Share and Save wait for the new
/// file; a Pro user can remove a leftover watermark in place (spec §2.4, §9.5).
struct ClipDetailView: View {
    let clip: Clip
    /// Opens the editor as soon as the screen has appeared: History's "Edit…" menu item.
    var startEditing = false

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @AppStorage("tf.showSafeZones") private var showSafeZones = true
    @State private var confirmDelete = false
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var editLaunch: ClipEditLaunch?
    @State private var didStartEditing = false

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
                    ClipPlayerCard(clip: clip, source: finishCoordinator.previewSource(for: clip), showSafeZones: showSafeZones)
                        .frame(height: clip.isWide ? 210 : 500)

                    ClipControls(clip: clip, showSafeZones: $showSafeZones, onEdit: { editLaunch = ClipEditLaunch(tab: $0) }) {
                        removeWatermark
                    }
                } else {
                    ContentUnavailableView {
                        Label("Video file missing", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("This clip's video is no longer on your iPhone. If you saved it, it is still in Photos. Delete the clip to tidy up History.")
                    } actions: {
                        Button("Delete Clip", role: .destructive) { confirmDelete = true }
                    }
                }

                details
            }
            .padding(20)
        }
        .background(Color.paper)
        .navigationTitle(clip.name)
        .navigationBarTitleDisplayMode(.inline)
        // Full height for the video and its actions; iOS's floating tab bar would
        // otherwise sit over Save to Photos.
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editLaunch = ClipEditLaunch(tab: .text)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .disabled(finishCoordinator.isMasterMissing(clip))
                .accessibilityLabel("Edit clip")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { newName = clip.name; isRenaming = true } label: { Image(systemName: "pencil") }
                    .accessibilityLabel("Rename clip")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete clip")
            }
        }
        .popup { $0.alert("Rename clip", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                clip.title = name.isEmpty || name == clip.templateName ? nil : String(name.prefix(60))
                try? modelContext.save()
            }
            .keyboardShortcut(.defaultAction)
        } }
        .popup { $0.alert("Delete this clip?", isPresented: $confirmDelete) {
            Button("Delete Clip", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The video is removed from TrendFrame. Copies saved to Photos stay.")
        } }
        .clipEditor(for: clip, launch: $editLaunch)
        .task {
            // History's "Edit…": open the editor once the push has settled, not during it.
            guard startEditing, !didStartEditing else { return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, !finishCoordinator.isMasterMissing(clip) else { return }
            didStartEditing = true
            editLaunch = ClipEditLaunch(tab: .text)
        }
    }

    /// "Remove watermark" for Pro (§2.4): the clean master is finished again at its own
    /// resolution, with no new generation. Gone while an edit renders, and for a master that has
    /// the watermark baked in.
    @ViewBuilder
    private var removeWatermark: some View {
        if clip.canRemoveWatermarkInstantly(isPro: app.isPro, pending: finishCoordinator.shownProgress(for: clip) != nil) {
            ClipUpsellButton(title: "Remove watermark", systemImage: "wand.and.stars") {
                finishCoordinator.removeWatermark(from: clip, isPro: app.isPro, context: modelContext)
            }
        }
    }

    private var details: some View {
        // What the clip is going to show: an edit that is still rendering counts.
        let finish = clip.shownFinish
        return VStack(spacing: 0) {
            row("Template", clip.templateName)
            Divider()
            row("Created", clip.createdAt.formatted(date: .abbreviated, time: .shortened))
            Divider()
            row("Resolution", "\(clip.pixelWidth)×\(clip.pixelHeight)")
            Divider()
            row("Length", clip.durationLabel)
            Divider()
            row("Look", finish.look.title)
            Divider()
            if finish.grain || finish.light {
                row("Film", [finish.grain ? "Grain" : nil, finish.light ? "Light" : nil].compactMap { $0 }.joined(separator: " and "))
                Divider()
            }
            row("Text", finish.textSummary ?? "None")
            // What was done to the photo before it was animated (addendum D.6): only for a clip
            // that had a fix, since "None" would say nothing about most clips.
            if let photo = clip.photoInfo.fixes.summary {
                Divider()
                row("Photo", photo)
            }
            Divider()
            row("Watermark", clip.hasWatermark ? "Yes" : "No")
        }
        .padding(.horizontal, 16)
        .background(Color.surface,
                    in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func row(_ title: String, _ value: String) -> some View {
        // A long value (the text on the video) wraps under its title when it doesn't fit.
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).foregroundStyle(Color.muted)
                Spacer()
                Text(value).fontWeight(.medium).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.muted)
                Text(value).fontWeight(.medium).lineLimit(3)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    /// Pop first, then delete: touching a deleted SwiftData model while this view is
    /// still on screen would crash. Every file the clip owns goes with it: its video, its
    /// thumbnail and its master. An edit still rendering is cancelled before anything else, so
    /// it can't land in the 0.45 s before the files go and leave new ones behind.
    private func delete() {
        let clip = clip
        let context = modelContext
        finishCoordinator.cancel(clipID: clip.id)
        let files = Array(clip.allFileNames)
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            ClipStorage.remove(files)
            context.delete(clip)
            try? context.save()
        }
    }
}
