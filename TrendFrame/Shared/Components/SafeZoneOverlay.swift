import SwiftUI

/// Guides showing where TikTok / Reels UI covers a 9:16 video, so users know where
/// text overlays will stay readable. Proportions approximate both apps' current layouts.
struct SafeZoneOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height

            ZStack(alignment: .topLeading) {
                zone("Top bar", rect: CGRect(x: 0, y: 0, width: w, height: h * 0.11))
                zone("Caption & audio", rect: CGRect(x: 0, y: h * 0.78, width: w, height: h * 0.22))
                zone("Actions", rect: CGRect(x: w * 0.84, y: h * 0.42, width: w * 0.16, height: h * 0.36), vertical: true)

                // The area that stays clear on both platforms.
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .frame(width: w * 0.78, height: h * 0.62)
                    .overlay(alignment: .top) {
                        Text("SAFE FOR TEXT")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(0.6)
                            .foregroundStyle(.green)
                            .padding(.top, 6)
                    }
                    .offset(x: w * 0.04, y: h * 0.14)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func zone(_ title: String, rect: CGRect, vertical: Bool = false) -> some View {
        Rectangle()
            .fill(Color.red.opacity(0.16))
            .overlay(
                Rectangle().strokeBorder(Color.red.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .overlay {
                Text(title.uppercased())
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize()
                    .rotationEffect(.degrees(vertical ? 90 : 0))
            }
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }
}
