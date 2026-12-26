import SwiftUI

/// Settings → Acknowledgements: the third-party model the Colorize step runs, with the
/// Apache-2.0 license and the NOTICE that ship with it (the texts are bundle resources).
struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DDColor").font(.headline)
                    Text("Colorize runs DDColor-tiny on your device. Kang, Yang, Ouyang, Ren, Li and Xie, ICCV 2023.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                LabeledContent("Source", value: "github.com/piddnad/DDColor")
                LabeledContent("Source commit", value: "2adb63f2")
                LabeledContent("Weights", value: "huggingface piddnad/ddcolor_paper_tiny")
                LabeledContent("Weights commit", value: "cf9fd99c")
                LabeledContent("License", value: "Apache-2.0")
            }

            Section("Sample photos") {
                LabeledContent("Source", value: "unsplash.com")
                LabeledContent("License", value: "Unsplash License")
            }

            Section("Notice") {
                Text(Self.text("DDColor-NOTICE"))
                    .font(.footnote)
                    .textSelection(.enabled)
            }

            Section("License") {
                Text(Self.text("DDColor-LICENSE"))
                    .font(.footnote)
                    .textSelection(.enabled)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The bundled text file, or a short message when it is missing.
    private static func text(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "This text is missing from the app."
    }
}

#Preview {
    NavigationStack { AcknowledgementsView() }
}
