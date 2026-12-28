import SwiftData
import SwiftUI

/// Previously generated clips, grouped by day. Persisted with SwiftData.
///
/// A clip whose edit is rendering shows a progress ring on its cell and can't be shared until
/// the new file lands; **Edit…** in its menu opens the detail screen straight in the editor
/// (spec §2.4, §9.5).
struct HistoryView: View {
    var onCreate: () -> Void

    @Query(sort: \Clip.createdAt, order: .reverse) private var clips: [Clip]
    @Environment(\.modelContext) private var modelContext
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @State private var path: [ClipRoute] = []
    @State private var pendingDeletion: Clip?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 10)]

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if clips.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle("History")
            .navigationDestination(for: ClipRoute.self) { route in
                ClipDetailView(clip: route.clip, startEditing: route.startEditing)
            }
        }
        // Back from a clip's page to the grid.
        .onChange(of: path.isEmpty) { _, isEmpty in
            if isEmpty { ReviewPrompt.shared.finishedPageClosed() }
        }
        // History can be cleared from Settings while a clip is open here.
        .onChange(of: clips.isEmpty) { _, isEmpty in
            if isEmpty { path.removeAll() }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No clips yet", systemImage: "film.stack")
        } description: {
            Text("Videos you generate show up here, ready to share again anytime.")
        } actions: {
            Button(action: onCreate) { Text("Create Your First Clip").foregroundStyle(Color.onBrand) }
                .buttonStyle(.borderedProminent)
                .tint(Color.brandFill)
                .buttonBorderShape(.roundedRectangle(radius: Radius.control))
                .controlSize(.large)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24, pinnedViews: []) {
                ForEach(groupedByDay) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(Self.title(for: group.day))
                            .font(.display(.headline))
                            .foregroundStyle(Color.muted)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(group.clips) { clip in
                                ClipGridItem(
                                    clip: clip,
                                    onEdit: { path.append(ClipRoute(clip: clip, startEditing: true)) },
                                    onDelete: { pendingDeletion = clip }
                                )
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: clips.count)
        // Deleting erases the only copy unless it was saved to Photos, so always ask first.
        .popup { $0.alert(
            "Delete this clip?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            presenting: pendingDeletion
        ) { clip in
            Button("Delete Clip", role: .destructive) { delete(clip) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The video is removed from TrendFrame. Copies saved to Photos stay.")
        } }
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let clips: [Clip]
        var id: Date { day }
    }

    private var groupedByDay: [DayGroup] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: clips) { calendar.startOfDay(for: $0.createdAt) }
        return groups.keys.sorted(by: >).map { DayGroup(day: $0, clips: groups[$0] ?? []) }
    }

    private static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    /// Removes the clip with every file it owns: its video, its thumbnail and its master. Its
    /// edit stops first, so nothing of it lands afterwards.
    private func delete(_ clip: Clip) {
        finishCoordinator.cancel(clipID: clip.id)
        ClipStorage.remove(Array(clip.allFileNames))
        withAnimation { modelContext.delete(clip) }
        try? modelContext.save()
    }
}

/// A detail screen to push: the clip, and whether it opens the editor at once.
private struct ClipRoute: Hashable {
    let clip: Clip
    var startEditing = false
}

/// A grid cell and its menu. It reads the coordinator itself, so a progress tick redraws this
/// cell and no other part of History.
private struct ClipGridItem: View {
    let clip: Clip
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(FinishCoordinator.self) private var coordinator

    var body: some View {
        NavigationLink(value: ClipRoute(clip: clip)) {
            ClipCell(clip: clip, state: coordinator.state(for: clip.id), progress: coordinator.shownProgress(for: clip))
        }
        .buttonStyle(PressableButtonStyle())
        .contextMenu {
            Button(action: onEdit) {
                Label("Edit…", systemImage: "slider.horizontal.3")
            }
            .disabled(coordinator.isMasterMissing(clip))
            // The file is about to be replaced: sharing it now would hand out the old one.
            ShareLink(item: clip.videoURL) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .disabled(coordinator.shownProgress(for: clip) != nil)
            Button(role: .destructive, action: onDelete) {
                Label("Delete…", systemImage: "trash")
            }
            .tint(.red) // or the trash can is brass beside red words
        }
    }
}

private struct ClipCell: View {
    let clip: Clip
    /// The clip's edit: nil when nothing is pending.
    let state: FinishCoordinator.JobState?
    /// 0...1 while the edit renders.
    let progress: Double?

    var body: some View {
        // The tile sets the size, so a wide clip fills it without spilling out.
        Color.black
            .aspectRatio(9 / 16, contentMode: .fit)
            .overlay { ClipThumbnail(url: clip.thumbnailURL) }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(clip.name)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                    Text(clip.createdAt, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                Text(clip.is4K ? "4K" : clip.durationLabel)
                    .font(.caption2.weight(.heavy))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(6)
            }
            .overlay(alignment: .bottomTrailing) { editStatus }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
    }

    /// A 22 pt determinate ring while the edit renders; a warning mark when it failed.
    @ViewBuilder
    private var editStatus: some View {
        if let progress {
            ProgressRing(progress: progress, lineWidth: 2.5)
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .padding(5)
                .background(.black.opacity(0.45), in: Circle())
                .padding(6)
                .accessibilityElement()
                .accessibilityLabel("Saving your edit")
                .accessibilityValue("\(ProgressRing.percent(progress)) percent")
        } else if case .failed? = state {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.orange)
                .frame(width: 22, height: 22)
                .padding(5)
                .background(.black.opacity(0.45), in: Circle())
                .padding(6)
                .accessibilityElement()
                .accessibilityLabel("Edit failed")
        }
    }
}

#Preview {
    HistoryView(onCreate: {})
        .environment(AppModel())
        .environment(FinishCoordinator())
        .modelContainer(for: Clip.self, inMemory: true)
}
