import SwiftUI
import UIKit

/// The editor's Look tab (spec §9.1): three 9:16 cards, Original, B&W and Old photo, and a
/// line describing the selected look.
///
/// Each card is the master's rest frame rendered through the whole current draft with that
/// look, text included (`FinishEditorModel.lookCards`), so the user judges the text's
/// readability per look before choosing. A card shows a placeholder until its first picture
/// is ready, and keeps the last one while it renders a new one.
struct LookPanel: View {
    let model: FinishEditorModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.8)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(LookID.all, id: \.rawValue) { look in
                    card(look)
                }
            }
            .frame(maxWidth: .infinity)
            Text(model.look.summary)
                .font(.footnote)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("look-summary")
            if model.hasFilm {
                FilmPills(grain: Binding(get: { model.grain }, set: { model.setFilm(grain: $0) }),
                          light: Binding(get: { model.light }, set: { model.setFilm(light: $0) }))
            }
            if !model.isPro { watermarkNotice }
        }
    }

    /// One look: its card, ringed and ticked when selected, with its name under it.
    private func card(_ look: LookID) -> some View {
        let isSelected = model.isSelected(look: look)
        return Button {
            withAnimation(animation) { model.select(look: look) }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.22))
                    if let image = model.lookCards[look] {
                        Image(decorative: image, scale: displayScale)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(width: 104, height: 185)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.brass, lineWidth: isSelected ? 2 : 0)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.onBrand, Color.brandFill)
                            .padding(6)
                    }
                }
                Text(look.title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(look.spokenName) look")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var watermarkNotice: some View {
        Label("Free plan: your video includes the TrendFrame watermark.", systemImage: "info.circle")
            .font(.footnote)
            .foregroundStyle(Color.muted)
            .labelStyle(.titleAndIcon)
    }
}
