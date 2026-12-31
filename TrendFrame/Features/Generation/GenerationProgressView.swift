import SwiftUI
import UIKit

/// The "making your video" screen: on the app's paper page,
/// the photo already moving inside a shimmering card, and a stage checklist.
struct GenerationProgressView: View {
    let template: MotionTemplate
    let photo: UIImage
    let stage: GenerationStage
    let progress: Double
    let cardNamespace: Namespace.ID
    /// The look being generated. The card plays it, so it morphs into the result without a
    /// color jump.
    var look: LookID = .original
    var grain = false
    var light = false
    /// The photo's print context, so the card draws Old photo's marks as the export will.
    var print: PrintContext = .none
    /// Set for a design with several photos.
    var set: PhotoSetJob?
    let onCancel: () -> Void

    /// `photo` as `FinishedMotionPreview` draws it, when the template screen hasn't made it already.
    @State private var lookPhoto: CGImage?

    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()

            VStack(spacing: 24) {
                HStack {
                    Button(action: onCancel) {
                        Text("Cancel")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.brass)
                    Spacer()
                }
                .padding(.horizontal, 20)

                Spacer(minLength: 0)

                card

                VStack(spacing: 6) {
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 52, weight: .regular, design: .serif))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: progress))
                        .animation(.snappy, value: Int(progress * 100))
                    Text(stage.title(for: set))
                        .font(.headline)
                        .foregroundStyle(Color.muted)
                        .id(stage)
                        .transition(.push(from: .bottom).combined(with: .opacity))
                }
                .foregroundStyle(Color.ink)

                stageList
                    .padding(.horizontal, 36)

                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Generating video, \(Int(progress * 100)) percent. \(stage.title(for: set))")
    }

    /// The card needs the export's own renderer: a look or film is on, or the template is a scene.
    private var isFinished: Bool { look.resolved != .original || grain || light || template.modelConfig.knownScene != nil }

    private var card: some View {
        // Up to 300pt tall, and the first thing to shrink on short screens (iPhone SE,
        // large text) so the header and stage list always fit.
        cardPreview
            .task(id: look) {
                guard isFinished, lookPhoto == nil else { return }
                lookPhoto = await FinishedMotionPreview.renderablePhoto(for: photo)
            }
            .aspectRatio(9 / 16, contentMode: .fit)
            .frame(maxHeight: 300)
            .layoutPriority(1)
            .overlay { Shimmer() }
            .overlay(alignment: .bottom) {
                // Thin progress bar along the card's bottom edge.
                GeometryReader { geo in
                    Capsule()
                        .fill(.white)
                        .frame(width: max(8, geo.size.width * progress), height: 4)
                        .animation(.linear(duration: 0.1), value: progress)
                }
                .frame(height: 4)
                .padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .matchedGeometryEffect(id: "card", in: cardNamespace)
            .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
    }

    /// The template's motion on the photo, in the look being generated.
    @ViewBuilder
    private var cardPreview: some View {
        if !isFinished {
            MotionPreview(image: Image(uiImage: photo), config: template.modelConfig)
        } else if let image = lookPhoto ?? FinishedMotionPreview.cachedRenderablePhoto(for: photo) {
            // The export's own renderer plus the look, as on the template screen.
            FinishedMotionPreview(photo: image, depth: photo.photoDepth, config: template.modelConfig, look: look, grain: grain, light: light, print: print)
        } else {
            // The photo is being prepared for the look: a moment.
            Color.black
        }
    }

    private var stageList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(GenerationStage.allCases, id: \.self) { item in
                let done = item.rawValue < stage.rawValue
                let current = item == stage
                HStack(spacing: 12) {
                    ZStack {
                        if done {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.brass)
                                .transition(.scale.combined(with: .opacity))
                        } else if current {
                            ProgressView().tint(Color.brass).controlSize(.small)
                        } else {
                            Image(systemName: item.symbol).foregroundStyle(Color.muted)
                        }
                    }
                    .frame(width: 22)
                    Text(item.title(for: set))
                        .font(.subheadline.weight(current ? .semibold : .regular))
                        .foregroundStyle(done || current ? Color.ink : Color.muted)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.title(for: set))
                .accessibilityValue(done ? "Done" : current ? "In progress" : "Waiting")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Diagonal light sweep across the card.
private struct Shimmer: View {
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            LinearGradient(
                colors: [.clear, .white.opacity(0.28), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(width: geo.size.width * 0.8)
            .offset(x: phase * geo.size.width * 1.6)
            .blendMode(.plusLighter)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
        }
    }
}
