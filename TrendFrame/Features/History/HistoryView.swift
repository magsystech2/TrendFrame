import SwiftData
import SwiftUI

/// Previously generated clips, grouped by day. Persisted with SwiftData.
struct HistoryView: View {
    var onCreate: () -> Void

    @Query(sort: \Clip.createdAt, order: .reverse) private var clips: [Clip]
    @Environment(\.modelContext) private var modelContext
    @State private var path: [Clip] = []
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
            .navigationTitle("History")
            .navigationDestination(for: Clip.self) { clip in
                ClipDetailView(clip: clip)
            }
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
            Button("Create Your First Clip", action: onCreate)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24, pinnedViews: []) {
                ForEach(groupedByDay) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(Self.title(for: group.day))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(group.clips) { clip in
                                NavigationLink(value: clip) {
                                    ClipCell(clip: clip)
                                }
                                .buttonStyle(PressableButtonStyle())
                                .contextMenu {
                                    ShareLink(item: clip.videoURL) {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                    }
                                    Button(role: .destructive) {
                                        pendingDeletion = clip
                                    } label: {
                                        Label("Delete…", systemImage: "trash")
                                    }
                                }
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
        .confirmationDialog(
            "Delete this clip?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { clip in
            Button("Delete Clip", role: .destructive) { delete(clip) }
        } message: { _ in
            Text("The video is removed from TrendFrame. Copies saved to Photos stay.")
        }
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

    private func delete(_ clip: Clip) {
        ClipStorage.remove(clip.videoFileName, clip.thumbnailFileName)
        withAnimation { modelContext.delete(clip) }
        try? modelContext.save()
    }
}

private struct ClipCell: View {
    let clip: Clip

    var body: some View {
        ClipThumbnail(url: clip.thumbnailURL)
            .aspectRatio(9 / 16, contentMode: .fit)
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(clip.templateName)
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
                Text(clip.pixelHeight >= 3840 ? "4K" : clip.durationLabel)
                    .font(.caption2.weight(.heavy))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}

#Preview {
    HistoryView(onCreate: {})
        .environment(AppModel())
        .modelContainer(for: Clip.self, inMemory: true)
}
