import SwiftUI

/// Opens the finish editor (`Features/Editor/FinishEditorView`, spec §9.1) over a screen as a
/// full-screen cover. This is the one file in Result and History that names the editor's types:
/// the screens set a `ClipEditLaunch` and `.clipEditor(for:launch:)` presents it. Nesting inside
/// the generation flow's own cover is supported (§2.3).
///
/// The editor commits through `FinishCoordinator.commit` itself (Done), then closes; nothing
/// here saves or renders.
struct ClipEditLaunch: Identifiable, Equatable {
    let id = UUID()
    let tab: ClipEditTab
}

extension View {
    /// Presents the editor for `clip` whenever `launch` is set, on the tab it names.
    func clipEditor(for clip: Clip, launch: Binding<ClipEditLaunch?>) -> some View {
        modifier(ClipEditorCover(clip: clip, launch: launch))
    }
}

private struct ClipEditorCover: ViewModifier {
    let clip: Clip
    @Binding var launch: ClipEditLaunch?

    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var coordinator

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $launch) { launch in
            FinishEditorView(clip: clip, tab: launch.tab == .text ? .text : .look)
                // The editor reads the plan and the coordinator from the environment; a cover
                // doesn't always carry them from a view that is itself inside a cover.
                .environment(app)
                .environment(coordinator)
        }
    }
}
