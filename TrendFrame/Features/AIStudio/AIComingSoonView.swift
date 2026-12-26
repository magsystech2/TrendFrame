import SwiftUI

/// The AI tab while the real AI Studio isn't live (see `AIStudioAvailability`). It says so plainly
/// and lets people ask to be pointed to it when it arrives. The tap is stored on this phone only:
/// no account and no network, so nothing leaves the device. When AI Studio ships, a one-time banner
/// can use it.
struct AIComingSoonView: View {
    /// Takes the person back to the template gallery.
    let onCreate: () -> Void

    @Environment(AppModel.self) private var app
    @AppStorage("tf.aiWaitlist") private var isOnList = false

    private struct Point: Identifiable {
        let symbol: String
        let text: String
        var id: String { text }
    }

    private let points: [Point] = [
        Point(symbol: "text.cursor", text: "Describe the motion you want in your own words"),
        Point(symbol: "figure.walk.motion", text: "Natural movement for people, pets and scenes"),
        Point(symbol: "lock.shield", text: "Your photo is sent for AI only after you say yes"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    hero
                    pointList
                    actions
                }
                .padding(.horizontal, 24)
                .padding(.top, 28)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("AI Studio")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: isOnList) { _, joined in joined && app.hapticsEnabled }
        }
    }

    private var hero: some View {
        VStack(spacing: 14) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(Color.brandFill.gradient, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: Color.brandFill.opacity(0.4), radius: 18, y: 8)
                .accessibilityHidden(true)

            Text("COMING SOON")
                .font(.caption.weight(.heavy))
                .tracking(0.8)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.brandFill, in: Capsule())

            Text("Bring any photo to life")
                .font(.system(.title, weight: .heavy))
                .fontWidth(.expanded)
                .multilineTextAlignment(.center)

            Text("Describe a motion and watch your photo move. We're still building it, and we'd rather get it right than ship it early.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }

    private var pointList: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(points) { point in
                HStack(spacing: 14) {
                    Image(systemName: point.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.brandFill)
                        .frame(width: 36, height: 36)
                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text(point.text)
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if isOnList {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brandFill)
                    Text("You're on the list").font(.headline)
                    Spacer(minLength: 0)
                    Button { withAnimation(.snappy) { isOnList = false } } label: {
                        Text("Undo")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 18)
                .frame(minHeight: 56)
                .background(Color(.secondarySystemFill), in: Capsule())
                Text("We'll point it out here the moment AI Studio arrives.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                PrimaryButton(title: "Notify me", systemImage: "bell.fill") {
                    withAnimation(.snappy) { isOnList = true }
                }
            }

            Button(action: onCreate) {
                Text("Make a video now")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Color(.secondarySystemFill), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressableButtonStyle())
            .foregroundStyle(.primary)
        }
    }
}

#Preview {
    AIComingSoonView(onCreate: {})
        .environment(AppModel())
}
