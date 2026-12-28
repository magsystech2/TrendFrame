import SwiftUI
import UIKit

/// A template playing on its sample photo: the gallery, the full-screen viewer and onboarding.
///
/// A flat template draws live (`MotionPreview`). A layered scene would have to cut out its
/// subject first, so it plays a short clip the app ships with, made by the export's own
/// renderer. A scene without a clip (added to the hosted catalog later) is drawn live.
struct TemplateSample: View {
    let template: MotionTemplate
    var isPlaying = true
    /// The user pressed play, so it plays under Reduce Motion too.
    var isChosen = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false
    /// It has played, so a pause holds its frame instead of going back to the still.
    @State private var hasPlayed = false

    private var mayPlay: Bool { isChosen || (!reduceMotion && UIAccessibility.isVideoAutoplayEnabled) }

    var body: some View {
        if template.modelConfig.knownScene == nil {
            MotionPreview(image: ArtworkCache.image(for: template), config: template.modelConfig, isPlaying: isPlaying)
        } else if let movie = Self.movie(for: template) {
            Color.black
                .overlay { ArtworkCache.poster(for: template).resizable().scaledToFill() }
                .overlay {
                    if isShown, mayPlay, isPlaying || hasPlayed {
                        LoopingPlayerView(url: movie, isPlaying: isPlaying).allowsHitTesting(false)
                    }
                }
                .clipped()
                .onAppear { isShown = true }
                .onDisappear { (isShown, hasPlayed) = (false, false) }
                .onChange(of: isPlaying && isShown, initial: true) { _, plays in if plays { hasPlayed = true } }
                .accessibilityHidden(true)
        } else if let photo = ArtworkCache.cgImage(for: template) {
            FinishedMotionPreview(photo: photo, config: template.modelConfig, look: .original, isPlaying: isPlaying && mayPlay, isChosen: isChosen)
        }
    }

    /// The bundled clip, while it still shows what the template does: the hosted catalog may
    /// have changed the template since.
    static func movie(for template: MotionTemplate) -> URL? {
        guard TemplateCatalog.bundled.first(where: { $0.id == template.id })?.modelConfig == template.modelConfig else { return nil }
        return Bundle.main.url(forResource: "tpl-\(template.id)", withExtension: "mp4")
    }

    static func poster(for template: MotionTemplate) -> UIImage? { UIImage(named: "tpl-\(template.id).jpg") }
}
