import SwiftUI
import UIKit

/// The "making your video" screen: drifting aurora backdrop in the template's colors,
/// the photo already moving inside a shimmering card, and a stage checklist.
struct GenerationProgressView: View {
    let template: MotionTemplate
    let photo: UIImage
    let stage: GenerationStage
    let progress: Double
    let isPriority: Bool
    let cardNamespace: Namespace.ID
    /// The look being generated. The card plays it, so it morphs into the result without a
    /// color jump.
    var look: LookID = .original
    /// The photo's print context, so the card draws Old photo's marks as the export will.
    var print: PrintContext = .none
    let onCancel: () -> Void

    /// `photo` as `FinishedMotionPreview` draws it, when the template screen hasn't made it already.
    @State private var lookPhoto: CGImage?

    var body: some View {
        ZStack {
            AuroraBackground(colors: template.colors)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                HStack {
                    Button(action: onCancel) {
                        Text("Cancel")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    queueBadge
                }
                .padding(.horizontal, 20)

                Spacer(minLength: 0)

                card

                VStack(spacing: 6) {
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 52, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: progress))
                        .animation(.snappy, value: Int(progress * 100))
                    Text(stage.title)
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.8))
                        .id(stage)
                        .transition(.push(from: .bottom).combined(with: .opacity))
                }
                .foregroundStyle(.white)

                stageList
                    .padding(.horizontal, 36)

                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Generating video, \(Int(progress * 100)) percent. \(stage.title)")
    }

    private var card: some View {
        // Up to 300pt tall, and the first thing to shrink on short screens (iPhone SE,
        // large text) so the header and stage list always fit.
        cardPreview
            .task(id: look) {
                guard look.resolved != .original, lookPhoto == nil else { return }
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
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .matchedGeometryEffect(id: "card", in: cardNamespace)
            .shadow(color: .black.opacity(0.4), radius: 30, y: 20)
    }

    /// The template's motion on the photo, in the look being generated.
    @ViewBuilder
    private var cardPreview: some View {
        if look.resolved == .original {
            MotionPreview(image: Image(uiImage: photo), config: template.modelConfig)
        } else if let image = lookPhoto ?? FinishedMotionPreview.cachedRenderablePhoto(for: photo) {
            // The export's own renderer plus the look, as on the template screen.
            FinishedMotionPreview(photo: image, config: template.modelConfig, look: look, print: print)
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
                                .foregroundStyle(.white)
                                .transition(.scale.combined(with: .opacity))
                        } else if current {
                            ProgressView().tint(.white).controlSize(.small)
                        } else {
                            Image(systemName: item.symbol).foregroundStyle(.white.opacity(0.35))
                        }
                    }
                    .frame(width: 22)
                    Text(item.title)
                        .font(.subheadline.weight(current ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(done || current ? 0.95 : 0.45))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var queueBadge: some View {
        Label(isPriority ? "Priority queue" : "Standard queue", systemImage: isPriority ? "bolt.fill" : "hourglass")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.15), in: Capsule())
    }
}

/// Soft, slowly drifting blobs of color.
private struct AuroraBackground: View {
    let colors: [Color]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                ZStack {
                    Color.black
                    ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                        let phase = Double(index) * 2.1
                        Circle()
                            .fill(color)
                            .frame(width: geo.size.width * 1.1)
                            .offset(
                                x: cos(t * 0.35 + phase) * geo.size.width * 0.3,
                                y: sin(t * 0.27 + phase) * geo.size.height * 0.25
                            )
                            .opacity(0.55)
                    }
                }
                .blur(radius: 80)
                .overlay(Color.black.opacity(0.25))
            }
        }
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
