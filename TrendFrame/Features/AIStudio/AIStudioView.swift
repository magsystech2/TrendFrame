import PhotosUI
import SwiftUI
import UIKit

/// The AI tab: pick a photo, describe the motion in words, choose a video model, generate.
///
/// Pro only. Free users see the whole screen, dimmed, with an unlock button in place of Generate,
/// the same rule as the Pro templates. Generation is simulated for now: `AIPromptMatcher` picks
/// the closest template from the library and the on-device renderer makes the clip, so the flow,
/// the progress screen and History all work before the Kling / Seedance backend exists.
struct AIStudioView: View {
    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var finishCoordinator

    @State private var prompt = ""
    @State private var model: AIVideoModel = .kling
    @State private var photo: UIImage?
    @State private var pickerItem: PhotosPickerItem?
    /// Identifies the newest photo request, so a slow library load can't overwrite a newer choice.
    @State private var photoRequest = UUID()
    @State private var isLoadingPhoto = false
    @State private var photoError: String?
    @State private var showCamera = false
    @State private var showPaywall = false
    @State private var job: GenerationJob?
    @FocusState private var promptFocused: Bool

    private static let suggestions = [
        "Slow cinematic zoom at sunset",
        "Heartbeat pulse, alive and warm",
        "Dreamy stars falling at night",
        "Throwback flashback vibe",
        "Calm, peaceful breathing",
        "Spinning around the subject",
    ]

    private var isLocked: Bool { !app.isPro }
    private var match: AIPromptMatcher.Result? { AIPromptMatcher.match(prompt: prompt, model: model) }
    private var canGenerate: Bool { photo != nil && !isLoadingPhoto && match != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if isLocked { lockBanner }
                    // Visible but not usable until they subscribe.
                    Group {
                        photoSection
                        promptSection
                        modelSection
                        matchSection
                    }
                    .disabled(isLocked)
                    .opacity(isLocked ? 0.5 : 1)
                    Text("AI Studio is simulated for now: it picks the closest motion from the library and makes the clip on this device. Kling and Seedance connect later. Credits are what a clip would cost then; Pro is unlimited today.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("AI Studio")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { promptFocused = false }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await loadPhoto(item) }
        }
        .onChange(of: prompt) { _, new in
            if new.count > AIPromptMatcher.maxPromptLength {
                prompt = String(new.prefix(AIPromptMatcher.maxPromptLength))
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in choosePhoto(image) }
                .ignoresSafeArea()
        }
        .fullScreenCover(item: $job, onDismiss: { ReviewPrompt.shared.finishedPageClosed() }) { job in
            GenerationFlowView(template: job.template, photo: job.photo, finish: job.finish, photoInfo: job.photoInfo)
                .environment(app)
                .environment(finishCoordinator)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView().environment(app)
        }
        .alert("Photo unavailable", isPresented: Binding(get: { photoError != nil }, set: { if !$0 { photoError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(photoError ?? "")
        }
    }

    // MARK: Sections

    private var lockBanner: some View {
        HStack(spacing: 14) {
            ProLockChip()
            VStack(alignment: .leading, spacing: 2) {
                Text("AI Studio is part of TrendFrame Pro")
                    .font(.subheadline.weight(.semibold))
                Text("Look around now. Subscribe to use it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var photoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Photo")
            Color(.secondarySystemFill)
                .frame(height: 220)
                .overlay {
                    if let photo {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                            .accessibilityLabel("Your photo")
                    } else if isLoadingPhoto {
                        ProgressView()
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.badge.plus").font(.largeTitle)
                            Text("Add the photo to animate").font(.subheadline)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            HStack(spacing: 12) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    pickerLabel(photo == nil ? "Library" : "Change photo", systemImage: "photo.on.rectangle")
                }
                if CameraPicker.isAvailable {
                    Button { showCamera = true } label: { pickerLabel("Camera", systemImage: "camera") }
                        .buttonStyle(PressableButtonStyle())
                }
            }
        }
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("What should happen?")
            VStack(alignment: .trailing, spacing: 6) {
                TextField("Describe the motion or mood", text: $prompt, axis: .vertical)
                    .lineLimit(3...6)
                    .focused($promptFocused)
                    .padding(16)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Text("\(prompt.count)/\(AIPromptMatcher.maxPromptLength)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        Button { prompt = suggestion } label: {
                            Text(suggestion)
                                .font(.subheadline)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(Color(.secondarySystemFill), in: Capsule())
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Video model")
            HStack(spacing: 12) {
                ForEach(AIVideoModel.allCases) { option in
                    modelCard(option)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modelCard(_ option: AIVideoModel) -> some View {
        let selected = option == model
        return Button { model = option } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: option.symbol).font(.title3)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brandFill) }
                }
                Text(option.name).font(.headline)
                Text(option.tagline).font(.footnote).foregroundStyle(.secondary)
                Text("\(option.credits) credit\(option.credits == 1 ? "" : "s")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(selected ? Color.brandFill : .clear, lineWidth: 2)
            }
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// What the prompt chose, live as they type, so the simulation is never a mystery.
    @ViewBuilder
    private var matchSection: some View {
        if let match {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Closest motion")
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(match.template.gradient)
                        .frame(width: 44, height: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.template.name).font(.headline)
                        Text(match.hits.isEmpty
                             ? "Add motion words, like \"slow zoom\", \"beat drop\" or \"sunset\""
                             : "Matched: " + match.hits.joined(separator: ", "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if isLocked {
                PrimaryButton(title: "Unlock AI Studio", systemImage: "lock.open.fill") { showPaywall = true }
            } else {
                PrimaryButton(title: "Generate", systemImage: "wand.and.stars") { generate() }
                    .disabled(!canGenerate)
                    .opacity(canGenerate ? 1 : 0.5)
                if photo == nil {
                    Text("Add a photo to start")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
    }

    // MARK: Helpers

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.headline)
    }

    private func pickerLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(.secondarySystemFill), in: Capsule())
            .foregroundStyle(.primary)
    }

    // MARK: Actions

    private func generate() {
        // Pro only, whatever got us here (the button is replaced for free users).
        guard !isLocked else { showPaywall = true; return }
        guard let photo, let match else { return }
        promptFocused = false
        job = GenerationJob(template: match.template, photo: photo, finish: .identity, photoInfo: .unknown)
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        let request = UUID()
        photoRequest = request
        isLoadingPhoto = true
        defer {
            if photoRequest == request { isLoadingPhoto = false }
            pickerItem = nil
        }
        do {
            let image = try await ImageLoader.load(item)
            guard photoRequest == request else { return } // a newer choice replaced this one
            photo = image
        } catch {
            guard photoRequest == request else { return }
            photoError = error.localizedDescription
        }
    }

    /// Camera photos arrive at once and replace any library load still in flight.
    private func choosePhoto(_ image: UIImage) {
        photoRequest = UUID()
        isLoadingPhoto = false
        photo = image
    }
}

#Preview {
    AIStudioView()
        .environment(AppModel())
        .environment(FinishCoordinator())
}
