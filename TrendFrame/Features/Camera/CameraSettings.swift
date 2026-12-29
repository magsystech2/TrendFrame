import Photos
import SwiftUI

/// What is used less often than the buttons beside the picture.
struct CameraSettings: View {
    let films: Bool
    let hasDuo: Bool
    @Binding var duo: Bool
    @Binding var follows: Bool
    @Binding var framing: Framing
    @Binding var inset: Inset
    @Binding var steady: Bool
    @Binding var mic: String
    @Binding var bright: Double
    @Binding var keeps: Bool
    @State private var mics: [Mic] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize

    private var mayKeep: Bool { ![.denied, .restricted].contains(PHPhotoLibrary.authorizationStatus(for: .addOnly)) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Toggle(isOn: $keeps) { name("Save to Photos", "square.and.arrow.down") }
                    } footer: {
                        Text(mayKeep ? "What you take is also kept in Photos, not just in the video." : "TrendFrame isn't allowed to add to Photos. You can change that in Settings.").foregroundStyle(Color.muted)
                    }
                    if hasDuo {
                        Section {
                            Toggle(isOn: $duo) { name("Two cameras", "pip") }
                            if duo {
                                Toggle(isOn: $follows) { name("Keep my face centered", "face.dashed") }
                                if follows {
                                    Picker("Face zoom", selection: $framing) { ForEach(Framing.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                                }
                                dial("Small picture", Binding(get: { inset.width }, set: { inset = Inset(x: inset.x, y: inset.y, width: $0) }), Inset.widths, inset.width.formatted(.percent.precision(.fractionLength(0))))
                                Menu {
                                    Button("Upper left") { corner(0.19, 0.2) }
                                    Button("Upper right") { corner(0.81, 0.2) }
                                    Button("Lower left") { corner(0.19, 0.72) }
                                    Button("Lower right") { corner(0.81, 0.72) }
                                } label: { name("Move to a corner", "arrow.up.left.and.arrow.down.right") }
                            }
                        } footer: { if duo { Text("The small picture becomes part of what you take, so place it first.").foregroundStyle(Color.muted) } }
                    }
                    if films {
                        Section {
                            Toggle(isOn: $steady) { name("Steady video", "gyroscope") }
                            Picker(selection: $mic) {
                                Text("Automatic").tag("")
                                ForEach(mics) { Text($0.name).tag($0.id) }
                                if !mic.isEmpty, !mics.contains(where: { $0.id == mic }) { Text("Not connected").tag(mic) }
                            } label: { name("Microphone", "mic") }
                        }
                    }
                    Section { dial("Brightness", $bright, -2...2, abs(bright) < 0.05 ? "Normal" : bright.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) }
                        footer: { Text("Tap the picture to focus, hold to lock, slide up or down for brightness, and pinch to zoom.").foregroundStyle(Color.muted) }
                }
                .listRowBackground(Color.surface)
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("Camera settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Color.brandOnDark)
        .presentationDetents([.medium, .large])
        .onAppear { mics = CameraBase.mics }
    }

    /// A row's name. It leaves its picture out at the largest text sizes, so that no word has to break.
    @ViewBuilder private func name(_ title: String, _ symbol: String) -> some View {
        if textSize.isAccessibilitySize { Text(title) } else { Label(title, systemImage: symbol) }
    }

    private func dial(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ shown: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(shown).monospacedDigit().foregroundStyle(Color.muted) }.accessibilityHidden(true)
            Slider(value: value, in: range) { Text(title) }.accessibilityValue(shown)
        }
    }

    private func corner(_ x: Double, _ y: Double) { inset = Inset(x: x, y: y, width: inset.width) }
}
