import SwiftUI

/// The template screen's Look row: Original · B&W · Old photo, as chips under the preview.
///
/// Each chip shows the chosen photo (or the template's artwork) in its look, so the user sees
/// what a look does before picking it. The thumbnails are made off the main thread whenever the
/// photo or the template changes; picking a chip only changes `selection`.
struct LookChipRow: View {
    @Binding var selection: LookID
    /// What the thumbnails show: the photo as `FinishedMotionPreview` draws it. Nil while it's
    /// being prepared; the chips keep their last thumbnails meanwhile.
    let photo: CGImage?
    /// The template's tuning, so Old photo's thumbnail matches the preview.
    let tuning: LookTuning
    /// The photo's faces and print seed, so Old photo's thumbnail keeps its marks off the faces
    /// like the preview does (`PhotoSession.printContext`).
    var print: PrintContext = .none

    /// 84×84 px center crops of `photo` in each look: 28 pt at 3×.
    @State private var thumbnails: [LookID: CGImage] = [:]

    var body: some View {
        // One row when it fits; a column at larger text sizes, where a long label wraps.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(LookID.all, id: \.self) { chip($0, fillsWidth: false) }
            }
            VStack(spacing: 8) {
                ForEach(LookID.all, id: \.self) { chip($0, fillsWidth: true) }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Look")
        .task(id: ThumbnailSource(photo: photo.map { ObjectIdentifier($0) }, tuning: tuning, print: print)) {
            await makeThumbnails()
        }
    }

    private func chip(_ look: LookID, fillsWidth: Bool) -> some View {
        let isSelected = selection.resolved == look
        // A capsule at 44 pt, with the thumbnail concentric in its leading end (22 − 8 = 14 pt);
        // a rounded rectangle rather than a pill when a wrapped label makes it taller.
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return Button {
            selection = look
        } label: {
            HStack(spacing: 8) {
                thumbnail(look)
                Text(look.title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 44, alignment: .leading)
            .foregroundStyle(Color.primary)
            .background(Color(.secondarySystemFill), in: shape)
            .overlay {
                if isSelected { shape.strokeBorder(Color.brandFill, lineWidth: 2) }
            }
            .contentShape(shape)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("\(look.spokenName) look")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func thumbnail(_ look: LookID) -> some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image = thumbnails[look] {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
        // Keeps a dark or a light thumbnail apart from the chip in both appearances.
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
    }

    private func makeThumbnails() async {
        guard let photo else { return }
        let tuning = self.tuning, print = self.print
        let made = await Task.detached(priority: .userInitiated) {
            LookPreviewPump.thumbnails(of: photo, tuning: tuning, print: print)
        }.value
        guard !Task.isCancelled else { return }
        thumbnails = made
    }

    /// The thumbnails are remade when either changes.
    private struct ThumbnailSource: Equatable {
        let photo: ObjectIdentifier?
        let tuning: LookTuning
        let print: PrintContext
    }
}

#Preview {
    let template = TemplateCatalog.template(id: "memory-glow") ?? TemplateCatalog.all[0]
    return LookChipRow(selection: .constant(.oldPhoto), photo: ArtworkCache.cgImage(for: template),
                       tuning: LookTuning(effects: template.modelConfig.effects))
        .padding()
}
